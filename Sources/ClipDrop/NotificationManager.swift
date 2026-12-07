import AppKit
import ClipDropCore
import UserNotifications

/// Delivers native macOS notifications when downloads finish or fail while the popover is closed.
@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private let isBundled: Bool
    private let downloadDirProvider: @MainActor () -> String

    init(downloadDirProvider: @escaping @MainActor () -> String) {
        // UNUserNotificationCenter crashes if called from an unbundled CLI executable (`swift run`).
        self.isBundled = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        self.downloadDirProvider = downloadDirProvider
        super.init()
        if isBundled {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func notify(job: Job, settings: AppSettings, popoverVisible: Bool) {
        guard isBundled, settings.notify, !popoverVisible else { return }

        let content = UNMutableNotificationContent()
        switch job.status {
        case .done:
            content.title = job.format == .mp3
                ? "\(job.platform.label) MP3 saved"
                : "\(job.platform.label) video saved"
            content.body = job.displayTitle
            content.sound = .default
            if let file = job.file {
                content.userInfo = ["filePath": file]
            }
        case .error:
            content.title = "\(job.platform.label) download failed"
            content.body = job.error ?? "The download could not be completed."
            content.sound = .default
        default:
            return
        }

        let request = UNNotificationRequest(
            identifier: "clipdrop-job-\(job.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let path = response.notification.request.content.userInfo["filePath"] as? String {
            Task { @MainActor in
                let dir = self.downloadDirProvider()
                if let validURL = try? Downloader.validateDownloadedFile(path, downloadDir: dir) {
                    NSWorkspace.shared.activateFileViewerSelecting([validURL])
                }
            }
        }
        completionHandler()
    }
}
