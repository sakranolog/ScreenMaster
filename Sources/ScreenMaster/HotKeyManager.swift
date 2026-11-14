import AppKit
import Carbon

/// Registers ScreenMaster's global hotkeys (capture + record) using the Carbon
/// Hot Key API and invokes the matching handler whenever one is pressed.
final class HotKeyManager {
    static let shared = HotKeyManager()

    enum Action: UInt32 {
        case capture = 1
        case record = 2
    }

    private var handlers: [Action: () -> Void] = [:]
    private var hotKeyRefs: [Action: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private let signature: OSType = 0x53435253 // 'SCRS'

    /// Back-compat: the capture hotkey's handler.
    var onHotKey: (() -> Void)? {
        get { handlers[.capture] }
        set { handlers[.capture] = newValue }
    }

    private init() {
        installHandler()
    }

    func setHandler(for action: Action, _ handler: @escaping () -> Void) {
        handlers[action] = handler
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: OSType(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let userData, let event else { return noErr }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, let action = Action(rawValue: hotKeyID.id) else { return noErr }
            DispatchQueue.main.async { manager.handlers[action]?() }
            return noErr
        }, 1, &spec, userData, &handlerRef)
    }

    /// (Re)register the capture hotkey with the given Carbon key code and modifier mask.
    func register(keyCode: UInt32, modifiers: UInt32) {
        register(.capture, keyCode: keyCode, modifiers: modifiers)
    }

    /// (Re)register one hotkey. A key code of 0 with no modifiers clears it.
    func register(_ action: Action, keyCode: UInt32, modifiers: UInt32) {
        unregister(action)
        guard modifiers != 0 else { return }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKeyRefs[action] = ref
        } else {
            NSLog("ScreenMaster: failed to register \(action) hotkey (status \(status))")
        }
    }

    func unregister(_ action: Action = .capture) {
        if let ref = hotKeyRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
        }
    }
}
