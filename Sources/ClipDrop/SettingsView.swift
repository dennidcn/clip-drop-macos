import AppKit
import ClipDropCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var manager: DownloadManager
    @ObservedObject var updater: UpdaterManager
    let onHotkeyChanged: (HotkeyCombo?) -> Void

    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var launchAtLoginError: String?
    @State private var updatingEngine = false
    @State private var engineStatusMessage: String?

    private var notifyBinding: Binding<Bool> {
        Binding(
            get: { manager.settings.notify },
            set: { val in _ = try? manager.updateSettings { $0.notify = val } }
        )
    }

    private var formatBinding: Binding<DownloadFormat> {
        Binding(
            get: { manager.settings.preferredFormat },
            set: { val in _ = try? manager.updateSettings { $0.preferredFormat = val } }
        )
    }

    private var qualityBinding: Binding<VideoQuality> {
        Binding(
            get: { manager.settings.videoQuality },
            set: { val in _ = try? manager.updateSettings { $0.videoQuality = val } }
        )
    }

    private var cookiesBinding: Binding<BrowserCookieSource> {
        Binding(
            get: { manager.settings.cookiesBrowser },
            set: { val in _ = try? manager.updateSettings { $0.cookiesBrowser = val } }
        )
    }

    private var hotkeyBinding: Binding<HotkeyCombo?> {
        Binding(
            get: { manager.settings.hotkey },
            set: { combo in
                _ = try? manager.updateSettings { $0.hotkey = combo }
                onHotkeyChanged(combo)
            }
        )
    }

    private var autoCheckUpdatesBinding: Binding<Bool> {
        Binding(
            get: { updater.automaticallyChecksForUpdates },
            set: { updater.automaticallyChecksForUpdates = $0 }
        )
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch ClipDrop at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        updateLaunchAtLogin(enabled)
                    }
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                LabeledContent("Open ClipDrop Shortcut") {
                    HotkeyRecorderView(combo: hotkeyBinding)
                }

                Toggle("Show notifications when finished", isOn: notifyBinding)
            }

            Section("Downloads") {
                LabeledContent("Save Location") {
                    HStack(spacing: 6) {
                        Text(abbreviatedPath(manager.settings.downloadDir))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(manager.settings.downloadDir)
                        Button("Open") {
                            let path = manager.settings.downloadDir
                            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(URL(fileURLWithPath: path))
                        }
                        .controlSize(.small)
                        Button("Choose…") {
                            pickFolder()
                        }
                        .controlSize(.small)
                    }
                }

                Picker("Default Format", selection: formatBinding) {
                    ForEach(DownloadFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Picker("Video Quality", selection: qualityBinding) {
                        ForEach(VideoQuality.allCases) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    Text(manager.settings.videoQuality.descriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Browser Sign-in") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Use cookies from", selection: cookiesBinding) {
                        ForEach(BrowserCookieSource.allCases) { browser in
                            Text(browser.displayName).tag(browser)
                        }
                    }
                    Text(manager.settings.cookiesBrowser.macOSNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if manager.settings.cookiesBrowser == .safari {
                        Button("Open Full Disk Access Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Engine & Updates") {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Downloader Engine (yt-dlp)") {
                        Button(updatingEngine ? "Checking…" : "Update Engine") {
                            runEngineUpdate()
                        }
                        .controlSize(.small)
                        .disabled(updatingEngine)
                    }
                    Text(engineStatusMessage ?? "Managed automatically by ClipDrop. Update if a site stops working.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if updater.isAvailable {
                    Toggle("Automatically check for ClipDrop updates", isOn: autoCheckUpdatesBinding)
                }

                LabeledContent("ClipDrop \(appVersion)") {
                    Button("Check for Updates…") {
                        updater.checkForUpdates()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 540)
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: manager.settings.downloadDir)

        if panel.runModal() == .OK, let url = panel.url {
            _ = try? manager.updateSettings { $0.downloadDir = url.path }
        }
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = "Launch at Login requires ClipDrop to be installed in Applications."
        }
    }

    private func runEngineUpdate() {
        updatingEngine = true
        Task {
            do {
                let msg = try await manager.updateEngine()
                let lastLine = msg.split(whereSeparator: \.isNewline).last.map(String.init)
                engineStatusMessage = lastLine ?? "yt-dlp is up to date."
            } catch {
                engineStatusMessage = error.localizedDescription
            }
            updatingEngine = false
        }
    }
}
