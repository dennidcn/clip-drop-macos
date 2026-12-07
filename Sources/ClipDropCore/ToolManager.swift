import CryptoKit
import Darwin
import Foundation

/// Locates or downloads SHA-256 verified helper binaries (`yt-dlp`, `ffmpeg`/`ffprobe`, `Deno`)
/// into `~/Library/Application Support/ClipDrop/bin`, preferring trusted system/Homebrew installs when present.
public actor ToolManager {
    public static let maxChecksumBytes = 128 * 1024
    public static let maxBinaryBytes: Int64 = 100 * 1024 * 1024
    public static let maxToolZipBytes: Int64 = 350 * 1024 * 1024
    public static let maxToolExeBytes: Int64 = 250 * 1024 * 1024

    private static let ytdlpRepo = "yt-dlp/yt-dlp"
    private static let ytdlpAsset = "yt-dlp_macos"
    private static let denoRepo = "denoland/deno"
    private static let ffmpegServerOrigin = "https://ffmpeg.martin-riedl.de"
    private static let ffmpegRetryAfter: TimeInterval = 30

    private static let githubAllowedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
    ]
    private static let ffmpegAllowedHosts: Set<String> = [
        "ffmpeg.martin-riedl.de",
    ]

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

    /// Fixed standard macOS binary search directories (intentionally excludes arbitrary `$PATH` entries).
    public static func systemSearchPaths() -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    }

    /// Verifies that `url` points to an executable regular file owned by root or the current user,
    /// and that neither the executable nor its parent directory is world-writable.
    public static func isSafeExecutable(at url: URL) -> Bool {
        let fm = FileManager.default
        guard url.path.hasPrefix("/"), fm.isExecutableFile(atPath: url.path) else {
            return false
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard checkStatSafe(path: resolved.path, requireRegularFile: true) else {
            return false
        }
        let parent = resolved.deletingLastPathComponent()
        guard checkStatSafe(path: parent.path, requireRegularFile: false) else {
            return false
        }
        return true
    }

    private static func checkStatSafe(path: String, requireRegularFile: Bool) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let mode = st.st_mode
        if requireRegularFile {
            guard (mode & S_IFMT) == S_IFREG else { return false }
        } else {
            guard (mode & S_IFMT) == S_IFDIR else { return false }
        }
        // Reject world-writable files or directories.
        if (mode & S_IWOTH) != 0 {
            return false
        }
        // Must be owned by root or the current user.
        let currentUID = getuid()
        guard st.st_uid == 0 || st.st_uid == currentUID else {
            return false
        }
        return true
    }

    public static func findExecutableOnSystem(named name: String, versionArg: String) -> URL? {
        for dir in systemSearchPaths() {
            guard checkStatSafe(path: dir, requireRegularFile: false) else { continue }
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if isSafeExecutable(at: candidate), runs(candidate, arg: versionArg) {
                return candidate
            }
        }
        return nil
    }

    public static func runs(_ executable: URL, arg: String) -> Bool {
        guard isSafeExecutable(at: executable) else { return false }
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = [arg]
        proc.environment = ContainedProcess.sanitizedEnvironment()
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

    private static func captureVersion(_ executable: URL, arg: String = "--version") -> String? {
        guard isSafeExecutable(at: executable) else { return nil }
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = [arg]
        proc.environment = ContainedProcess.sanitizedEnvironment()
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        } catch {
            return nil
        }
    }

    // MARK: - Public API

    /// Returns a usable yt-dlp binary (managed, else trusted system path, else downloads verified `yt-dlp_macos`).
    public func ensureYtDlp() async throws -> URL {
        if let cached = cachedYtDlp, Self.isSafeExecutable(at: cached) {
            return cached
        }
        let managed = binDirectory.appendingPathComponent("yt-dlp")
        if Self.isSafeExecutable(at: managed) {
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
        if let cached = cachedFFmpeg, Self.isSafeExecutable(at: cached) {
            return cached
        }
        let managed = binDirectory.appendingPathComponent("ffmpeg")
        if Self.isSafeExecutable(at: managed) {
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
        if let cached = cachedDeno, Self.isSafeExecutable(at: cached) {
            return cached
        }
        let managed = binDirectory.appendingPathComponent("deno")
        if Self.isSafeExecutable(at: managed) {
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

    /// Updates yt-dlp by installing the latest SHA-256 verified managed binary directly
    /// (avoids `yt-dlp -U`, which honors external config files and bypasses ClipDrop's installer).
    public func updateYtDlp() async throws -> String {
        if let inFlight = ytdlpInstallTask {
            let installed = try await inFlight.value
            if let version = Self.captureVersion(installed) {
                return "yt-dlp \(version) is installed (SHA-256 verified)."
            }
            return "Installed latest verified yt-dlp."
        }

        setStatus(.installingEngine)
        let binDir = binDirectory
        let task = Task<URL, Error> {
            try await Self.installManagedYtDlp(into: binDir)
        }
        ytdlpInstallTask = task
        do {
            let managed = try await task.value
            ytdlpInstallTask = nil
            cachedYtDlp = managed
            setStatus(.ready)
            if let version = Self.captureVersion(managed) {
                return "yt-dlp \(version) is ready (SHA-256 verified)."
            }
            return "Installed latest verified yt-dlp."
        } catch {
            ytdlpInstallTask = nil
            setStatus(.error(error.localizedDescription))
            throw error
        }
    }

    // MARK: - Verified Installers

    private final class RestrictedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let allowedHosts: Set<String>

        init(allowedHosts: Set<String>) {
            self.allowedHosts = allowedHosts
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let url = request.url,
                  url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  allowedHosts.contains(host)
            else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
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

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpAdditionalHeaders = ["User-Agent": "ClipDrop/1.0"]
        return URLSession(configuration: config)
    }

    private static func validateResponseURL(_ response: HTTPURLResponse, allowedHosts: Set<String>) throws {
        guard let finalURL = response.url,
              finalURL.scheme?.lowercased() == "https",
              let host = finalURL.host?.lowercased(),
              allowedHosts.contains(host)
        else {
            throw ClipDropError.toolInstallFailed("Blocked redirect to untrusted download host.")
        }
    }

    private static func fetchText(
        from url: URL,
        allowedHosts: Set<String>,
        session: URLSession
    ) async throws -> String {
        let delegate = RestrictedRedirectDelegate(allowedHosts: allowedHosts)
        let (data, response) = try await session.data(from: url, delegate: delegate)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ClipDropError.toolInstallFailed("Failed to fetch checksum from \(url.host ?? "server").")
        }
        try validateResponseURL(http, allowedHosts: allowedHosts)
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
        allowedHosts: Set<String>,
        session: URLSession
    ) async throws -> String {
        let delegate = RestrictedRedirectDelegate(allowedHosts: allowedHosts)
        let (bytes, response) = try await session.bytes(from: url, delegate: delegate)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ClipDropError.toolInstallFailed("Download failed from \(url.host ?? "server").")
        }
        try validateResponseURL(http, allowedHosts: allowedHosts)

        let fm = FileManager.default
        // Open exclusively with O_NOFOLLOW | O_CREAT | O_EXCL and mode 0600 to prevent symlink races.
        let fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw ClipDropError.toolInstallFailed("Failed to create temporary download file.")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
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

    /// Resolves `https://github.com/<repo>/releases/latest` once to its exact versioned download base
    /// (`https://github.com/<repo>/releases/download/<tag>`) so checksum and asset always match the same release.
    private static func resolvePinnedGitHubReleaseBase(repo: String, session: URLSession) async throws -> String {
        let latestURL = URL(string: "https://github.com/\(repo)/releases/latest")!
        let delegate = NoRedirectDelegate()
        var req = URLRequest(url: latestURL)
        req.httpMethod = "GET"

        let (_, response) = try await session.data(for: req, delegate: delegate)
        guard let http = response as? HTTPURLResponse,
              (300...399).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let resolved = URL(string: location, relativeTo: latestURL)?.absoluteURL,
              resolved.scheme?.lowercased() == "https",
              resolved.host?.lowercased() == "github.com",
              resolved.query == nil,
              resolved.fragment == nil
        else {
            throw ClipDropError.toolInstallFailed("Could not resolve latest release tag for \(repo).")
        }

        let expectedPrefix = "/\(repo)/releases/tag/"
        guard resolved.path.hasPrefix(expectedPrefix) else {
            throw ClipDropError.toolInstallFailed("Unexpected release redirect path for \(repo).")
        }
        let tag = String(resolved.path.dropFirst(expectedPrefix.count))
        guard !tag.isEmpty,
              tag.count <= 128,
              !tag.contains("/"),
              !tag.contains(".."),
              tag.unicodeScalars.allSatisfy({ scalar in
                  let v = scalar.value
                  return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
                      || v == 45 || v == 46 || v == 95 || v == 43
              })
        else {
            throw ClipDropError.toolInstallFailed("Invalid release tag format for \(repo).")
        }
        return "https://github.com/\(repo)/releases/download/\(tag)"
    }

    private static func installAtomically(from stagedFile: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: stagedFile)
        } else {
            try fm.moveItem(at: stagedFile, to: destination)
        }
    }

    private static func installManagedYtDlp(into binDir: URL) async throws -> URL {
        try AppPaths.ensurePrivateDirectory(binDir)
        let fm = FileManager.default
        let staging = binDir.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try AppPaths.ensurePrivateDirectory(staging)
        defer { try? fm.removeItem(at: staging) }

        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let releaseBase = try await resolvePinnedGitHubReleaseBase(repo: ytdlpRepo, session: session)
        let sumsURL = URL(string: "\(releaseBase)/SHA2-256SUMS")!
        let sumsText = try await fetchText(from: sumsURL, allowedHosts: githubAllowedHosts, session: session)
        guard let expected = ChecksumParser.parseSHA256Sum(sumsText, assetName: ytdlpAsset) else {
            throw ClipDropError.toolInstallFailed("SHA-256 checksum for \(ytdlpAsset) not found.")
        }

        let stagedBinary = staging.appendingPathComponent("yt-dlp")
        let binaryURL = URL(string: "\(releaseBase)/\(ytdlpAsset)")!
        let actual = try await downloadHashed(
            from: binaryURL,
            to: stagedBinary,
            maxBytes: maxBinaryBytes,
            allowedHosts: githubAllowedHosts,
            session: session
        )

        guard actual == expected else {
            throw ClipDropError.toolInstallFailed("yt-dlp SHA-256 verification failed.")
        }

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedBinary.path)
        guard runs(stagedBinary, arg: "--version") else {
            throw ClipDropError.toolInstallFailed("Downloaded yt-dlp did not run.")
        }

        let dest = binDir.appendingPathComponent("yt-dlp")
        try installAtomically(from: stagedBinary, to: dest)
        return dest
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
              resolved.scheme?.lowercased() == "https",
              resolved.host?.lowercased() == "ffmpeg.martin-riedl.de",
              resolved.path.hasSuffix(".zip"),
              resolved.query == nil,
              resolved.fragment == nil
        else {
            throw ClipDropError.toolInstallFailed("Could not resolve latest \(toolName) download URL (HTTP \(http.statusCode)).")
        }
        return resolved
    }

    private static func installManagedFFmpeg(into binDir: URL) async throws -> URL {
        try AppPaths.ensurePrivateDirectory(binDir)
        let fm = FileManager.default
        let staging = binDir.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try AppPaths.ensurePrivateDirectory(staging)
        defer { try? fm.removeItem(at: staging) }

        let session = makeSession()
        defer { session.invalidateAndCancel() }

        // Install ffprobe first so ffmpeg's presence marks the pair as complete.
        var lastInstalled: URL?
        for toolName in ["ffprobe", "ffmpeg"] {
            let zipURL = try await resolvePinnedFFmpegURL(toolName: toolName)
            let sumsURL = URL(string: zipURL.absoluteString + ".sha256")!
            let sumsText = try await fetchText(from: sumsURL, allowedHosts: ffmpegAllowedHosts, session: session)
            let assetName = "\(toolName).zip"
            guard let expected = ChecksumParser.parseSHA256Sum(sumsText, assetName: assetName) else {
                throw ClipDropError.toolInstallFailed("SHA-256 checksum for \(assetName) not found.")
            }

            let zipPath = staging.appendingPathComponent("\(toolName).zip")
            let actual = try await downloadHashed(
                from: zipURL,
                to: zipPath,
                maxBytes: maxToolZipBytes,
                allowedHosts: ffmpegAllowedHosts,
                session: session
            )
            guard actual == expected else {
                throw ClipDropError.toolInstallFailed("\(toolName) SHA-256 verification failed.")
            }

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
        try AppPaths.ensurePrivateDirectory(binDir)
        let fm = FileManager.default
        let staging = binDir.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try AppPaths.ensurePrivateDirectory(staging)
        defer { try? fm.removeItem(at: staging) }

        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let releaseBase = try await resolvePinnedGitHubReleaseBase(repo: denoRepo, session: session)
        let asset = hostDenoAsset
        let sumsURL = URL(string: "\(releaseBase)/\(asset).sha256sum")!
        let sumsText = try await fetchText(from: sumsURL, allowedHosts: githubAllowedHosts, session: session)
        guard let expected = ChecksumParser.parse(sumsText, assetName: asset) else {
            throw ClipDropError.toolInstallFailed("SHA-256 checksum for \(asset) not found.")
        }

        let zipPath = staging.appendingPathComponent(asset)
        let zipURL = URL(string: "\(releaseBase)/\(asset)")!
        let actual = try await downloadHashed(
            from: zipURL,
            to: zipPath,
            maxBytes: maxToolZipBytes,
            allowedHosts: githubAllowedHosts,
            session: session
        )
        guard actual == expected else {
            throw ClipDropError.toolInstallFailed("Deno SHA-256 verification failed.")
        }

        return try extractSingleExecutable(
            fromZip: zipPath,
            executableName: "deno",
            into: binDir,
            versionArg: "--version"
        )
    }

    /// Pre-inspects `zipPath` with `unzip -Z -l` before extraction to reject symlinks, directories,
    /// special entries, duplicate entries, and decompression bombs exceeding `maxBytes`.
    public static func inspectZipEntry(
        zipPath: URL,
        executableName: String,
        maxBytes: Int64 = maxToolExeBytes
    ) throws -> Int64 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-Z", "-l", zipPath.path, executableName]
        proc.environment = ContainedProcess.sanitizedEnvironment()
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw ClipDropError.toolInstallFailed("Failed to inspect archive for \(executableName).")
        }

        let text = String(decoding: data, as: UTF8.self)
        var matchedSizes: [Int64] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let parts = line.split(whereSeparator: \.isWhitespace)
            // Standard `unzip -Z -l` entry row:
            // <mode> <ver> <host> <uncompressed_size> <type> <compressed_size> <method> <date> <time> <name>
            guard parts.count >= 10 else { continue }
            let entryName = parts[9...].joined(separator: " ")
            guard entryName == executableName else { continue }

            let mode = String(parts[0])
            guard let firstChar = mode.first, firstChar == "-" || firstChar == "?" else {
                throw ClipDropError.toolInstallFailed("Refusing to extract non-regular entry '\(executableName)' from archive.")
            }
            guard let uncompressedSize = Int64(parts[3]), uncompressedSize > 0 else {
                throw ClipDropError.toolInstallFailed("Archive entry '\(executableName)' has invalid size.")
            }
            guard uncompressedSize <= maxBytes else {
                throw ClipDropError.toolInstallFailed("\(executableName) in archive exceeds maximum allowed size.")
            }
            matchedSizes.append(uncompressedSize)
        }

        guard matchedSizes.count == 1 else {
            throw ClipDropError.toolInstallFailed("\(executableName) was missing or ambiguous in archive.")
        }
        return matchedSizes[0]
    }

    public static func extractSingleExecutable(
        fromZip zipPath: URL,
        executableName: String,
        into binDir: URL,
        versionArg: String
    ) throws -> URL {
        // Validate archive metadata (regular file, not symlink, within uncompressed size cap) BEFORE extracting.
        _ = try inspectZipEntry(zipPath: zipPath, executableName: executableName, maxBytes: maxToolExeBytes)

        let fm = FileManager.default
        try AppPaths.ensurePrivateDirectory(binDir)
        let staging = binDir.appendingPathComponent(".extract-\(UUID().uuidString)", isDirectory: true)
        try AppPaths.ensurePrivateDirectory(staging)
        defer { try? fm.removeItem(at: staging) }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.environment = ContainedProcess.sanitizedEnvironment()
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

        // Verify via lstat that the extracted entry is a regular file (NOT a symlink) before chmod/codesign/move.
        var st = stat()
        guard lstat(extracted.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw ClipDropError.toolInstallFailed("Extracted \(executableName) is not a regular file.")
        }
        guard st.st_size > 0, Int64(st.st_size) <= maxToolExeBytes else {
            throw ClipDropError.toolInstallFailed("\(executableName) in archive is unexpectedly large.")
        }

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path)

        // Ensure Apple Silicon accepts the extracted binary even if unsigned upstream (run on staged regular file).
        if !runs(extracted, arg: versionArg) {
            let codesign = Process()
            codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            codesign.environment = ContainedProcess.sanitizedEnvironment()
            codesign.arguments = ["--force", "--sign", "-", extracted.path]
            codesign.standardOutput = FileHandle.nullDevice
            codesign.standardError = FileHandle.nullDevice
            try? codesign.run()
            codesign.waitUntilExit()
        }

        guard runs(extracted, arg: versionArg) else {
            throw ClipDropError.toolInstallFailed("The downloaded \(executableName) did not run.")
        }

        let dest = binDir.appendingPathComponent(executableName)
        try installAtomically(from: extracted, to: dest)
        return dest
    }
}
