import Darwin
import Foundation

public enum DownloadEvent: Equatable, Sendable {
    case title(String)
    case progress(downloaded: Double, total: Double?, speed: Double?)
    case converting
    case destination(String)
    case file(String)
}

/// Thread-safe handle allowing Pause/Stop to terminate a single download's POSIX process group.
public final class DownloadStopper: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var process: ContainedProcess?

    public init() {}

    public var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    public func stop() {
        lock.lock()
        stopped = true
        let proc = process
        lock.unlock()
        proc?.terminateGroup()
    }

    func attach(_ proc: ContainedProcess) {
        lock.lock()
        let shouldKill = stopped
        process = proc
        lock.unlock()
        if shouldKill {
            proc.terminateGroup()
        }
    }

    func detach() {
        lock.lock()
        process = nil
        lock.unlock()
    }
}

public enum Downloader {
    /// Maximum UTF-8 bytes buffered for a single stdout/stderr line from yt-dlp.
    public static let maxLineBytes = 64 * 1024
    /// Maximum error lines retained per download invocation.
    private static let maxStoredErrors = 50

    private static let thumbnailExtensions: Set<String> = ["webp", "jpg", "jpeg", "png", "avif"]
    private static let formatStreamPrefixRegex = try! NSRegularExpression(pattern: #"^f\d+\."#, options: [.caseInsensitive])

    /// Builds the exact yt-dlp arguments (everything before `-- <url>`).
    public static func buildArgs(
        platform: Platform,
        format: DownloadFormat,
        settings: AppSettings,
        ffmpeg: URL?,
        deno: URL?,
        resuming: Bool = false,
        useCookies: Bool = true
    ) -> [String] {
        var args: [String] = [
            // Never read yt-dlp config files or external plugin directories so stray files can't add --exec or run code.
            "--ignore-config",
            "--no-plugin-dirs",
            "--newline",
            "--progress",
            "--no-simulate",
            "--no-mtime",
            "--no-playlist",
            "--max-downloads", "10",
            "--max-filesize", format == .mp4 ? settings.videoQuality.maxFileSize : "2G",
            "--socket-timeout", "30",
            "--use-extractors", platform.allowedExtractors,
            // Skip live streams so they don't record indefinitely.
            "--match-filter", "!is_live",
            "-P", "home:\(settings.downloadDir)",
        ]

        if !resuming {
            // Allow re-downloading the same link cleanly; omitted when resuming a paused .part file.
            args.append("--force-overwrites")
        }

        if format == .mp3 {
            args += ["-o", "%(title).90s [%(id)s].%(ext)s"]
        } else {
            // Include resolution suffix (e.g. _1080p, _2160p) so 1080p and 4K downloads save side-by-side.
            args += ["-o", "\(platform.slug)_%(uploader_id,uploader|unknown).40s_%(id)s%(height&_{}p|)s.%(ext)s"]
        }

        // JSON formatting (%()j) escapes newlines in post titles so untrusted titles cannot spoof markers.
        args += [
            "--print", "before_dl:CDTITLE|%(title.0:120)j",
            "--print", "before_dl:CDDEST|%(filename)j",
            "--print", "after_move:CDFILE|%(filepath)j",
            "--progress-template",
            "download:CDPROG|%(progress.downloaded_bytes)s|%(progress.total_bytes,progress.total_bytes_estimate)s|%(progress.speed)s",
            "--progress-template",
            "postprocess:CDPP|%(progress.status)s|%(progress.postprocessor)s",
        ]

        if platform.needsJSRuntime, let deno {
            args += ["--js-runtimes", "deno:\(deno.path)"]
        }

        if format == .mp3 {
            if let ffmpeg {
                args += ["--ffmpeg-location", ffmpeg.path]
            }
            args += [
                "-f", "ba/b",
                "--extract-audio",
                "--audio-format", "mp3",
                "--audio-quality", "0",
                "--embed-metadata",
                "--embed-thumbnail",
                "--convert-thumbnails", "jpg",
            ]
        } else if let ffmpeg {
            args += ["--ffmpeg-location", ffmpeg.path]
            let selector: String
            switch settings.videoQuality {
            case .hd1080:
                selector = "bv*[vcodec^=avc1][height<=1080]+ba[ext=m4a]/bv*[height<=1080][ext=mp4]+ba[ext=m4a]/bv*[height<=1080]+ba/b"
            case .best4K:
                selector = "bv*[height<=2160][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=2160][vcodec^=av01]+ba[ext=m4a]/bv*[height<=2160][vcodec^=vp09]+ba[ext=m4a]/bv*[height<=2160]+ba/b"
            }
            args += ["-f", selector, "--merge-output-format", "mp4"]
        } else {
            args += ["-f", "b[ext=mp4]/b"]
        }

        if useCookies, let browser = settings.cookiesBrowser.ytDlpValue {
            args += ["--cookies-from-browser", browser]
        }

        return args
    }

    private static func isBiDiOrFormatControl(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x061C,            // Arabic Letter Mark
             0x200E, 0x200F,    // LRM, RLM
             0x202A...0x202E,   // LRE, RLE, PDF, LRO, RLO
             0x2066...0x2069,   // LRI, RLI, FSI, PDI
             0xFEFF:            // BOM / ZWNBSP
            return true
        default:
            return false
        }
    }

