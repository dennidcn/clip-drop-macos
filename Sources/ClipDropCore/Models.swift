import Foundation

public enum Platform: String, Codable, CaseIterable, Sendable, Hashable {
    case twitter
    case instagram
    case tiktok
    case youtube

    public var label: String {
        switch self {
        case .twitter: return "X"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .youtube: return "YouTube"
        }
    }

    public var slug: String {
        switch self {
        case .twitter: return "x"
        case .instagram: return "instagram"
        case .tiktok: return "tiktok"
        case .youtube: return "youtube"
        }
    }

    /// Strict yt-dlp `--use-extractors` regex allowlist so shortlinks cannot pivot to arbitrary sites.
    public var allowedExtractors: String {
        switch self {
        case .twitter: return "twitter"
        case .instagram: return "instagram"
        case .tiktok: return #"tiktok,vm\.tiktok"#
        case .youtube: return "youtube"
        }
    }

    public var needsJSRuntime: Bool {
        self == .youtube
    }
}

public enum DownloadFormat: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case mp4
    case mp3

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .mp4: return "Video (MP4)"
        case .mp3: return "Audio (MP3)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .mp4: return "MP4"
        case .mp3: return "MP3"
        }
    }

    public var symbolName: String {
        switch self {
        case .mp4: return "film"
        case .mp3: return "music.note"
        }
    }

    /// MP3 always requires ffmpeg for transcoding + cover art; YouTube serves best video/audio separately.
    public func needsFFmpeg(for platform: Platform) -> Bool {
        self == .mp3 || platform == .youtube
    }

    public static let allowedMediaExtensions: Set<String> = ["mp4", "webm", "mkv", "mov", "m4a", "mp3"]

    public var finishedExtensions: Set<String> {
        switch self {
        case .mp3: return ["mp3"]
        case .mp4: return Self.allowedMediaExtensions
        }
    }
}

public enum VideoQuality: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case hd1080
    case best4K

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .hd1080: return "1080p (Compatible)"
        case .best4K: return "Best (up to 4K)"
        }
    }

    public var descriptionText: String {
        switch self {
        case .hd1080: return "H.264 MP4 up to 1080p. Plays natively everywhere."
        case .best4K: return "Up to 4K MP4 (may use AV1 or VP9 on YouTube)."
        }
    }

    public var maxFileSize: String {
        switch self {
        case .hd1080: return "2G"
        case .best4K: return "4G"
        }
    }
}

public enum BrowserCookieSource: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case none = ""
    case firefox
    case chrome
    case brave
    case edge
    case safari

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .firefox: return "Firefox"
        case .chrome: return "Chrome"
        case .brave: return "Brave"
        case .edge: return "Edge"
        case .safari: return "Safari"
        }
    }

    public var ytDlpValue: String? {
        self == .none ? nil : rawValue
    }

    public var macOSNote: String {
        switch self {
        case .none:
            return "Leave on None unless a post requires sign-in (such as some Instagram reels)."
        case .firefox:
            return "Recommended: works on macOS with no extra permissions. Cookies are only used if a post requires sign-in."
        case .chrome, .brave, .edge:
            return "macOS will prompt once to allow Keychain access to decrypt cookies (only used if a post requires sign-in)."
        case .safari:
            return "Requires Full Disk Access in System Settings. On ad-hoc signed builds, prefer Firefox instead unless you specifically need Safari."
        }
    }
}

