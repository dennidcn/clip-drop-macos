import Foundation
import Observation

/// Async 3-slot semaphore supporting immediate cancellation when a queued job is paused/stopped.
public actor DownloadLimiter {
    public let maxConcurrent: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>, isHalted: @Sendable () -> Bool)] = []

    public init(maxConcurrent: Int = 3) {
        self.maxConcurrent = maxConcurrent
    }

    public func acquire(isHalted: @escaping @Sendable () -> Bool) async -> Bool {
        if isHalted() { return false }
        if active < maxConcurrent {
            active += 1
            return true
        }
        let waiterID = UUID()
        return await withCheckedContinuation { cont in
            if isHalted() {
                cont.resume(returning: false)
                return
            }
            if active < maxConcurrent {
                active += 1
                cont.resume(returning: true)
                return
            }
            waiters.append((waiterID, cont, isHalted))
        }
    }

    public func release() {
        active = max(0, active - 1)
        pump()
    }

    public func wakeHalted() {
        pump()
    }

    private func pump() {
        // First drop any halted waiters immediately.
        var remaining: [(id: UUID, continuation: CheckedContinuation<Bool, Never>, isHalted: @Sendable () -> Bool)] = []
        for waiter in waiters {
            if waiter.isHalted() {
                waiter.continuation.resume(returning: false)
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining

        while active < maxConcurrent && !waiters.isEmpty {
            let next = waiters.removeFirst()
            if next.isHalted() {
                next.continuation.resume(returning: false)
            } else {
                active += 1
                next.continuation.resume(returning: true)
            }
        }
    }
}

public enum HaltReason: Sendable, Equatable {
    case pause
    case stop
}

/// Synchronizes pause/stop requests with a single worker execution of a job.
public final class JobRunControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _halt: HaltReason?
    private var _started = false
    public let stopper = DownloadStopper()

    public init() {}

    public var halt: HaltReason? {
        lock.lock()
        defer { lock.unlock() }
        return _halt
    }

    /// Marks the run as starting yt-dlp. Returns false if paused or stopped beforehand.
    public func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if _halt != nil {
            return false
        }
        _started = true
        return true
    }

    /// Records a halt request (stop wins over pause). Returns whether yt-dlp had already started.
    public func requestHalt(_ reason: HaltReason) -> Bool {
        lock.lock()
        if _halt != .stop {
            _halt = reason
        }
        let wasStarted = _started
        lock.unlock()
        if wasStarted {
            stopper.stop()
        }
        return wasStarted
    }
}

@MainActor
@Observable
public final class DownloadManager {
    public static let maxConcurrentDownloads = 3

    public private(set) var jobs: [Job] = []
    public private(set) var settings: AppSettings
    public private(set) var toolStatus: ToolStatus = .unknown
    public private(set) var recentlyCompleted: Bool = false

    public var onJobCompleted: ((Job) -> Void)?
    public var onMenuBarStateChanged: (() -> Void)?

    private let settingsStore: SettingsStore
    private let historyStore: HistoryStore
    private let historyWriteQueue = DispatchQueue(label: "com.dennidcn.clipdrop.history-persist", qos: .utility)
    private let limiter = DownloadLimiter(maxConcurrent: maxConcurrentDownloads)
    private var toolManager: ToolManager!