    public static func decodePrintedValue(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" || trimmed == "NA" {
            return nil
        }
        let decoded: String
        if trimmed.hasPrefix("\""),
           let data = trimmed.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(String.self, from: data) {
            decoded = parsed
        } else {
            decoded = trimmed
        }
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(decoded.unicodeScalars.count)
        for scalar in decoded.unicodeScalars {
            if isBiDiOrFormatControl(scalar) {
                continue
            }
            if scalar == "\n" || scalar == "\r" || CharacterSet.controlCharacters.contains(scalar) {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    public static func parseNumber(_ s: Substring) -> Double? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }

    /// Parses a `CDPROG|` or `CDPP|` line. Returns `(consumed, optionalEvent)`.
    public static func parseProgressLine(_ line: String) -> (consumed: Bool, event: DownloadEvent?) {
        if line.hasPrefix("CDPROG|") {
            let rest = line.dropFirst("CDPROG|".count)
            let parts = rest.split(separator: "|", omittingEmptySubsequences: false)
            let downloaded = parts.indices.contains(0) ? (parseNumber(parts[0]) ?? 0.0) : 0.0
            let total = parts.indices.contains(1) ? parseNumber(parts[1]) : nil
            let speed = parts.indices.contains(2) ? parseNumber(parts[2]) : nil
            return (true, .progress(downloaded: downloaded, total: total, speed: speed))
        }
        if line.hasPrefix("CDPP|") {
            let rest = line.dropFirst("CDPP|".count)
            if rest == "started|ExtractAudio" {
                return (true, .converting)
            }
            return (true, nil)
        }
        return (false, nil)
    }

    /// Verifies that `filePath` exists as a regular file inside `downloadDir` and has an allowed media extension.
    public static func validateDownloadedFile(_ filePath: String, downloadDir: String) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: downloadDir, isDirectory: &isDir), isDir.boolValue else {
            throw ClipDropError.fileValidationFailed("Download folder does not exist.")
        }
        guard fm.fileExists(atPath: filePath, isDirectory: &isDir) else {
            throw ClipDropError.fileValidationFailed("Downloaded file does not exist.")
        }
        guard !isDir.boolValue else {
            throw ClipDropError.fileValidationFailed("Target path is not a regular file.")
        }

        let canonDir = URL(fileURLWithPath: downloadDir).standardizedFileURL.resolvingSymlinksInPath()
        let canonFile = URL(fileURLWithPath: filePath).standardizedFileURL.resolvingSymlinksInPath()

        let dirPrefix = canonDir.path.hasSuffix("/") ? canonDir.path : canonDir.path + "/"
        guard canonFile.path.hasPrefix(dirPrefix) else {
            throw ClipDropError.fileValidationFailed("Refusing to access file outside the configured download folder.")
        }

        // Confirm via lstat that the canonical target is a regular file (reject FIFOs, sockets, devices).
        var st = stat()
        guard lstat(canonFile.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw ClipDropError.fileValidationFailed("Target path is not a regular file.")
        }

