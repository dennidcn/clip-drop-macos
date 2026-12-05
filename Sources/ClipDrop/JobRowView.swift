import AppKit
import ClipDropCore
import SwiftUI

struct JobRowView: View {
    let job: Job
    let isSelected: Bool
    let onSelect: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onStop: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onQuickLook: () -> Void
    let validatedURLProvider: () -> URL?

    @State private var isHovered = false

    private var fileAvailable: Bool {
        job.status == .done && validatedURLProvider() != nil
    }

    var body: some View {
        let row = HStack(spacing: 10) {
            statusTile

            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayTitle)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                metaLine

                if job.status.isInProgress {
                    progressBar
                        .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actionButtons
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(backgroundColor)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(count: 2) {
            if fileAvailable { onOpen() }
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .contextMenu {
            contextMenuItems
        }

        if fileAvailable {
            row.onDrag {
                if let url = validatedURLProvider() {
                    let provider = NSItemProvider(object: url as NSURL)
                    provider.suggestedName = url.lastPathComponent
                    return provider
                }
                return NSItemProvider()
            } preview: {
                dragPreview
            }
        } else {
            row
        }
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.06)
        }
        return Color.clear
    }

    private var statusTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tileColor.opacity(0.14))
            Image(systemName: tileSymbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tileColor)
        }
        .frame(width: 30, height: 30)
    }

    private var tileSymbol: String {
        switch job.status {
        case .downloading: return job.converting ? "waveform" : "arrow.down"
        case .paused: return "pause.fill"
        case .stopped: return "stop.fill"
        case .done: return job.format.symbolName
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var tileColor: Color {
        switch job.status {
        case .downloading: return .accentColor
        case .paused: return .orange
        case .stopped: return .secondary
        case .done: return fileAvailable ? .green : .secondary
        case .error: return .red
        }
    }

    @ViewBuilder
    private var metaLine: some View {
        switch job.status {
        case .error:
            Text(job.error ?? "Download failed.")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(3)
                .textSelection(.enabled)
        case .done where !fileAvailable:
            Text("\(job.platform.label) · \(job.format.shortLabel) · File moved or deleted")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
        default:
            Text(metaText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var metaText: String {
        let base = "\(job.platform.label) · \(job.format.shortLabel)"
        switch job.status {
        case .downloading:
            if job.converting {
                return "\(base) · Converting to MP3…"
            }
            let pct = job.progress > 0 ? "\(Int((job.progress * 100).rounded()))%" : "Starting…"
            if let speed = job.speed, speed > 0 {
                return "\(base) · \(pct) · \(Self.formatSpeed(speed))"
            }
            return "\(base) · \(pct)"
        case .paused:
            if job.progress > 0 {
                return "\(base) · Paused · \(Int((job.progress * 100).rounded()))%"
            }
            return "\(base) · Paused"
        case .stopped:
            return "\(base) · Stopped"
        case .done:
            let name = job.fileURL?.lastPathComponent ?? "Saved"
            return "\(base) · \(name)"
        case .error:
            return job.error ?? "Download failed."
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        if job.status == .downloading && (job.progress <= 0 || job.converting) {
            ProgressView()
                .progressViewStyle(.linear)
                .controlSize(.small)
        } else {
            ProgressView(value: job.progress, total: 1.0)
                .progressViewStyle(.linear)
                .controlSize(.small)
                .tint(job.status == .paused ? .orange : .accentColor)
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 2) {
            switch job.status {
            case .downloading:
                if !job.converting {
                    rowIconButton("pause.fill", help: "Pause", action: onPause)
                }
                rowIconButton("stop.fill", help: "Stop & delete partial files", action: onStop)

            case .paused:
                rowIconButton("play.fill", help: "Resume", action: onResume)
                rowIconButton("stop.fill", help: "Stop & delete partial files", action: onStop)

            case .done:
                if fileAvailable {
                    rowIconButton("eye", help: "Quick Look (Space)", action: onQuickLook)
                    rowIconButton("folder", help: "Show in Finder", action: onReveal)
                    if isHovered {
                        rowIconButton("xmark", help: "Remove from list", action: onRemove)
                    }
                } else {
                    rowIconButton("arrow.clockwise", help: "Download again", action: onRetry)
                    rowIconButton("xmark", help: "Remove from list", action: onRemove)
                }

            case .error, .stopped:
                rowIconButton("arrow.clockwise", help: job.status == .stopped ? "Download again" : "Try again", action: onRetry)
                rowIconButton("xmark", help: "Remove from list", action: onRemove)
            }
        }
    }

    private func rowIconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private var dragPreview: some View {
        HStack(spacing: 6) {
            Image(systemName: job.format.symbolName)
                .foregroundStyle(Color.accentColor)
            Text(job.fileURL?.lastPathComponent ?? job.displayTitle)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if fileAvailable {
            Button("Quick Look") { onQuickLook() }
            Button(job.format == .mp3 ? "Play MP3" : "Open Video") { onOpen() }
            Button("Show in Finder") { onReveal() }
            Divider()
        }
        if job.status == .downloading && !job.converting {
            Button("Pause") { onPause() }
        }
        if job.status == .paused {
            Button("Resume") { onResume() }
        }
        if job.status.isInProgress {
            Button("Stop") { onStop() }
        }
        if job.status == .error || job.status == .stopped || (job.status == .done && !fileAvailable) {
            Button("Download Again") { onRetry() }
        }
        Button("Copy Source Link") {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(job.url, forType: .string)
        }
        if !job.status.isInProgress {
            Divider()
            Button("Remove from History", role: .destructive) { onRemove() }
        }
    }

    private static func formatSpeed(_ bps: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var val = bps
        var idx = 0
        while val >= 1024 && idx < units.count - 1 {
            val /= 1024
            idx += 1
        }
        if val < 10 && idx > 0 {
            return String(format: "%.1f %@", val, units[idx])
        }
        return String(format: "%.0f %@", val, units[idx])
    }
}