    private var controls: [UInt64: JobRunControl] = [:]
    private var nextID: UInt64 = 1
    private var isQuitting = false
    private var checkmarkResetTask: Task<Void, Never>?

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        historyStore: HistoryStore = HistoryStore(),
        binDirectory: URL = AppPaths.binDirectory()
    ) {
        self.settingsStore = settingsStore
        self.historyStore = historyStore
        let loadedSettings = settingsStore.load()
        self.settings = loadedSettings
        self.jobs = historyStore.load(downloadDir: loadedSettings.downloadDir)
        self.nextID = (self.jobs.map(\.id).max() ?? 0) + 1

        self.toolManager = ToolManager(binDirectory: binDirectory) { [weak self] newStatus in
            Task { @MainActor [weak self] in
                self?.toolStatus = newStatus
            }
        }
    }

    // MARK: - Computed Status for Menu Bar & UI

    public var activeDownloadCount: Int {
        jobs.filter { $0.status == .downloading }.count
    }

    public var hasActiveDownloads: Bool {
        activeDownloadCount > 0
    }

    public var finishedCount: Int {
        jobs.filter { !$0.status.isInProgress }.count
    }

    /// Average progress (0.0...1.0) across active downloads, or nil when idle.
    public var aggregateProgress: Double? {
        let active = jobs.filter { $0.status == .downloading }
        guard !active.isEmpty else { return nil }
        let sum = active.reduce(0.0) { $0 + $1.progress }
        return sum / Double(active.count)
    }

    // MARK: - Lifecycle

    /// Pre-warms yt-dlp in the background at launch so the first pasted link starts quickly.
    public func warmUpEngine() {
        let tm = toolManager!
        Task.detached(priority: .utility) {
            _ = try? await tm.ensureYtDlp()
        }
    }

    public func stopAllForExit() {
        isQuitting = true
        for control in controls.values {
            control.stopper.stop()
        }
        ProcessGroupRegistry.shared.killAll()
        let snapshot = jobs
        let store = historyStore
        historyWriteQueue.sync {
            store.save(snapshot)
        }
    }

    // MARK: - Settings

    @discardableResult
    public func updateSettings(_ mutate: (inout AppSettings) -> Void) throws -> AppSettings {
        var next = settings
        mutate(&next)
        let saved = try settingsStore.save(next)
        settings = saved
        return saved
    }

    public func setPreferredFormat(_ format: DownloadFormat) {
        guard settings.preferredFormat != format else { return }
        _ = try? updateSettings { $0.preferredFormat = format }
    }

    // MARK: - Adding & Managing Jobs

    /// Extracts supported links from pasted/dropped text and queues them in the given format.
    @discardableResult
    public func addText(_ text: String, format: DownloadFormat? = nil) throws -> [Job] {
        let links = LinkParser.extract(from: text)
        guard !links.isEmpty else {
            throw ClipDropError.noSupportedLink
        }
        let chosenFormat = format ?? settings.preferredFormat
        return links.map { addLink($0, format: chosenFormat) }
    }

    @discardableResult
    public func addLink(_ link: ExtractedLink, format: DownloadFormat) -> Job {
        // Only deduplicate while an identical (url, format) job is actively in progress
        // so concurrent downloads never collide on the same .part files.
        // Finished, failed, or stopped links can always be downloaded again (e.g. comparing 1080p vs 4K).
        if let active = jobs.first(where: {
            $0.url == link.url && $0.format == format && $0.status.isInProgress
        }) {
            if active.status == .paused {
                return startJob(id: active.id) ?? active
            }
            return active
        }

        if jobs.count >= HistoryStore.maxJobs {
            if let idx = jobs.lastIndex(where: { !$0.status.isInProgress }) {
                jobs.remove(at: idx)
            }
        }

        let job = Job(
            id: nextID,
            url: link.url,
            platform: link.platform,
            format: format,
            status: .downloading
        )
        nextID += 1
        jobs.insert(job, at: 0)

        let control = JobRunControl()
        controls[job.id] = control
        persistHistory()
        onMenuBarStateChanged?()
        spawnDownload(job: job, control: control, resuming: false)
        return job
    }

    @discardableResult
    public func startJob(id: UInt64) -> Job? {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return nil }
        guard LinkParser.canonicalizeSingle(jobs[idx].url, expectedPlatform: jobs[idx].platform) != nil else {
            return nil
        }
        let resuming: Bool
        switch jobs[idx].status {
        case .downloading:
            return nil
        case .paused:
            resuming = true
        case .stopped, .done, .error:
            resuming = false
            jobs[idx].progress = 0.0
            jobs[idx].destinations = []
        }
        jobs[idx].status = .downloading
        jobs[idx].speed = nil
        jobs[idx].converting = false
        jobs[idx].error = nil
        let updated = jobs[idx]

        let control = JobRunControl()
        controls[id] = control
        persistHistory()
        onMenuBarStateChanged?()
        spawnDownload(job: updated, control: control, resuming: resuming)
        return updated
    }

    public func pauseJob(id: UInt64) {
        haltJob(id: id, reason: .pause)
    }

    public func stopJob(id: UInt64) {
        haltJob(id: id, reason: .stop)
    }

    public func removeJob(id: UInt64) {
        jobs.removeAll { $0.id == id && !$0.status.isInProgress }
        persistHistory()
        onMenuBarStateChanged?()
    }

    public func clearFinished() {
        jobs.removeAll { !$0.status.isInProgress }
        persistHistory()
        onMenuBarStateChanged?()
    }

    public func validatedFileURL(for id: UInt64) throws -> URL {
        guard let job = jobs.first(where: { $0.id == id }),
              let file = job.file else {
            throw ClipDropError.fileValidationFailed("File is not available.")
        }
        return try Downloader.validateDownloadedFile(file, downloadDir: settings.downloadDir)
    }

    public func updateEngine() async throws -> String {
        try await toolManager.updateYtDlp()
    }

    // MARK: - Internal Worker Execution

    private func haltJob(id: UInt64, reason: HaltReason) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        var leftovers: [String] = []
        let format = jobs[idx].format

        switch jobs[idx].status {
        case .downloading:
            guard let control = controls[id] else { return }
            let wasStarted = control.requestHalt(reason)
            if wasStarted {
                // Worker updates state once yt-dlp exits so a rapid Resume can't collide on .part files.
                return
            }
            let limiter = self.limiter
            Task { await limiter.wakeHalted() }
            jobs[idx].speed = nil
            jobs[idx].converting = false
            switch reason {
            case .pause:
                jobs[idx].status = .paused
            case .stop:
                jobs[idx].status = .stopped
                jobs[idx].progress = 0.0
                leftovers = jobs[idx].destinations
                jobs[idx].destinations = []
            }
        case .paused where reason == .stop:
            jobs[idx].status = .stopped
            jobs[idx].progress = 0.0
            leftovers = jobs[idx].destinations
            jobs[idx].destinations = []
        default:
            return
        }

        persistHistory()
        onMenuBarStateChanged?()

        if !leftovers.isEmpty {
            let dir = settings.downloadDir
            Task.detached(priority: .utility) {
                Downloader.removePartialFiles(destinations: leftovers, format: format, downloadDir: dir)
            }
        }
    }

    private func spawnDownload(job: Job, control: JobRunControl, resuming: Bool) {
        let id = job.id
        let url = job.url
        let platform = job.platform
        let format = job.format
        let tm = self.toolManager!
        let limiter = self.limiter

        Task.detached(priority: .userInitiated) { [weak self] in
            // 1. Resolve tools before taking a concurrency slot so a one-off ffmpeg fetch doesn't block others.
            let toolsResult: Result<(ytdlp: URL, ffmpeg: URL?, deno: URL?), Error>
            do {
                let resolved = try await tm.resolveTools(for: platform, format: format)
                toolsResult = .success(resolved)
            } catch {
                toolsResult = .failure(error)
            }

            // 2. Acquire a concurrency permit.
            let gotPermit = await limiter.acquire { control.halt != nil }
            guard gotPermit, control.begin() else {
                if gotPermit { await limiter.release() }
                await MainActor.run { [weak self] in
                    self?.forgetControl(id: id, control: control)
                }
                return
            }

            // 3. Snapshot settings and run yt-dlp.
            let currentSettings = await MainActor.run { [weak self] in
                self?.settings ?? AppSettings()
            }

            let downloadResult: Result<[String], Error>
            switch toolsResult {
            case .failure(let err):
                downloadResult = .failure(err)
            case .success(let tools):
                final class ProgressThrottle: @unchecked Sendable {
                    private let lock = NSLock()
                    private var lastEmit = Date.distantPast
                    func shouldEmit(interval: TimeInterval = 0.15) -> Bool {
                        lock.lock()
                        defer { lock.unlock() }
                        let now = Date()
                        guard now.timeIntervalSince(lastEmit) >= interval else { return false }
                        lastEmit = now
                        return true
                    }
                }
                let throttle = ProgressThrottle()

                let onEvent: @Sendable (DownloadEvent) -> Void = { [weak self] event in
                    switch event {
                    case .progress(let downloaded, let total, let speed):
                        guard throttle.shouldEmit() else { return }

                        Task { @MainActor [weak self] in
                            self?.applyProgress(id: id, downloaded: downloaded, total: total, speed: speed)
                        }
                    case .title(let title):
                        Task { @MainActor [weak self] in
                            self?.mutateJob(id: id) { $0.title = title }
                        }
                    case .converting:
                        Task { @MainActor [weak self] in
                            self?.mutateJob(id: id) {
                                $0.converting = true
                                $0.progress = 1.0
                                $0.speed = nil
                            }
                            self?.onMenuBarStateChanged?()
                        }
                    case .destination(let dest):
                        Task { @MainActor [weak self] in
                            self?.mutateJob(id: id) {
                                if !$0.destinations.contains(dest) {
                                    $0.destinations.append(dest)
                                }
                            }
                        }
                    case .file(let path):
                        Task { @MainActor [weak self] in
                            self?.mutateJob(id: id) { $0.file = path }
                        }
                    }
                }

                // Always attempt without browser cookies first so session cookies are only decrypted/sent
                // when a post actually requires sign-in.
                do {
                    let files = try Downloader.download(
                        ytdlp: tools.ytdlp,
                        url: url,
                        platform: platform,
                        format: format,
                        settings: currentSettings,
                        ffmpeg: tools.ffmpeg,
                        deno: tools.deno,
                        resuming: resuming,
                        useCookies: false,
                        stopper: control.stopper,
                        onEvent: onEvent
                    )
                    downloadResult = .success(files)
                } catch {
                    if currentSettings.cookiesBrowser != .none && control.halt == nil && !control.stopper.isStopped {
                        do {
                            let files = try Downloader.download(
                                ytdlp: tools.ytdlp,
                                url: url,
                                platform: platform,
                                format: format,
                                settings: currentSettings,
                                ffmpeg: tools.ffmpeg,
                                deno: tools.deno,
                                resuming: resuming,
                                useCookies: true,
                                stopper: control.stopper,
                                onEvent: onEvent
                            )
                            downloadResult = .success(files)
                        } catch let retryErr {
                            downloadResult = .failure(retryErr)
                        }
                    } else {
                        downloadResult = .failure(error)
                    }
                }
            }

            await limiter.release()

            // 4. Finalize job status on MainActor.
            let halt = control.halt
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.forgetControl(id: id, control: control)
                self.finalizeJob(id: id, result: downloadResult, halt: halt)
            }
        }
    }

    private func applyProgress(id: UInt64, downloaded: Double, total: Double?, speed: Double?) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }),
              jobs[idx].status == .downloading else { return }
        if let total, total > 0 {
            jobs[idx].progress = min(max(downloaded / total, 0.0), 1.0)
        }
        jobs[idx].speed = speed
        onMenuBarStateChanged?()
    }

    private func mutateJob(id: UInt64, _ mutate: (inout Job) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[idx])
    }

    private func forgetControl(id: UInt64, control: JobRunControl) {
        if controls[id] === control {
            controls.removeValue(forKey: id)
        }
    }

    private func finalizeJob(id: UInt64, result: Result<[String], Error>, halt: HaltReason?) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[idx].speed = nil
        jobs[idx].converting = false

        var leftovers: [String] = []
        let format = jobs[idx].format

        switch (result, halt) {
        case (.success(let files), _):
            jobs[idx].status = .done
            jobs[idx].progress = 1.0
            jobs[idx].file = files.last
            jobs[idx].error = nil
        case (.failure, .pause):
            jobs[idx].status = .paused
        case (.failure, .stop):
            jobs[idx].status = .stopped
            jobs[idx].progress = 0.0
            leftovers = jobs[idx].destinations
            jobs[idx].destinations = []
        case (.failure(let err), nil):
            jobs[idx].status = .error
            jobs[idx].error = err.localizedDescription
        }

        let finishedJob = jobs[idx]
        persistHistory()

        if finishedJob.status == .done && !hasActiveDownloads {
            flashCompletionCheckmark()
        }
        onMenuBarStateChanged?()

        if !leftovers.isEmpty {
            let dir = settings.downloadDir
            Task.detached(priority: .utility) {
                Downloader.removePartialFiles(destinations: leftovers, format: format, downloadDir: dir)
            }
        }

        if !isQuitting && (finishedJob.status == .done || finishedJob.status == .error) {
            onJobCompleted?(finishedJob)
        }
    }

    private func flashCompletionCheckmark() {
        checkmarkResetTask?.cancel()
        recentlyCompleted = true
        checkmarkResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.recentlyCompleted = false
            self?.onMenuBarStateChanged?()
        }
    }

    private func persistHistory() {
        let snapshot = jobs
        let store = historyStore
        historyWriteQueue.async {
            store.save(snapshot)
        }
    }
}
