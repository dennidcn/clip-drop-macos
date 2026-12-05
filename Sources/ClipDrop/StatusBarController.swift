import AppKit
import ClipDropCore
import SwiftUI

/// Transparent overlay on `NSStatusBarButton` that handles drag-and-drop onto the menu bar icon
/// as well as left-click (popover toggle) and right-click (context menu).
private final class StatusBarInteractionView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onDropStrings: (([String]) -> Bool)?

    private var isDragHighlighted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.URL, .string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        if isDragHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
            pill.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onRightClick?()
        } else {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let strings = extractStrings(from: sender.draggingPasteboard)
        let hasLink = strings.contains { !LinkParser.extract(from: $0).isEmpty }
        isDragHighlighted = hasLink || !strings.isEmpty
        return isDragHighlighted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        let strings = extractStrings(from: sender.draggingPasteboard)
        guard !strings.isEmpty else { return false }
        return onDropStrings?(strings) ?? false
    }

    private func extractStrings(from pb: NSPasteboard) -> [String] {
        var results: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in urls where !url.isFileURL {
                results.append(url.absoluteString)
            }
        }
        if let str = pb.string(forType: .string), !str.isEmpty {
            results.append(str)
        }
        return results
    }
}

/// Manages the macOS menu bar `NSStatusItem`, dynamic progress icon, drag-onto-icon, and `NSPopover`.
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let manager: DownloadManager
    private let updater: UpdaterManager
    private let onOpenSettings: () -> Void
    private let onRequestQuit: () -> Void

    private var eventMonitor: Any?
    private var localKeyMonitor: Any?
    private var isPinned = false {
        didSet { updatePopoverBehavior() }
    }
    private var quickLookOpen = false {
        didSet { updatePopoverBehavior() }
    }

    /// Closure injected by PopoverView to surface instant-paste errors cleanly.
    var onQuickPasteError: ((String) -> Void)?

    var isPopoverShown: Bool {
        popover.isShown
    }

    init(
        manager: DownloadManager,
        updater: UpdaterManager,
        onOpenSettings: @escaping () -> Void,
        onRequestQuit: @escaping () -> Void
    ) {
        self.manager = manager
        self.updater = updater
        self.onOpenSettings = onOpenSettings
        self.onRequestQuit = onRequestQuit

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.popover = NSPopover()
        super.init()

        setupPopover()
        setupStatusItem()
        updateIcon()

        manager.onMenuBarStateChanged = { [weak self] in
            self?.updateIcon()
        }

        QuickLookCoordinator.shared.onVisibilityChanged = { [weak self] visible in
            self?.quickLookOpen = visible
        }
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 368, height: 472)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let contentView = PopoverView(
            manager: manager,
            isPinned: Binding(
                get: { [weak self] in self?.isPinned ?? false },
                set: { [weak self] in self?.isPinned = $0 }
            ),
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings()
            },
            onCheckUpdates: { [weak self] in
                self?.closePopover()
                self?.updater.checkForUpdates()
            },
            onRequestQuit: { [weak self] in
                self?.onRequestQuit()
            },
            registerQuickPasteErrorHandler: { [weak self] handler in
                self?.onQuickPasteError = handler
            }
        )
        popover.contentViewController = NSHostingController(rootView: contentView)
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.toolTip = "ClipDrop — Click to open or drop a link here"

        let interaction = StatusBarInteractionView(frame: button.bounds)
        interaction.autoresizingMask = [.width, .height]
        interaction.onLeftClick = { [weak self] in self?.togglePopover() }
        interaction.onRightClick = { [weak self] in self?.showContextMenu() }
        interaction.onDropStrings = { [weak self] strings in
            guard let self else { return false }
            let joined = strings.joined(separator: "\n")
            do {
                _ = try self.manager.addText(joined)
                return true
            } catch {
                self.openPopover()
                self.onQuickPasteError?(error.localizedDescription)
                return false
            }
        }
        button.addSubview(interaction)
    }

    private func updatePopoverBehavior() {
        popover.behavior = (isPinned || quickLookOpen) ? .applicationDefined : .transient
    }

    // MARK: - Popover Controls

    func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    func openPopover() {
        guard let button = statusItem.button else { return }
        if !popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            installPopoverMonitors()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
        removePopoverMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        removePopoverMonitors()
    }

    private func installPopoverMonitors() {
        removePopoverMonitors()

        // Local Cmd+V anywhere inside the popover (when not actively typing in a text field) triggers instant download.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
                if chars == "v" {
                    let isEditingText = (NSApp.keyWindow?.firstResponder as? NSTextView) != nil
                    if !isEditingText {
                        if let text = NSPasteboard.general.string(forType: .string) {
                            do {
                                _ = try self.manager.addText(text)
                                self.onQuickPasteError?("")
                            } catch {
                                self.onQuickPasteError?(error.localizedDescription)
                            }
                            return nil
                        }
                    }
                } else if chars == "," {
                    self.closePopover()
                    self.onOpenSettings()
                    return nil
                } else if chars == "q" {
                    self.onRequestQuit()
                    return nil
                }
            }
            return event
        }
    }

    private func removePopoverMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    // MARK: - Context Menu (Right-click on Menu Bar Icon)

    private func showContextMenu() {
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open ClipDrop", action: #selector(menuOpenPopover), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let formatHeader = NSMenuItem(title: "Download Format", action: nil, keyEquivalent: "")
        formatHeader.isEnabled = false
        menu.addItem(formatHeader)

        for fmt in DownloadFormat.allCases {
            let item = NSMenuItem(title: fmt.label, action: #selector(menuSelectFormat(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = fmt.rawValue
            item.state = manager.settings.preferredFormat == fmt ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let folderItem = NSMenuItem(title: "Open Downloads Folder", action: #selector(menuOpenFolder), keyEquivalent: "")
        folderItem.target = self
        menu.addItem(folderItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(menuCheckUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ClipDrop", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuOpenPopover() { openPopover() }

    @objc private func menuSelectFormat(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let fmt = DownloadFormat(rawValue: raw) {
            manager.setPreferredFormat(fmt)
        }
    }

    @objc private func menuOpenFolder() {
        let path = manager.settings.downloadDir
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func menuOpenSettings() {
        closePopover()
        onOpenSettings()
    }

    @objc private func menuCheckUpdates() {
        closePopover()
        updater.checkForUpdates()
    }

    @objc private func menuQuit() {
        onRequestQuit()
    }

    // MARK: - Dynamic Menu Bar Icon Drawing

    func updateIcon() {
        guard let button = statusItem.button else { return }

        if let progress = manager.aggregateProgress {
            button.image = Self.makeProgressIcon(progress: progress)
            let count = manager.activeDownloadCount
            let pct = Int((progress * 100).rounded())
            button.toolTip = "ClipDrop — Downloading \(count) (\(pct)%)"
        } else if manager.recentlyCompleted {
            let img = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Download Complete")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "ClipDrop — Download saved"
        } else {
            let img = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "ClipDrop")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "ClipDrop — Click to open or drop a link here"
        }
    }

    /// Renders a crisp 18×18 monochrome template icon with a circular progress ring and centered download arrow.
    private static func makeProgressIcon(progress: Double) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = 7.2
            let lineWidth: CGFloat = 1.6

            // Subtle track ring
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = lineWidth
            NSColor.black.withAlphaComponent(0.28).setStroke()
            track.stroke()

            // Active progress arc starting from 12 o'clock clockwise (minimum visible 15% when starting)
            let clamped = max(0.15, min(1.0, progress))
            let startAngle: CGFloat = 90
            let endAngle: CGFloat = 90 - CGFloat(clamped) * 360
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            arc.lineWidth = lineWidth
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()

            // Tiny centered downward arrow
            let arrow = NSBezierPath()
            arrow.lineWidth = 1.45
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.move(to: NSPoint(x: center.x, y: center.y + 3.2))
            arrow.line(to: NSPoint(x: center.x, y: center.y - 2.8))
            arrow.move(to: NSPoint(x: center.x - 2.6, y: center.y - 0.4))
            arrow.line(to: NSPoint(x: center.x, y: center.y - 3.0))
            arrow.line(to: NSPoint(x: center.x + 2.6, y: center.y - 0.4))
            NSColor.black.setStroke()
            arrow.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }
}
