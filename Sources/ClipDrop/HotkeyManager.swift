import AppKit
import Carbon
import ClipDropCore
import SwiftUI

/// Registers a system-wide macOS hotkey using Carbon `RegisterEventHotKey` (requires no Accessibility permission).
@MainActor
public final class HotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    private static let signature: OSType = 0x4344_5250 // 'CDRP'

    public init() {
        installHandler()
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    public func register(_ combo: HotkeyCombo?, onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        unregister()

        guard let combo else { return }
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRef = ref
        } else {
            fputs("[clipdrop] failed to register global hotkey (OSStatus \(status))\n", stderr)
        }
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    /// Explicitly removes the Carbon event handler on the main actor before app shutdown.
    public func teardown() {
        unregister()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        onTrigger = nil
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == HotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &handler
        )
        if status == noErr {
            eventHandlerRef = handler
        }
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= HotkeyCombo.cmdMask }
        if flags.contains(.shift) { mask |= HotkeyCombo.shiftMask }
        if flags.contains(.option) { mask |= HotkeyCombo.optionMask }
        if flags.contains(.control) { mask |= HotkeyCombo.controlMask }
        return mask
    }
}

/// Native macOS shortcut recorder control for Settings.
struct HotkeyRecorderView: View {
    @Binding var combo: HotkeyCombo?
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(buttonLabel)
                    .font(.system(.callout, design: .rounded).weight(.medium))
                    .foregroundStyle(isRecording ? Color.accentColor : (combo == nil ? .secondary : .primary))
                    .frame(minWidth: 112)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isRecording ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            if combo != nil {
                Button {
                    stopRecording()
                    combo = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return "Type shortcut…"
        }
        return combo?.displayString ?? "Record Shortcut"
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording.
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            // Delete / Backspace without modifiers clears shortcut.
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if (event.keyCode == 51 || event.keyCode == 117) && mods.isEmpty {
                combo = nil
                stopRecording()
                return nil
            }
            // Require at least Command, Control, or Option so plain typing isn't hijacked globally.
            guard !mods.intersection([.command, .control, .option]).isEmpty else {
                NSSound.beep()
                return nil
            }
            let carbonMods = HotkeyManager.carbonModifiers(from: mods)
            combo = HotkeyCombo(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
