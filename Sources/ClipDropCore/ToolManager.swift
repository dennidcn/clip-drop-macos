import CryptoKit
import Foundation

/// Locates or downloads SHA-256 verified helper binaries (`yt-dlp`, `ffmpeg`/`ffprobe`, `Deno`)
/// into `~/Library/Application Support/ClipDrop/bin`, preferring Homebrew/system installs when present.
public actor ToolManager {
    public static let maxChecksumBytes = 128 * 1024
    public static let maxBinaryBytes: Int64 = 100 * 1024 * 1024
    public static let maxToolZipBytes: Int64 = 350 * 1024 * 1024
    public static let maxToolExeBytes: Int64 = 250 * 1024 * 1024

    private static let ytdlpReleaseBase = "https://github.com/yt-dlp/yt-dlp/releases/latest/download"
    private static let ytdlpAsset = "yt-dlp_macos"
    private static let denoReleaseBase = "https://github.com/denoland/deno/releases/latest/download"
    private static let ffmpegServerOrigin = "https://ffmpeg.martin-riedl.de"
    private static let ffmpegRetryAfter: TimeInterval = 30

    private static var hostFFmpegArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }

    private static var hostDenoAsset: String {
        #if arch(arm64)
        return "deno-aarch64-apple-darwin.zip"
        #else
        return "deno-x86_64-apple-darwin.zip"
        #endif
    }

    public let binDirectory: URL
    private let onStatusChange: (@Sendable (ToolStatus) -> Void)?

    private var cachedYtDlp: URL?
    private var cachedFFmpeg: URL?
    private var cachedDeno: URL?

    private var ytdlpInstallTask: Task<URL, Error>?
    private var ffmpegInstallTask: Task<URL, Error>?
    private var denoInstallTask: Task<URL, Error>?

    private var ffmpegLastFailure: (date: Date, message: String)?
    private var denoFailedThisSession = false
    private var activeToolSetups = 0
    private var currentStatus: ToolStatus = .unknown

    public init(
        binDirectory: URL = AppPaths.binDirectory(),
        onStatusChange: (@Sendable (ToolStatus) -> Void)? = nil
    ) {
        self.binDirectory = binDirectory
        self.onStatusChange = onStatusChange
    }

    public func status() -> ToolStatus {
        currentStatus
    }

    private func setStatus(_ newStatus: ToolStatus) {
        currentStatus = newStatus
        onStatusChange?(newStatus)
    }

    // MARK: - Tool Discovery

    /// Standard macOS binary search directories (GUI apps do not inherit shell PATH).
    public static func systemSearchPaths() -> [String] {
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for part in envPath.split(separator: ":") {
                let s = String(part)
                if s.hasPrefix("/") && !dirs.contains(s) {
                    dirs.append(s)
                }
            }
        }
        return dirs
    }

    public static func findExecutableOnSystem(named name: String, versionArg: String) -> URL? {
        let fm = FileManager.default
        for dir in systemSearchPaths() {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path), runs(candidate, arg: versionArg) {
                return candidate
            }
        }
        return nil
    }

    public static func runs(_ executable: URL, arg: String) -> Bool {
        guard executable.path.hasPrefix("/") else { return false }
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = [arg]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Public API

    /// Returns a usable yt-dlp binary (managed, else system PATH, else downloads verified `yt-dlp_macos`).
    public func ensureYtDlp() async throws -> URL {
        let fm = FileManager.default
        if let cached = cachedYtDlp, fm.isExecutableFile(atPath: cached.path) {
            return cached
        }
        let managed = binDirectory.appendingPathComponent("yt-dlp")
        if fm.isExecutableFile(atPath: managed.path) {
            cachedYtDlp = managed
            setStatus(.ready)
            return managed
        }
        if let sys = Self.findExecutableOnSystem(named: "yt-dlp", versionArg: "--version") {
            cachedYtDlp = sys
            setStatus(.ready)
            return sys
        }
        if let inFlight = ytdlpInstallTask {
            return try await inFlight.value
        }

        setStatus(.installingEngine)
        let binDir = binDirectory
        let task = Task<URL, Error> {
            try await Self.installManagedYtDlp(into: binDir)
        }
        ytdlpInstallTask = task
        do {
            let installed = try await task.value
            ytdlpInstallTask = nil
            cachedYtDlp = installed
            setStatus(.ready)
            return installed
        } catch {
            ytdlpInstallTask = nil
            setStatus(.error(error.localizedDescription))
            throw error
        }
    }

    /// Resolves yt-dlp, ffmpeg (required for MP3 / YouTube, opportunistic for others), and Deno (YouTube).
    public func resolveTools(for platform: Platform, format: DownloadFormat) async throws -> (ytdlp: URL, ffmpeg: URL?, deno: URL?) {
        let ytdlp = try await ensureYtDlp()
        let needsFFmpeg = format.needsFFmpeg(for: platform)
        let needsDeno = platform.needsJSRuntime

        if needsFFmpeg || needsDeno {
            activeToolSetups += 1
        }
        defer {
            if needsFFmpeg || needsDeno {
                activeToolSetups = max(0, activeToolSetups - 1)
                if activeToolSetups == 0 && currentStatus == .installingTools {
                    setStatus(.ready)
                }
            }
        }

        let ffmpeg = try await ensureFFmpeg(installIfMissing: needsFFmpeg)
        let deno: URL? = needsDeno ? await ensureDeno() : nil
        return (ytdlp, ffmpeg, deno)
    }

    public func ensureFFmpeg(installIfMissing: Bool) async throws -> URL? {
        let fm = FileManager.default
        if let cached = cachedFFmpeg, fm.isExecutableFile(atPath: cached.path) {
            return cached
        }
        let managed = binDirectory.appendingPathComponent("ffmpeg")
        if fm.isExecutableFile(atPath: managed.path) {
            cachedFFmpeg = managed
            return managed
        }
        if let sys = Self.findExecutableOnSystem(named: "ffmpeg", versionArg: "-version") {
            cachedFFmpeg = sys
            return sys
        }
        if !installIfMissing {
            return nil
        }
        if let inFlight = ffmpegInstallTask {
            return try await inFlight.value
        }
        if let failure = ffmpegLastFailure, Date().timeIntervalSince(failure.date) < Self.ffmpegRetryAfter {
            throw ClipDropError.toolInstallFailed("Couldn't get ffmpeg: \(failure.message)")
        }

        setStatus(.installingTools)
        let binDir = binDirectory
        let task = Task<URL, Error> {
            try await Self.installManagedFFmpeg(into: binDir)
        }
        ffmpegInstallTask = task
        do {
            let installed = try await task.value
            ffmpegInstallTask = nil
            ffmpegLastFailure = nil
            cachedFFmpeg = installed
            return installed
        } catch {
            ffmpegInstallTask = nil
            ffmpegLastFailure = (Date(), error.localizedDescription)
            throw ClipDropError.toolInstallFailed("Couldn't get ffmpeg: \(error.localizedDescription)")
        }
    }

    /// Deno is optional (YouTube still works with fewer formats if unavailable), so failure is logged and not fatal.
    public func ensureDeno() async -> URL? {
        let fm = FileManager.default
        if let cached = cachedDeno, fm.isExecutableFile(atPath: cached.path) {
            return cached
        }
        let managed = binDirectory.appendingPathComponent("deno")
        if fm.isExecutableFile(atPath: managed.path) {
            cachedDeno = managed
            return managed
        }
        if let sys = Self.findExecutableOnSystem(named: "deno", versionArg: "--version") {
            cachedDeno = sys
            return sys
        }
        if denoFailedThisSession {
            return nil
        }
        if let inFlight = denoInstallTask {
            return try? await inFlight.value
        }

        setStatus(.installingTools)
        let binDir = binDirectory
        let task = Task<URL, Error> {
            try await Self.installManagedDeno(into: binDir)
        }
        denoInstallTask = task
        do {
            let installed = try await task.value
            denoInstallTask = nil
            cachedDeno = installed
            return installed
        } catch {
            denoInstallTask = nil
            denoFailedThisSession = true
            fputs("[clipdrop] couldn't install Deno, continuing without it: \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    /// Updates yt-dlp (installs managed binary if currently using system copy, else runs `yt-dlp -U`).
    public func updateYtDlp() async throws -> String {
        let current = try await ensureYtDlp()
        if !current.path.hasPrefix(binDirectory.path) {
            setStatus(.installingEngine)
            do {
                let managed = try await Self.installManagedYtDlp(into: binDirectory)
                cachedYtDlp = managed
                setStatus(.ready)
                return "Installed latest verified yt-dlp."
            } catch {
                setStatus(.error(error.localizedDescription))
                throw error
            }
        }

        let output = try await Task.detached(priority: .userInitiated) { () throws -> String in
            let proc = Process()
            proc.executableURL = current
            proc.arguments = ["-U"]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let combined = (String(data: outData, encoding: .utf8) ?? "") + (String(data: errData, encoding: .utf8) ?? "")
            let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
            if proc.terminationStatus == 0 {
                return trimmed.isEmpty ? "yt-dlp is up to date." : trimmed
            }
            throw ClipDropError.toolInstallFailed(trimmed.isEmpty ? "yt-dlp update failed." : trimmed)
        }.value

        return output
    }

    // MARK: - Verified Installers

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpAdditionalHeaders = ["User-Agent": "ClipDrop/1.0"]
        return URLSession(configuration: config)
    }

    private static func fetchText(from url: URL, session: URLSession) async throws -> String {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ClipDropError.toolInstallFailed("Failed to fetch checksum from \(url.host ?? "server").")
        }
        guard data.count <= maxChecksumBytes else {
            throw ClipDropError.toolInstallFailed("Checksum response exceeded size limit.")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClipDropError.toolInstallFailed("Checksum response was not valid UTF-8.")
        }
        return text
    }

    /// Downloads `url` to `destination` while computing SHA-256 and enforcing `maxBytes`.
    private static func downloadHashed(
        from url: URL,
        to destination: URL,
        maxBytes: Int64,
        session: URLSession
    ) async throws -> String {
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ClipDropError.toolInstallFailed("Download failed from \(url.host ?? "server").")
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }
        fm.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var total: Int64 = 0

        for try await byte in bytes {
            buffer.append(byte)
            total += 1
            if total > maxBytes {
                try? handle.close()
                try? fm.removeItem(at: destination)
                throw ClipDropError.toolInstallFailed("Download exceeded maximum allowed size.")
            }
            if buffer.count >= 64 * 1024 {
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func installManagedYtDlp(into binDir: URL) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let sumsURL = URL(string: "\(ytdlpReleaseBase)/SHA2-256SUMS")!
        let sumsText = try await fetchText(from: sumsURL, session: session)
        guard let expected = ChecksumParser.parseSHA256Sum(sumsText, assetName: ytdlpAsset) else {
            throw ClipDropError.toolInstallFailed("SHA-256 checksum for \(ytdlpAsset) not found.")
        }

        let tmpURL = binDir.appendingPathComponent("yt-dlp.part")
        let binaryURL = URL(string: "\(ytdlpReleaseBase)/\(ytdlpAsset)")!
        let actual = try await downloadHashed(from: binaryURL, to: tmpURL, maxBytes: maxBinaryBytes, session: session)

        guard actual == expected else {
            try? fm.removeItem(at: tmpURL)
            throw ClipDropError.toolInstallFailed("yt-dlp SHA-256 verification failed.")
        }

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpURL.path)
        let dest = binDir.appendingPathComponent("yt-dlp")
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        try fm.moveItem(at: tmpURL, to: dest)
        guard runs(dest, arg: "--version") else {
            try? fm.removeItem(at: dest)
            throw ClipDropError.toolInstallFailed("Downloaded yt-dlp did not run.")
        }
        return dest
    }

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    /// Resolves `ffmpeg.martin-riedl.de/redirect/latest/...` to its version-pinned URL so the
    /// `.sha256` and `.zip` are always fetched from the exact same release build.
    private static func resolvePinnedFFmpegURL(toolName: String) async throws -> URL {
        let redirectURL = URL(string: "\(ffmpegServerOrigin)/redirect/latest/macos/\(hostFFmpegArch)/release/\(toolName).zip")!
        let delegate = NoRedirectDelegate()
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: redirectURL)
        req.httpMethod = "GET"
        let (_, response) = try await session.data(for: req, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw ClipDropError.toolInstallFailed("Could not resolve latest \(toolName) download URL.")
        }
        guard (300...399).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let resolved = URL(string: location, relativeTo: redirectURL)?.absoluteURL,
              resolved.scheme == "https",
              resolved.host == "ffmpeg.martin-riedl.de"
        else {
            throw ClipDropError.toolInstallFailed("Could not resolve latest \(toolName) download URL (HTTP \(http.statusCode)).")
        }
        return resolved
    }

    private static func installManagedFFmpeg(into binDir: URL) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let session = makeSession()
        defer { session.invalidateAndCancel() }

        // Install ffprobe first so ffmpeg's presence marks the pair as complete.
        var lastInstalled: URL?
        for toolName in ["ffprobe", "ffmpeg"] {
            let zipURL = try await resolvePinnedFFmpegURL(toolName: toolName)
            let sumsURL = URL(string: zipURL.absoluteString + ".sha256")!
            let sumsText = try await fetchText(from: sumsURL, session: session)
            let assetName = "\(toolName).zip"
            guard let expected = ChecksumParser.parseSHA256Sum(sumsText, assetName: assetName) else {
                throw ClipDropError.toolInstallFailed("SHA-256 checksum for \(assetName) not found.")
            }

            let zipPath = binDir.appendingPathComponent("\(toolName).zip.part")
            let actual = try await downloadHashed(from: zipURL, to: zipPath, maxBytes: maxToolZipBytes, session: session)
            guard actual == expected else {
                try? fm.removeItem(at: zipPath)
                throw ClipDropError.toolInstallFailed("\(toolName) SHA-256 verification failed.")
            }

            defer { try? fm.removeItem(at: zipPath) }
            let installed = try extractSingleExecutable(
                fromZip: zipPath,
                executableName: toolName,
                into: binDir,
                versionArg: "-version"
            )
            lastInstalled = installed
        }

        guard let ffmpegURL = lastInstalled else {
            throw ClipDropError.toolInstallFailed("ffmpeg installation failed.")
        }
        return ffmpegURL
    }

    private static func installManagedDeno(into binDir: URL) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let asset = hostDenoAsset
        let sumsURL = URL(string: "\(denoReleaseBase)/\(asset).sha256sum")!
        let sumsText = try await fetchText(from: sumsURL, session: session)
        guard let expected = ChecksumParser.parse(sumsText, assetName: asset) else {
            throw ClipDropError.toolInstallFailed("SHA-256 checksum for \(asset) not found.")
        }

        let zipPath = binDir.appendingPathComponent("\(asset).part")
        let zipURL = URL(string: "\(denoReleaseBase)/\(asset)")!
        let actual = try await downloadHashed(from: zipURL, to: zipPath, maxBytes: maxToolZipBytes, session: session)
        guard actual == expected else {
            try? fm.removeItem(at: zipPath)
            throw ClipDropError.toolInstallFailed("Deno SHA-256 verification failed.")
        }

        defer { try? fm.removeItem(at: zipPath) }
        return try extractSingleExecutable(
            fromZip: zipPath,
            executableName: "deno",
            into: binDir,
            versionArg: "--version"
        )
    }

    private static func extractSingleExecutable(
        fromZip zipPath: URL,
        executableName: String,
        into binDir: URL,
        versionArg: String
    ) throws -> URL {
        let fm = FileManager.default
        let staging = binDir.appendingPathComponent(".extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // -j junk paths (extracts flat into staging), explicit entry name prevents traversal.
        unzip.arguments = ["-o", "-j", zipPath.path, executableName, "-d", staging.path]
        unzip.standardOutput = FileHandle.nullDevice
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else {
            throw ClipDropError.toolInstallFailed("Failed to extract \(executableName) from archive.")
        }

        let extracted = staging.appendingPathComponent(executableName)
        guard fm.fileExists(atPath: extracted.path) else {
            throw ClipDropError.toolInstallFailed("\(executableName) was missing from archive.")
        }

        if let attrs = try? fm.attributesOfItem(atPath: extracted.path),
           let size = attrs[.size] as? Int64,
           size > maxToolExeBytes {
            throw ClipDropError.toolInstallFailed("\(executableName) in archive is unexpectedly large.")
        }

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path)

        let dest = binDir.appendingPathComponent(executableName)
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        try fm.moveItem(at: extracted, to: dest)

        // Ensure Apple Silicon accepts the extracted binary even if unsigned upstream.
        if !runs(dest, arg: versionArg) {
            let codesign = Process()
            codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            codesign.arguments = ["--force", "--sign", "-", dest.path]
            codesign.standardOutput = FileHandle.nullDevice
            codesign.standardError = FileHandle.nullDevice
            try? codesign.run()
            codesign.waitUntilExit()
        }

        guard runs(dest, arg: versionArg) else {
            try? fm.removeItem(at: dest)
            throw ClipDropError.toolInstallFailed("The downloaded \(executableName) did not run.")
        }
        return dest
    }
}
