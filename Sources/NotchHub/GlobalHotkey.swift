import AppKit
import Carbon.HIToolbox

/// Системная горячая клавиша: не печатает символ в открытой программе и не просит разрешений.
@MainActor
final class GlobalHotkey {
    var onPress: (() -> Void)?
    private let id: UInt32
    init(id: UInt32 = 1) { self.id = id }
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var current: (code: Int, mods: Int)?

    /// nil — выключить. Возвращает false, если сочетание не удалось занять.
    @discardableResult func set(code: Int, mods: Int, enabled: Bool) -> Bool {
        guard enabled, mods != 0 else { unregister(); return true }
        if let current, current.code == code, current.mods == mods, hotkey != nil { return true }
        unregister()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context else { return noErr }
                let me = Unmanaged<GlobalHotkey>.fromOpaque(context).takeUnretainedValue()
                var pressed = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard pressed.id == MainActor.assumeIsolated({ me.id }) else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated { me.onPress?() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let status = RegisterEventHotKey(UInt32(code), Self.carbon(mods), EventHotKeyID(signature: 0x4B4C4144, id: id),
                                         GetApplicationEventTarget(), 0, &hotkey)
        guard status == noErr else { Log.write("Горячая клавиша быстрого ввода занята: \(status)"); hotkey = nil; return false }
        current = (code, mods)
        return true
    }

    func unregister() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil; current = nil
    }

    static func carbon(_ mods: Int) -> UInt32 {
        let f = NSEvent.ModifierFlags(rawValue: UInt(mods))
        return (f.contains(.command) ? UInt32(cmdKey) : 0) | (f.contains(.option) ? UInt32(optionKey) : 0)
            | (f.contains(.shift) ? UInt32(shiftKey) : 0) | (f.contains(.control) ? UInt32(controlKey) : 0)
    }
}
