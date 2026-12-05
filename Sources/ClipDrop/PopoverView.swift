import AppKit
import ClipDropCore
import SwiftUI
import UniformTypeIdentifiers

struct PopoverView: View {
    @Bindable var manager: DownloadManager
    @Binding var isPinned: Bool
    let onOpenSettings: () -> Void
    let onCheckUpdates: () -> Void
    let onRequestQuit: () -> Void
    let registerQuickPasteErrorHandler: (@escaping (String) -> Void) -> Void

    @State private var inputText = ""
    @State private var errorMessage: String?
    @State private var isDropTargeted = false
    @State private var selectedJobID: UInt64?
    @State private var retryingEngine = false

    private var formatBinding: Binding<DownloadFormat> {
        Binding(
            get: { manager.settings.preferredFormat },
            set: { manager.setPreferredFormat($0) }
        )
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                headerBar
                Divider()

                VStack(spacing: 10) {
                    toolStatusBanner
                    composerSection
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

                Divider()

                if manager.jobs.isEmpty {
                    emptyState
                } else {
                    jobsSection
                }
            }

            if isDropTargeted {
                dropOverlay
            }
        }
        .frame(width: 368, height: 472)
        .onDrop(of: [.url, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .onAppear {
            registerQuickPasteErrorHandler { msg in
                errorMessage = msg.isEmpty ? nil : msg
            }
        }
        .onKeyPress(.space) {
            guard let id = selectedJobID,
                  let url = try? manager.validatedFileURL(for: id) else {
                return .ignored
            }
            QuickLookCoordinator.shared.togglePreview(for: url)
            return .handled
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("ClipDrop")
                    .font(.headline)
                if manager.activeDownloadCount > 0 {
                    Text("\(manager.activeDownloadCount)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                }
            }

            Spacer()

            Button {
                isPinned.toggle()
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .foregroundStyle(isPinned ? Color.accentColor : .secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help(isPinned ? "Unpin popover" : "Keep popover open while dragging files")

            Button {
                openDownloadFolder()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 13))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Open Downloads Folder")

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")

            Menu {
                Button("Open Downloads Folder") { openDownloadFolder() }
                Button("Settings…") { onOpenSettings() }
                Button("Check for Updates…") { onCheckUpdates() }
                Divider()
                Button("Quit ClipDrop") { onRequestQuit() }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13))
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More Options")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Tool Status Banner

    @ViewBuilder
    private var toolStatusBanner: some View {
        switch manager.toolStatus {
        case .installingEngine:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Setting up video engine… this only happens once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary))

        case .installingTools:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading tools for YouTube & MP3s… one-time setup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary))

        case .error(let msg):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer()
                Button(retryingEngine ? "Retrying…" : "Retry") {
                    retryEngineInstall()
                }
                .controlSize(.small)
                .disabled(retryingEngine)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.red.opacity(0.12))
            )

        case .unknown, .ready:
            EmptyView()
        }
    }

    // MARK: - Single Paste / Drop Composer

    private var composerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Format", selection: formatBinding) {
                ForEach(DownloadFormat.allCases) { format in
                    Label(format.label, systemImage: format.symbolName)
                        .tag(format)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    TextField("Paste or drop a link…", text: $inputText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .onSubmit {
                            submitInput()
                        }
                        .onChange(of: inputText) { _, _ in
                            if errorMessage != nil { errorMessage = nil }
                        }
                    if !inputText.isEmpty {
                        Button {
                            inputText = ""
                            errorMessage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                )

                if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .labelStyle(.titleAndIcon)
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .help("Paste link from clipboard and download immediately (⌘V)")
                } else {
                    Button {
                        submitInput()
                    } label: {
                        Text("Download")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Jobs List

    private var jobsSection: some View {
        VStack(spacing: 0) {
            HStack {
                Text(manager.activeDownloadCount > 0 ? "Downloading \(manager.activeDownloadCount)" : "Recent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if manager.finishedCount > 0 {
                    Button("Clear Finished") {
                        manager.clearFinished()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(manager.jobs) { job in
                        JobRowView(
                            job: job,
                            isSelected: selectedJobID == job.id,
                            onSelect: { selectedJobID = job.id },
                            onPause: { manager.pauseJob(id: job.id) },
                            onResume: { _ = manager.startJob(id: job.id) },
                            onStop: { manager.stopJob(id: job.id) },
                            onRetry: { _ = manager.startJob(id: job.id) },
                            onRemove: { manager.removeJob(id: job.id) },
                            onOpen: { openJobFile(job.id) },
                            onReveal: { revealJobFile(job.id) },
                            onQuickLook: { quickLookJobFile(job.id) },
                            validatedURLProvider: { try? manager.validatedFileURL(for: job.id) }
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Paste or drop a link")
                .font(.headline)
            Text("Works with X, Instagram, TikTok, and YouTube.\nPress ⌘V anywhere or drop links onto the menu bar icon.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 270)
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    private var dropOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .padding(6)
            VStack(spacing: 8) {
                Image(systemName: manager.settings.preferredFormat.symbolName)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text("Drop to save as \(manager.settings.preferredFormat.label)")
                    .font(.headline)
            }
        }
        .transition(.opacity)
    }

    // MARK: - Actions

    private func submitInput() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try manager.addText(trimmed)
            inputText = ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            errorMessage = "Clipboard is empty."
            return
        }
        do {
            _ = try manager.addText(text)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, !url.isFileURL else { return }
                    Task { @MainActor in
                        do {
                            _ = try manager.addText(url.absoluteString)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                handled = true
                _ = provider.loadObject(ofClass: NSString.self) { item, _ in
                    guard let str = item as? String else { return }
                    Task { @MainActor in
                        do {
                            _ = try manager.addText(str)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
        return handled
    }

    private func openDownloadFolder() {
        let path = manager.settings.downloadDir
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    private func openJobFile(_ id: UInt64) {
        guard let url = try? manager.validatedFileURL(for: id) else { return }
        NSWorkspace.shared.open(url)
    }

    private func revealJobFile(_ id: UInt64) {
        guard let url = try? manager.validatedFileURL(for: id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func quickLookJobFile(_ id: UInt64) {
        guard let url = try? manager.validatedFileURL(for: id) else { return }
        QuickLookCoordinator.shared.togglePreview(for: url)
    }

    private func retryEngineInstall() {
        retryingEngine = true
        Task {
            _ = try? await manager.updateEngine()
            retryingEngine = false
        }
    }
}
