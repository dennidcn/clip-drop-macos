import AppKit
import ClipDropCore

@main
@MainActor
final class ClipDropAppDelegate: NSObject, NSApplicationDelegate {
    private var manager: DownloadManager!
    private var statusBar: StatusBarController!
    private var settingsWindow: SettingsWindowController!
    private var notifications: NotificationManager!
    private var updater: UpdaterManager!
    private var hotkeyManager: HotkeyManager!
    private var quitPromptOpen = false

    static func main() {
        let app = NSApplication.shared
        let delegate = ClipDropAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        manager = DownloadManager()
        notifications = NotificationManager(downloadDirProvider: { [weak self] in
            self?.manager.settings.downloadDir ?? AppSettings.defaultDownloadDir()
        })
        updater = UpdaterManager()
        hotkeyManager = HotkeyManager()

        settingsWindow = SettingsWindowController(
            manager: manager,
            updater: updater,
            hotkeyManager: hotkeyManager,
            onHotkeyChanged: { [weak self] combo in
                self?.registerGlobalHotkey(combo)
            }
        )

        statusBar = StatusBarController(
            manager: manager,
            updater: updater,
            onOpenSettings: { [weak self] in self?.settingsWindow.show() },
            onRequestQuit: { [weak self] in self?.requestQuit() }
        )

        manager.onJobCompleted = { [weak self] job in
            guard let self else { return }
            self.notifications.notify(
                job: job,
                settings: self.manager.settings,
                popoverVisible: self.statusBar.isPopoverShown
            )
        }

        registerGlobalHotkey(manager.settings.hotkey)
        manager.warmUpEngine()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager?.teardown()
        manager.stopAllForExit()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard manager.hasActiveDownloads else {
            return .terminateNow
        }
        guard !quitPromptOpen else {
            return .terminateCancel
        }
        quitPromptOpen = true
        defer { quitPromptOpen = false }

        let alert = NSAlert()
        alert.messageText = "Quit ClipDrop?"
        alert.informativeText = "Downloads are still running. Quitting will stop them."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep Downloading")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return response == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    private func registerGlobalHotkey(_ combo: HotkeyCombo?) {
        hotkeyManager.register(combo) { [weak self] in
            self?.statusBar.togglePopover()
        }
    }

    private func requestQuit() {
        NSApp.terminate(nil)
    }

    /// Configures a standard Edit + App menu so Cmd+C/V/X/A/Z and Cmd+,/Q work cleanly in LSUIElement windows.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit ClipDrop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettingsFromMenu() {
        settingsWindow.show()
    }
}

/// Safely reveals the configured download folder in Finder without ever launching `.app` bundles or scripts.
enum SafeFolderOpener {
    @MainActor
    static func openDownloadFolder(at path: String) {
        guard AppSettings.isValidDownloadDir(path) else { return }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: path, isDirectory: &isDir) {
            do {
                try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
            } catch {
                return
            }
        }
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir),
              isDir.boolValue,
              !NSWorkspace.shared.isFilePackage(atPath: resolved.path)
        else {
            return
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: resolved.path)
    }
}
