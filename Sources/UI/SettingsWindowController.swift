import AppKit
import SwiftUI

public enum HotkeyField: String, CaseIterable, Identifiable {
    case trigger
    case reveal
    case again
    case good
    case undo

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .trigger: return "Trigger Review Popup"
        case .reveal: return "Reveal Answer"
        case .again: return "Mark Again (✕)"
        case .good: return "Mark Good (✓)"
        case .undo: return "Undo Review (↺)"
        }
    }

    public var subtitle: String {
        switch self {
        case .trigger: return "Global shortcut from any app"
        case .reveal: return "Active while popup shows front"
        case .again: return "Active while popup is revealed"
        case .good: return "Active while popup is revealed"
        case .undo: return "Active during post-review feedback"
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var settings: AppSettings
    @Published var recordingField: HotkeyField?
    @Published var statusNote: String?

    private let onSave: (AppSettings) -> Void
    private let onRecordingChanged: (Bool) -> Void
    private var keyMonitor: Any?

    init(
        initial: AppSettings,
        onSave: @escaping (AppSettings) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void
    ) {
        self.settings = initial.normalized()
        self.onSave = onSave
        self.onRecordingChanged = onRecordingChanged
    }

    func sync(with external: AppSettings) {
        self.settings = external.normalized()
    }

    func updateReminderInterval(_ minutes: Int) {
        settings.reminderIntervalMinutes = max(0, min(120, minutes))
        persist()
    }

    func updateCardsPerSession(_ count: Int) {
        settings.cardsPerSession = max(1, min(10, count))
        persist()
    }

    func binding(for field: HotkeyField) -> HotkeyBinding? {
        switch field {
        case .trigger: return settings.triggerHotkey
        case .reveal: return settings.revealHotkey
        case .again: return settings.againHotkey
        case .good: return settings.goodHotkey
        case .undo: return settings.undoHotkey
        }
    }

    func setBinding(_ binding: HotkeyBinding?, for field: HotkeyField) {
        switch field {
        case .trigger: settings.triggerHotkey = binding
        case .reveal: settings.revealHotkey = binding
        case .again: settings.againHotkey = binding
        case .good: settings.goodHotkey = binding
        case .undo: settings.undoHotkey = binding
        }
        persist()
    }

    func resetDefaultHotkeys() {
        stopRecording()
        let defaults = AppSettings.default
        settings.triggerHotkey = defaults.triggerHotkey
        settings.revealHotkey = defaults.revealHotkey
        settings.againHotkey = defaults.againHotkey
        settings.goodHotkey = defaults.goodHotkey
        settings.undoHotkey = defaults.undoHotkey
        statusNote = "Default hotkeys restored"
        persist()
    }

    func toggleRecording(_ field: HotkeyField) {
        if recordingField == field {
            stopRecording()
            return
        }
        stopRecording()
        recordingField = field
        statusNote = "Press a shortcut with ⌘, ⌥, or ⌃ (Esc to cancel)"
        onRecordingChanged(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, let activeField = self.recordingField else { return event }
            if event.keyCode == 53 { // Escape
                self.stopRecording()
                self.statusNote = nil
                return nil
            }

            if let captured = Self.hotkeyBinding(from: event) {
                self.setBinding(captured, for: activeField)
                self.stopRecording()
                self.statusNote = "Saved \(activeField.title): \(captured.display)"
            } else {
                self.statusNote = "Include ⌘, ⌥, or ⌃ with a key"
            }
            return nil
        }
    }

    func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if recordingField != nil {
            recordingField = nil
            onRecordingChanged(false)
        }
    }

    private func persist() {
        let normalized = settings.normalized()
        settings = normalized
        onSave(normalized)
    }

    private static func hotkeyBinding(from event: NSEvent) -> HotkeyBinding? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mask: UInt32 = 0
        var symbols = ""

        if flags.contains(.control) {
            mask |= 8
            symbols += "⌃"
        }
        if flags.contains(.option) {
            mask |= 4
            symbols += "⌥"
        }
        if flags.contains(.shift) {
            mask |= 2
            symbols += "⇧"
        }
        if flags.contains(.command) {
            mask |= 1
            symbols += "⌘"
        }

        // Require at least one non-shift modifier so normal typing isn't intercepted.
        guard (mask & (1 | 4 | 8)) != 0 else { return nil }

        let code = UInt32(event.keyCode)
        let label = keyLabel(for: code, fallbackCharacters: event.charactersIgnoringModifiers)
        guard !label.isEmpty else { return nil }

        return HotkeyBinding(keyCode: code, modifiers: mask, display: symbols + label)
    }

    private static func keyLabel(for keyCode: UInt32, fallbackCharacters: String?) -> String {
        switch keyCode {
        case 36: return "↩"
        case 48: return "⇥"
        case 49: return "Space"
        case 51: return "⌫"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default:
            let cleaned = (fallbackCharacters ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            return cleaned
        }
    }
}

struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    private let intervalPresets: [(minutes: Int, label: String)] = [
        (0, "Paused"),
        (5, "5m"),
        (15, "15m"),
        (30, "30m"),
        (60, "60m"),
        (120, "2h")
    ]

    var body: some View {
        Form {
            Section("Review Schedule") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Interval")
                            .fontWeight(.medium)
                        Spacer()
                        Text(formatIntervalMinutes(viewModel.settings.reminderIntervalMinutes))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(viewModel.settings.reminderIntervalMinutes == 0 ? .secondary : .primary)
                    }

                    Slider(
                        value: Binding(
                            get: { Double(min(120, viewModel.settings.reminderIntervalMinutes)) },
                            set: { viewModel.updateReminderInterval(Int($0.rounded())) }
                        ),
                        in: 0...120,
                        step: 5
                    )
                    .labelsHidden()

                    HStack(spacing: 6) {
                        ForEach(intervalPresets, id: \.minutes) { preset in
                            let isSelected = viewModel.settings.reminderIntervalMinutes == preset.minutes
                            if isSelected {
                                Button(preset.label) {
                                    viewModel.updateReminderInterval(preset.minutes)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            } else {
                                Button(preset.label) {
                                    viewModel.updateReminderInterval(preset.minutes)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        Spacer()
                    }
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Cards per Popup Session")
                            .fontWeight(.medium)
                        Spacer()
                        Text("\(viewModel.settings.cardsPerSession) \(viewModel.settings.cardsPerSession == 1 ? "card" : "cards")")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }

                    Slider(
                        value: Binding(
                            get: { Double(viewModel.settings.cardsPerSession) },
                            set: { viewModel.updateCardsPerSession(Int($0.rounded())) }
                        ),
                        in: 1...10,
                        step: 1
                    )
                    .labelsHidden()

                    HStack {
                        Text("1 card")
                        Spacer()
                        Text("10 cards")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Section("Custom Hotkeys") {
                ForEach(HotkeyField.allCases) { field in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(field.title)
                                .fontWeight(.medium)
                            Text(field.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)

                        Button {
                            viewModel.toggleRecording(field)
                        } label: {
                            Text(
                                viewModel.recordingField == field
                                    ? "Press shortcut…"
                                    : (viewModel.binding(for: field)?.display ?? "Not set")
                            )
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 118)
                        }
                        .buttonStyle(.bordered)
                        .tint(viewModel.recordingField == field ? .accentColor : .secondary)
                        .controlSize(.small)

                        Button {
                            viewModel.setBinding(nil, for: field)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.binding(for: field) == nil)
                        .opacity(viewModel.binding(for: field) == nil ? 0.25 : 1.0)
                        .help("Clear shortcut")
                    }
                    .padding(.vertical, 1)
                }

                HStack {
                    Text(viewModel.statusNote ?? "Changes apply immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Defaults") {
                        viewModel.resetDefaultHotkeys()
                    }
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 520, height: 615)
    }

    private func formatIntervalMinutes(_ minutes: Int) -> String {
        if minutes == 0 { return "Paused" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rem = minutes % 60
        return rem == 0 ? "\(hours) hr" : "\(hours)h \(rem)m"
    }
}

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let viewModel: SettingsViewModel
    private var window: NSWindow?

    public init(
        initialSettings: AppSettings,
        onSave: @escaping (AppSettings) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void
    ) {
        self.viewModel = SettingsViewModel(
            initial: initialSettings,
            onSave: onSave,
            onRecordingChanged: onRecordingChanged
        )
        super.init()
    }

    public func sync(settings: AppSettings) {
        viewModel.sync(with: settings)
    }

    public func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(viewModel: viewModel))
            let win = NSWindow(contentViewController: hosting)
            win.title = "FlashDrop Settings"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            self.window = win
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        viewModel.stopRecording()
    }
}