        let ext = canonFile.pathExtension.lowercased()
        guard !ext.isEmpty else {
            throw ClipDropError.fileValidationFailed("Downloaded file has no file extension.")
        }
        guard DownloadFormat.allowedMediaExtensions.contains(ext) else {
            throw ClipDropError.fileValidationFailed("Refusing to open unsupported file extension '.\(ext)'.")
        }
        return canonFile
    }

    /// Applies macOS quarantine metadata (`com.apple.quarantine`) to a newly downloaded media file (best-effort).
    public static func applyQuarantineAttribute(to url: URL) {
        let timestamp = String(format: "%08x", UInt32(max(0, Int(Date().timeIntervalSince1970))))
        let value = "0081;\(timestamp);ClipDrop;"
        let bytes = Array(value.utf8)
        _ = setxattr(url.path, "com.apple.quarantine", bytes, bytes.count, 0, 0)
    }

    /// Returns true only for known `yt-dlp` partial/intermediate filenames matching `stem`.
    /// Uses an explicit allowlist so unrelated user files in a shared download directory are never deleted.
    private static func isAllowedPartialFile(
        name: String,
        stem: String,
        destFileName: String,
        finishedExts: Set<String>
    ) -> Bool {
        guard name.hasPrefix(stem + ".") else { return false }
        let rest = String(name.dropFirst(stem.count + 1)).lowercased()
        guard !rest.isEmpty, !finishedExts.contains(rest) else { return false }

        // Exact intermediate target reported by yt-dlp (e.g. `Song [id].webm` before MP3 conversion).
        if name == destFileName {
            return true
        }
        if rest == "part" || rest.hasSuffix(".part") || rest.hasSuffix(".ytdl") || rest.contains(".part-frag") {
            return true
        }
        if rest.hasPrefix("temp.") {
            return true
        }
        let nsRest = rest as NSString
        if formatStreamPrefixRegex.firstMatch(in: rest, options: [], range: NSRange(location: 0, length: nsRest.length)) != nil {
            return true
        }
        if thumbnailExtensions.contains(rest) {
            return true
        }
        return false
    }

    /// Deletes partial/temp files left behind by a stopped download while preserving finished media
    /// and any unrelated files in `downloadDir`.
    public static func removePartialFiles(destinations: [String], format: DownloadFormat, downloadDir: String) {
        let fm = FileManager.default
        let finishedExts = format.finishedExtensions
        let canonDir = URL(fileURLWithPath: downloadDir).standardizedFileURL.resolvingSymlinksInPath()
        let dirPrefix = canonDir.path.hasSuffix("/") ? canonDir.path : canonDir.path + "/"

        var doomed: [URL] = []
        var seenPaths: Set<String> = []
        for dest in destinations {
            let destURL = URL(fileURLWithPath: dest)
            let parent = destURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            let destFileName = destURL.lastPathComponent
            let stem = destURL.deletingPathExtension().lastPathComponent
            guard !stem.isEmpty, stem != ".", stem != ".." else { continue }
            guard parent.path == canonDir.path || parent.path.hasPrefix(dirPrefix) else { continue }
            guard let entries = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else {
                continue
            }
            for entry in entries {
                let name = entry.lastPathComponent
                guard isAllowedPartialFile(
                    name: name,
                    stem: stem,
                    destFileName: destFileName,
                    finishedExts: finishedExts
                ) else {
                    continue
                }
                // Verify via lstat that entry is a regular file (never follow/delete symlinks or directories).
                var st = stat()
                guard lstat(entry.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                    continue
                }
                if seenPaths.insert(entry.path).inserted {
                    doomed.append(entry)
                }
            }
        }

        // Briefly retry in case a just-terminated process is still closing file handles.
        for _ in 0..<15 {
            doomed = doomed.filter { url in
                if !fm.fileExists(atPath: url.path) { return false }
                do {
                    try fm.removeItem(at: url)
                    return false
                } catch {
                    return fm.fileExists(atPath: url.path)
                }
            }
            if doomed.isEmpty { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Runs yt-dlp synchronously (call from a background thread/Task) and streams events.
    public static func download(
        ytdlp: URL,
        url: String,
        platform: Platform,
        format: DownloadFormat,
        settings: AppSettings,
        ffmpeg: URL?,
        deno: URL?,
        resuming: Bool = false,
        useCookies: Bool = true,
        stopper: DownloadStopper,
        onEvent: @escaping @Sendable (DownloadEvent) -> Void
    ) throws -> [String] {
        var validated = settings
        try validated.validate()

        guard let canonicalLink = LinkParser.canonicalizeSingle(url, expectedPlatform: platform) else {
            throw ClipDropError.noSupportedLink
        }

        if format.needsFFmpeg(for: platform) && ffmpeg == nil {
            let msg = format == .mp3
                ? "Converting to MP3 needs ffmpeg, which isn't available."
                : "\(platform.label) videos need ffmpeg, which isn't available."
            throw ClipDropError.downloadFailed(msg)
        }

        try FileManager.default.createDirectory(
            atPath: validated.downloadDir,
            withIntermediateDirectories: true
        )

        var args = buildArgs(
            platform: platform,
            format: format,
            settings: validated,
            ffmpeg: ffmpeg,
            deno: deno,
            resuming: resuming,
            useCookies: useCookies
        )
        args += ["--", canonicalLink.url]

        if stopper.isStopped {
            throw ClipDropError.stopped
        }

        let proc = try ContainedProcess.spawn(executable: ytdlp.path, arguments: args)
        stopper.attach(proc)
        defer { stopper.detach() }

        let nothingFound = format == .mp3
            ? "Nothing was saved. If this is a live stream, try again once it has ended."
            : "No video was found in this post. If it's a live stream, try again once it has ended."

        final class OutputCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var files: [String] = []
            private var errors: [String] = []

            func appendFile(_ path: String) {
                lock.lock()
                files.append(path)
                lock.unlock()
            }

            func appendError(_ msg: String) {
                lock.lock()
                if errors.count < Downloader.maxStoredErrors {
                    errors.append(msg)
                }
                lock.unlock()
            }

            func snapshot() -> (files: [String], errors: [String]) {
                lock.lock()
                defer { lock.unlock() }
                return (files, errors)
            }
        }

        let output = OutputCollector()
        let downloadDir = validated.downloadDir

        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            readLines(fd: proc.stdoutFD) { line in
                let (consumed, event) = parseProgressLine(line)
                if consumed {
                    if let event { onEvent(event) }
                } else if line.hasPrefix("CDTITLE|") {
                    if let title = decodePrintedValue(String(line.dropFirst("CDTITLE|".count))) {
                        onEvent(.title(title))
                    }
                } else if line.hasPrefix("CDDEST|") {
                    if let dest = decodePrintedValue(String(line.dropFirst("CDDEST|".count))) {
                        onEvent(.destination(dest))
                    }
                } else if line.hasPrefix("CDFILE|") {
                    if let rawFile = decodePrintedValue(String(line.dropFirst("CDFILE|".count))) {
                        do {
                            let validURL = try validateDownloadedFile(rawFile, downloadDir: downloadDir)
                            applyQuarantineAttribute(to: validURL)
                            output.appendFile(validURL.path)
                            onEvent(.file(validURL.path))
                        } catch {
                            output.appendError(error.localizedDescription)
                        }
                    }
                }
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            readLines(fd: proc.stderrFD) { line in
                if line.hasPrefix("ERROR: ") {
                    let msg = String(line.dropFirst("ERROR: ".count))
                    output.appendError(msg)
                } else {
                    // In quiet mode (implied by --print), yt-dlp writes progress lines to stderr.
                    let (_, event) = parseProgressLine(line)
                    if let event { onEvent(event) }
                }
            }
        }

        group.wait()
        let exitCode = proc.waitUntilExit()
        let (files, errors) = output.snapshot()

        if stopper.isStopped && (exitCode != 0 || files.isEmpty) {
            throw ClipDropError.stopped
        }

        // Exit code 101 is yt-dlp's standard code when --max-downloads is reached.
        if (exitCode == 0 || exitCode == 101) && !files.isEmpty {
            return files
        }

        if let lastErr = errors.last {
            throw ClipDropError.downloadFailed(lastErr)
        } else if exitCode == 0 {
            throw ClipDropError.downloadFailed(nothingFound)
        } else {
            throw ClipDropError.downloadFailed("yt-dlp exited with status \(exitCode).")
        }
    }

    private static func readLines(fd: Int32, onLine: (String) -> Void) {
        defer { close(fd) }
        var buffer = Data()
        var droppingOversizedLine = false
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                var slice = chunk[0..<n]
                while !slice.isEmpty {
                    if droppingOversizedLine {
                        if let nlOffset = slice.firstIndex(of: 0x0A) {
                            droppingOversizedLine = false
                            slice = slice[slice.index(after: nlOffset)...]
                        } else {
                            break
                        }
                    } else if let nlOffset = slice.firstIndex(of: 0x0A) {
                        let remaining = maxLineBytes - buffer.count
                        let seg = slice[slice.startIndex..<nlOffset]
                        if seg.count <= remaining {
                            buffer.append(contentsOf: seg)
                            emitLine(buffer, onLine: onLine)
                        }
                        buffer.removeAll(keepingCapacity: true)
                        slice = slice[slice.index(after: nlOffset)...]
                    } else {
                        if buffer.count + slice.count > maxLineBytes {
                            buffer.removeAll(keepingCapacity: true)
                            droppingOversizedLine = true
                        } else {
                            buffer.append(contentsOf: slice)
                        }
                        break
                    }
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        if !droppingOversizedLine && !buffer.isEmpty {
            let line = String(decoding: buffer, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            if !line.isEmpty {
                onLine(line)
            }
        }
    }

    private static func emitLine(_ data: Data, onLine: (String) -> Void) {
        if let str = String(data: data, encoding: .utf8) {
            onLine(str.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
        } else {
            let lossy = String(decoding: data, as: UTF8.self)
            onLine(lossy.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
        }
    }
}
