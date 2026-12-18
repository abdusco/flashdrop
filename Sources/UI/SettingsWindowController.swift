import AppKit
import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case shortcuts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .shortcuts: return "Shortcuts"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .shortcuts: return "command"
        }
    }
}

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
        case .again: return "Mark Again"
        case .good: return "Mark Good"
        case .undo: return "Undo Review"
        }
    }

    public var subtitle: String {
        switch self {
        case .trigger: return "Global shortcut from any app"
        case .reveal: return "While popup shows front"
        case .again: return "While popup is revealed"
        case .good: return "While popup is revealed"
        case .undo: return "During post-review feedback"
        }
    }

    public var symbolName: String {
        switch self {
        case .trigger: return "bolt.fill"
        case .reveal: return "eye.fill"
        case .again: return "xmark"
        case .good: return "checkmark"
        case .undo: return "arrow.uturn.backward"
        }
    }

    public var tint: Color {
        switch self {
        case .trigger: return .blue
        case .reveal: return .indigo
        case .again: return .red
        case .good: return .green
        case .undo: return .orange
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
    @Published var settings: AppSettings
    @Published var recordingField: HotkeyField?
    @Published var statusNote: String?

    let databaseURL: URL
    private let onSave: (AppSettings) -> Void
    private let onRecordingChanged: (Bool) -> Void
    private let onRevealDatabase: () -> Void
    private var keyMonitor: Any?

    init(
        initial: AppSettings,
        databaseURL: URL,
        onSave: @escaping (AppSettings) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void,
        onRevealDatabase: @escaping () -> Void
    ) {
        self.settings = initial.normalized()
        self.databaseURL = databaseURL
        self.onSave = onSave
        self.onRecordingChanged = onRecordingChanged
        self.onRevealDatabase = onRevealDatabase
    }

    var displayDatabasePath: String {
        let home = NSHomeDirectory()
        let full = databaseURL.path
        if full.hasPrefix(home) {
            return "~" + full.dropFirst(home.count)
        }
        return full
    }

    func revealDatabase() {
        onRevealDatabase()
    }

    func sync(with external: AppSettings) {
        self.settings = external.normalized()
    }

    func selectTab(_ tab: SettingsTab) {
        if tab != .shortcuts {
            stopRecording()
        }
        selectedTab = tab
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
        statusNote = "Default shortcuts restored"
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
            return (fallbackCharacters ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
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
        VStack(spacing: 0) {
            tabBar
            Divider()

            Group {
                switch viewModel.selectedTab {
                case .general:
                    generalTab
                case .shortcuts:
                    shortcutsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 520, height: 436)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = viewModel.selectedTab == tab
                Button {
                    viewModel.selectTab(tab)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                        Text(tab.title)
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
                    )
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: "Review Schedule") {
                VStack(alignment: .leading, spacing: 14) {
                    // Interval row
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            iconBadge(systemName: "clock.fill", tint: .blue)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Interval")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("How often review popups appear")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            valuePill(
                                formatIntervalMinutes(viewModel.settings.reminderIntervalMinutes),
                                muted: viewModel.settings.reminderIntervalMinutes == 0
                            )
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
                                Button {
                                    viewModel.updateReminderInterval(preset.minutes)
                                } label: {
                                    Text(preset.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Divider()

                    // Cards per session row
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            iconBadge(systemName: "rectangle.stack.fill", tint: .indigo)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Cards per Popup Session")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Cards reviewed in one go before hiding")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            valuePill(
                                "\(viewModel.settings.cardsPerSession) \(viewModel.settings.cardsPerSession == 1 ? "card" : "cards")",
                                muted: false
                            )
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
                            Text("5 cards")
                            Spacer()
                            Text("10 cards")
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    }
                }
            }

            settingsCard(title: "Storage") {
                HStack(spacing: 10) {
                    iconBadge(systemName: "cylinder.split.1x2.fill", tint: .teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SQLite Database")
                            .font(.system(size: 13, weight: .semibold))
                        Text(viewModel.displayDatabasePath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 10)
                    Button {
                        viewModel.revealDatabase()
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(20)
    }

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Custom Hotkeys") {
                VStack(spacing: 0) {
                    ForEach(Array(HotkeyField.allCases.enumerated()), id: \.element.id) { index, field in
                        if index > 0 {
                            Divider()
                                .padding(.vertical, 8)
                        }
                        HStack(spacing: 10) {
                            iconBadge(systemName: field.symbolName, tint: field.tint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(field.title)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(field.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 10)

                            let isRecording = viewModel.recordingField == field
                            let binding = viewModel.binding(for: field)

                            Button {
                                viewModel.toggleRecording(field)
                            } label: {
                                Text(isRecording ? "Press shortcut…" : (binding?.display ?? "Not set"))
                                    .font(.system(size: 12, weight: .medium, design: binding != nil && !isRecording ? .rounded : .default))
                                    .foregroundStyle(isRecording ? Color.accentColor : (binding != nil ? Color.primary : Color.secondary))
                                    .frame(width: 116)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(isRecording ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)

                            Button {
                                viewModel.setBinding(nil, for: field)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(binding == nil)
                            .opacity(binding == nil ? 0.22 : 0.85)
                            .help("Clear shortcut")
                        }
                    }
                }
            }

            HStack {
                Text(viewModel.statusNote ?? "Popup hotkeys only activate while a flashcard is visible.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset Defaults") {
                    viewModel.resetDefaultHotkeys()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 2)
        }
        .padding(20)
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
        }
    }

    private func iconBadge(systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(0.16))
            )
    }

    private func valuePill(_ text: String, muted: Bool) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(muted ? Color.secondary : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.07))
            )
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
        databaseURL: URL,
        onSave: @escaping (AppSettings) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void,
        onRevealDatabase: @escaping () -> Void
    ) {
        self.viewModel = SettingsViewModel(
            initial: initialSettings,
            databaseURL: databaseURL,
            onSave: onSave,
            onRecordingChanged: onRecordingChanged,
            onRevealDatabase: onRevealDatabase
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
