import AppKit
import Quartz

/// Bridges macOS native Quick Look (`QLPreviewPanel`) for previewing finished videos and MP3s.
@MainActor
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    private var previewURL: URL?
    var onVisibilityChanged: ((Bool) -> Void)?

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func togglePreview(for url: URL) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible && previewURL == url {
            panel.orderOut(nil)
            onVisibilityChanged?(false)
            return
        }
        previewURL = url
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        onVisibilityChanged?(true)
    }

    func close() {
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared().orderOut(nil)
        }
        onVisibilityChanged?(false)
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURL == nil ? 0 : 1
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            previewURL as NSURL?
        }
    }

    // MARK: - QLPreviewPanelDelegate

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown && (event.keyCode == 49 || event.keyCode == 53) {
            Task { @MainActor in
                self.close()
            }
            return true
        }
        return false
    }
}
