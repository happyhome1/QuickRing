import AppKit
import Carbon
import QuickRingCore

/// Carbon reserves exactly one user-selectable chord. No key log or accessibility permission.
final class HotKey {
    static let options: [String: (Int, Int, String)] = [
        "ctrlOptionQ": (kVK_ANSI_Q, controlKey | optionKey, "⌃⌥Q"),
        "ctrlShiftSpace": (kVK_Space, controlKey | shiftKey, "⌃⇧空格"),
        "optionShiftSpace": (kVK_Space, optionKey | shiftKey, "⌥⇧空格"),
        "ctrlOptionSpace": (kVK_Space, controlKey | optionKey, "⌃⌥空格"),
    ]
    private let signature: OSType = 0x5152_494e  // QRIN
    private var handler: EventHandlerRef?
    private var key: EventHotKeyRef?
    private var keyID: UInt32 = 0
    private(set) var selected = "none"
    var label: String { Self.options[selected]?.2 ?? "" }
    var action: (() -> Void)?

    func change(to name: String) throws {
        guard name != selected else { return }
        if name == "none" {
            if let key { UnregisterEventHotKey(key) }
            selected = name
            key = nil
            return
        }
        let failed = RingError("HOTKEY", "快捷键不可用或已被占用，请换一个组合。")
        guard let option = Self.options[name] else { throw failed }
        if handler == nil {
            var spec = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let result = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, context in
                    guard let context, let event else { return OSStatus(eventNotHandledErr) }
                    let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                    var id = EventHotKeyID()
                    guard
                        GetEventParameter(
                            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                        id.signature == owner.signature, id.id == owner.keyID
                    else { return OSStatus(eventNotHandledErr) }
                    owner.action?()
                    return noErr
                }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard result == noErr else { throw failed }
        }
        // Reserve the replacement before releasing the old shortcut.
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: keyID &+ 1)
        guard
            RegisterEventHotKey(UInt32(option.0), UInt32(option.1), id, GetApplicationEventTarget(), 0, &next)
                == noErr
        else { throw failed }
        if let key { UnregisterEventHotKey(key) }
        key = next
        selected = name
        keyID = id.id
    }
    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}
