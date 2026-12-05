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
