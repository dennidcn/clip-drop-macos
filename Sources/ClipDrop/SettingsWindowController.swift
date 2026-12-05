import AppKit
import ClipDropCore
import SwiftUI

/// Manages the single native macOS Settings (`Cmd+,`) window.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let manager: DownloadManager
    private let updater: UpdaterManager
    private let hotkeyManager: HotkeyManager
    private let onHotkeyChanged: (HotkeyCombo?) -> Void

    init(
        manager: DownloadManager,
        updater: UpdaterManager,
        hotkeyManager: HotkeyManager,
        onHotkeyChanged: @escaping (HotkeyCombo?) -> Void
    ) {
        self.manager = manager
        self.updater = updater
        self.hotkeyManager = hotkeyManager
        self.onHotkeyChanged = onHotkeyChanged
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(
            manager: manager,
            updater: updater,
            onHotkeyChanged: onHotkeyChanged
        )
        let hosting = NSHostingController(rootView: rootView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 540),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "ClipDrop Settings"
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.center()
        win.delegate = self
        win.tabbingMode = .disallowed
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}
