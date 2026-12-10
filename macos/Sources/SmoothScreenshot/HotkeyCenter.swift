import Carbon.HIToolbox
import Foundation

private final class HotkeyBox: @unchecked Sendable {
    var handler: (@MainActor (UInt32) -> Void)?
}

private let hotkeyBox = HotkeyBox()

private let hotkeyProc: @convention(c) (EventHandlerCallRef?, EventRef?, UnsafeMutableRawPointer?) -> OSStatus = { _, event, _ in
    guard let event else { return noErr }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    if status != noErr { return status }
    let id = hotKeyID.id
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            hotkeyBox.handler?(id)
        }
    }
    return noErr
}

@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()
    private var refs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?

    func register(_ handler: @escaping @MainActor (UInt32) -> Void) {
        hotkeyBox.handler = handler
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotkeyProc, 1, &spec, nil, &handlerRef)
        add(id: 1, code: UInt32(kVK_F1), mods: 0)
        add(id: 2, code: UInt32(kVK_F3), mods: 0)
        add(id: 3, code: UInt32(kVK_F3), mods: UInt32(shiftKey))
        add(id: 4, code: UInt32(kVK_ANSI_X), mods: UInt32(cmdKey | shiftKey))
        add(id: 5, code: UInt32(kVK_ANSI_1), mods: UInt32(controlKey | optionKey))
        add(id: 6, code: UInt32(kVK_ANSI_3), mods: UInt32(controlKey | optionKey))
        add(id: 7, code: UInt32(kVK_F2), mods: 0)
        add(id: 8, code: UInt32(kVK_ANSI_2), mods: UInt32(controlKey | optionKey))
    }

    private func add(id: UInt32, code: UInt32, mods: UInt32) {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            code,
            mods,
            EventHotKeyID(signature: 0x4B545345, id: id),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            refs.append(ref)
        }
    }
}
