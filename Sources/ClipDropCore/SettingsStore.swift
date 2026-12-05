import Foundation

public struct SettingsStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = AppPaths.settingsFile()) {
        self.fileURL = fileURL
    }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: fileURL),
              var decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }
        if !AppSettings.isValidDownloadDir(decoded.downloadDir) {
            decoded.downloadDir = AppSettings.defaultDownloadDir()
        } else {
            decoded.downloadDir = decoded.downloadDir.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return decoded
    }

    public func save(_ settings: AppSettings) throws -> AppSettings {
        var validated = settings
        try validated.validate()
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(validated)
        try data.write(to: fileURL, options: .atomic)
        return validated
    }
}
