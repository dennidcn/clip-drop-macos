import ClipDropCore
import Foundation
import Testing

@Suite("SettingsAndHistory")
struct SettingsAndHistoryTests {
    @Test func downloadDirValidationRejectsUnsafePaths() {
        #expect(!AppSettings.isValidDownloadDir("\\\\attacker.example\\share"))
        #expect(!AppSettings.isValidDownloadDir("//attacker.example/share"))
        #expect(!AppSettings.isValidDownloadDir("relative/path"))
        #expect(!AppSettings.isValidDownloadDir(""))
        #expect(!AppSettings.isValidDownloadDir("/tmp/bad\0path"))
        #expect(!AppSettings.isValidDownloadDir("/tmp/bad\npath"))
        #expect(!AppSettings.isValidDownloadDir("/tmp/bad\rpath"))
        #expect(AppSettings.isValidDownloadDir("/tmp/ClipDrop"))
    }

    @Test func settingsStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipdrop_settings_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.json"))
        let input = AppSettings(
            downloadDir: "/tmp/MyClips",
            cookiesBrowser: .safari,
            notify: false,
            preferredFormat: .mp3,
            videoQuality: .best4K,
            hotkey: HotkeyCombo(keyCode: 2, modifiers: HotkeyCombo.cmdMask | HotkeyCombo.shiftMask)
        )
        _ = try store.save(input)
        let loaded = store.load()
        #expect(loaded == input)
        #expect(loaded.hotkey?.displayString == "⇧⌘D")

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        let fileMode = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(fileMode & 0o777 == 0o600)
    }

    @Test func historyStoreRejectsTamperedURLsAndOutsideDestinations() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("clipdrop_tamper_\(UUID().uuidString)")
        let dlDir = base.appendingPathComponent("downloads", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: dlDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let store = HistoryStore(fileURL: base.appendingPathComponent("history.json"))
        let goodJob = Job(
            id: 1,
            url: "https://x.com/i/status/123",
            platform: .twitter,
            format: .mp4,
            status: .paused,
            destinations: [
                dlDir.appendingPathComponent("inside.mp4").path,
                outside.appendingPathComponent("escape.mp4").path,
            ]
        )
        let tamperedJob = Job(
            id: 2,
            url: "https://evil.example/steal",
            platform: .twitter,
            format: .mp4,
            status: .stopped
        )
        let mismatchJob = Job(
            id: 3,
            url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            platform: .twitter,
            format: .mp4,
            status: .stopped
        )
        store.save([goodJob, tamperedJob, mismatchJob])

        let loaded = store.load(downloadDir: dlDir.path)
        #expect(loaded.count == 1)
        #expect(loaded[0].id == 1)
        #expect(loaded[0].destinations.count == 1)
        #expect(loaded[0].destinations[0].hasSuffix("inside.mp4"))

        let histAttrs = try fm.attributesOfItem(atPath: store.fileURL.path)
        let histMode = (histAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(histMode & 0o777 == 0o600)
    }

    @Test func historyStoreReconcilesInterruptedDownloadsOnLaunch() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("clipdrop_hist_\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let dest1 = dir.appendingPathComponent("clip1.mp4")
        try Data("partial".utf8).write(to: dir.appendingPathComponent("clip1.mp4.part"))

        let store = HistoryStore(fileURL: dir.appendingPathComponent("history.json"))
        let job1 = Job(
            id: 1,
            url: "https://x.com/i/status/1",
            platform: .twitter,
            format: .mp4,
            status: .downloading,
            progress: 0.4,
            destinations: [dest1.path]
        )
        let job2 = Job(
            id: 2,
            url: "https://x.com/i/status/2",
            platform: .twitter,
            format: .mp3,
            status: .downloading,
            progress: 0.2
        )
        store.save([job1, job2])

        let loaded = store.load()
        #expect(loaded.count == 2)
        #expect(loaded[0].status == .paused)
        #expect(loaded[1].status == .stopped)
        #expect(loaded[1].progress == 0.0)
    }
}