/// Carbon virtual key code + Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey).
public struct HotkeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    // Standard Carbon modifier masks (kept here so ClipDropCore has zero Carbon dependency).
    public static let cmdMask: UInt32 = 256       // cmdKey
    public static let shiftMask: UInt32 = 512     // shiftKey
    public static let optionMask: UInt32 = 2048   // optionKey
    public static let controlMask: UInt32 = 4096  // controlKey

    public var displayString: String {
        var parts = ""
        if modifiers & Self.controlMask != 0 { parts += "⌃" }
        if modifiers & Self.optionMask != 0 { parts += "⌥" }
        if modifiers & Self.shiftMask != 0 { parts += "⇧" }
        if modifiers & Self.cmdMask != 0 { parts += "⌘" }
        parts += Self.keyName(for: keyCode)
        return parts
    }

    public static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 49: "Space", 50: "`",
            36: "↩", 48: "⇥", 51: "⌫", 53: "⎋",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return map[keyCode] ?? "Key\(keyCode)"
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var downloadDir: String
    public var cookiesBrowser: BrowserCookieSource
    public var notify: Bool
    public var preferredFormat: DownloadFormat
    public var videoQuality: VideoQuality
    public var hotkey: HotkeyCombo?

    public init(
        downloadDir: String = AppSettings.defaultDownloadDir(),
        cookiesBrowser: BrowserCookieSource = .none,
        notify: Bool = true,
        preferredFormat: DownloadFormat = .mp4,
        videoQuality: VideoQuality = .hd1080,
        hotkey: HotkeyCombo? = nil
    ) {
        self.downloadDir = downloadDir
        self.cookiesBrowser = cookiesBrowser
        self.notify = notify
        self.preferredFormat = preferredFormat
        self.videoQuality = videoQuality
        self.hotkey = hotkey
    }

    public static func defaultDownloadDir() -> String {
        let fm = FileManager.default
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            return downloads.appendingPathComponent("ClipDrop", isDirectory: true).path
        }
        return fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/ClipDrop", isDirectory: true).path
    }

    public static func isValidDownloadDir(_ dir: String) -> Bool {
        let trimmed = dir.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.contains("\0") || trimmed.contains("\n") || trimmed.contains("\r") {
            return false
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return false
        }
        if trimmed.hasPrefix("\\\\") || trimmed.hasPrefix("//") {
            return false
        }
        return (trimmed as NSString).isAbsolutePath
    }

    public mutating func validate() throws {
        let trimmed = downloadDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidDownloadDir(trimmed) else {
            throw ClipDropError.invalidDownloadDir("Download location must be a valid local absolute path.")
        }
        downloadDir = trimmed
    }
}

public enum JobStatus: String, Codable, Sendable, Hashable {
    case downloading
    case paused
    case stopped
    case done
    case error

    public var isInProgress: Bool {
        self == .downloading || self == .paused
    }
}

public struct Job: Codable, Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let url: String
    public let platform: Platform
    public let format: DownloadFormat
    public var status: JobStatus
    public var title: String?
    public var progress: Double
    public var speed: Double?
    public var converting: Bool
    public var file: String?
    public var error: String?
    public var destinations: [String]
    public var createdAt: Date

    public init(
        id: UInt64,
        url: String,
        platform: Platform,
        format: DownloadFormat,
        status: JobStatus = .downloading,
        title: String? = nil,
        progress: Double = 0.0,
        speed: Double? = nil,
        converting: Bool = false,
        file: String? = nil,
        error: String? = nil,
        destinations: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.url = url
        self.platform = platform
        self.format = format
        self.status = status
        self.title = title
        self.progress = progress
        self.speed = speed
        self.converting = converting
        self.file = file
        self.error = error
        self.destinations = destinations
        self.createdAt = createdAt
    }

    public var displayTitle: String {
        if let title, !title.isEmpty {
            return title
        }
        return url
            .replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
    }

    public var fileURL: URL? {
        guard let file, !file.isEmpty else { return nil }
        return URL(fileURLWithPath: file)
    }

    public var fileExistsOnDisk: Bool {
        guard let file else { return false }
        return FileManager.default.fileExists(atPath: file)
    }
}

public struct ExtractedLink: Equatable, Hashable, Sendable {
    public let platform: Platform
    public let url: String

    public init(platform: Platform, url: String) {
        self.platform = platform
        self.url = url
    }
}

public enum ToolStatus: Equatable, Sendable {
    case unknown
    case installingEngine
    case installingTools
    case ready
    case error(String)
}

public enum ClipDropError: LocalizedError, Equatable, Sendable {
    case noSupportedLink
    case invalidDownloadDir(String)
    case toolInstallFailed(String)
    case downloadFailed(String)
    case fileValidationFailed(String)
    case stopped

    public var errorDescription: String? {
        switch self {
        case .noSupportedLink:
            return "No X, Instagram, TikTok, or YouTube link found."
        case .invalidDownloadDir(let msg):
            return msg
        case .toolInstallFailed(let msg):
            return msg
        case .downloadFailed(let msg):
            return msg
        case .fileValidationFailed(let msg):
            return msg
        case .stopped:
            return "The download was stopped."
        }
    }
}

public enum AppPaths {
    public static func appSupportDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("ClipDrop", isDirectory: true)
    }

    public static func binDirectory() -> URL {
        appSupportDirectory().appendingPathComponent("bin", isDirectory: true)
    }

    public static func settingsFile() -> URL {
        appSupportDirectory().appendingPathComponent("settings.json")
    }

    public static func historyFile() -> URL {
        appSupportDirectory().appendingPathComponent("history.json")
    }

    /// Creates `dir` (if missing) and restricts its permissions to `0700` (owner-only).
    public static func ensurePrivateDirectory(_ dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    /// Atomically writes `data` to `url` inside a `0700` parent directory and sets file mode to `0600`.
    public static func writePrivateFile(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try ensurePrivateDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
