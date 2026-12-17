import Carbon
import Foundation

public enum HotkeyAction: UInt32 {
    case trigger = 1
    case reveal = 2
    case again = 3
    case good = 4
    case undo = 5
}

/// Manages global macOS hotkeys via Carbon `RegisterEventHotKey` (requires no Accessibility permission).
/// `trigger` stays registered globally; popup-scoped actions (`reveal`, `again`, `good`, `undo`)
/// are only registered while the floating flashcard pill is visible.
@MainActor
public final class HotkeyManager {
    private static let signature: OSType = 0x464C4452 // 'FLDR'

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [HotkeyAction: EventHotKeyRef] = [:]
    private var settings: AppSettings = .default
    private var isPopupActive: Bool = false
    private var isSuspended: Bool = false

    public var onAction: ((HotkeyAction) -> Void)?

    public init() {
        installEventHandler()
    }

    deinit {
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    public func apply(settings: AppSettings) {
        self.settings = settings
        reregisterAll()
    }

    public func setPopupActive(_ active: Bool) {
        guard isPopupActive != active else { return }
        isPopupActive = active
        reregisterPopupHotkeys()
    }

    public func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        reregisterAll()
    }

    // MARK: - Private

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData = userData, let event = event else { return OSStatus(eventNotHandledErr) }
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
                guard err == noErr, let action = HotkeyAction(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.onAction?(action)
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr {
            NSLog("FlashDrop: failed to install Carbon hotkey handler (status=%d)", status)
        }
    }

    private func reregisterAll() {
        unregister(.trigger)
        if !isSuspended, let binding = settings.triggerHotkey {
            register(action: .trigger, binding: binding)
        }
        reregisterPopupHotkeys()
    }

    private func reregisterPopupHotkeys() {
        let popupActions: [(HotkeyAction, HotkeyBinding?)] = [
            (.reveal, settings.revealHotkey),
            (.again, settings.againHotkey),
            (.good, settings.goodHotkey),
            (.undo, settings.undoHotkey)
        ]
        for (action, _) in popupActions {
            unregister(action)
        }
        guard isPopupActive && !isSuspended else { return }

        // Avoid registering a popup hotkey that duplicates the global trigger hotkey.
        for (action, maybeBinding) in popupActions {
            guard let binding = maybeBinding else { continue }
            if binding == settings.triggerHotkey { continue }
            register(action: action, binding: binding)
        }
    }

    private func register(action: HotkeyAction, binding: HotkeyBinding) {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let carbonMods = carbonModifiers(from: binding.modifiers)
        let status = RegisterEventHotKey(
            binding.keyCode,
            carbonMods,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let ref = hotKeyRef {
            hotKeyRefs[action] = ref
        }
    }

    private func unregister(_ action: HotkeyAction) {
        if let ref = hotKeyRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
        }
    }

    private func carbonModifiers(from mask: UInt32) -> UInt32 {
        var mods: UInt32 = 0
        if (mask & 1) != 0 { mods |= UInt32(cmdKey) }
        if (mask & 2) != 0 { mods |= UInt32(shiftKey) }
        if (mask & 4) != 0 { mods |= UInt32(optionKey) }
        if (mask & 8) != 0 { mods |= UInt32(controlKey) }
        return mods
    }
}
