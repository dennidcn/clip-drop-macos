import AppKit
import Sparkle

/// Wraps Sparkle 2's `SPUStandardUpdaterController` for EdDSA-signed GitHub Releases updates.
@MainActor
final class UpdaterManager: NSObject, ObservableObject {
    private var updaterController: SPUStandardUpdaterController?
    @Published var canCheckForUpdates = false

    var isAvailable: Bool { updaterController != nil }

    override init() {
        super.init()
        // Sparkle requires running from a properly configured .app bundle with SUFeedURL and SUPublicEDKey.
        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        let feedURL = (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String) ?? ""
        let pubKey = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
        let hasValidFeed = !feedURL.isEmpty && !pubKey.isEmpty && !pubKey.hasPrefix("__")
        if isAppBundle && hasValidFeed {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.updaterController = controller
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
        }
    }

    func checkForUpdates() {
        if let updaterController {
            NSApp.activate(ignoringOtherApps: true)
            updaterController.checkForUpdates(nil)
        } else {
            let alert = NSAlert()
            alert.messageText = "Updates Not Available in Dev Build"
            alert.informativeText = "Automatic updates work in packaged ClipDrop.app releases from GitHub."
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { updaterController?.updater.automaticallyChecksForUpdates ?? true }
        set { updaterController?.updater.automaticallyChecksForUpdates = newValue }
    }
}
