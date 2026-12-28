import AppKit
import Carbon.HIToolbox

/// Команда, которую можно вызвать из любой программы. Номер — ещё и id у macOS.
enum HotkeyCommand: UInt32, CaseIterable {
    case expand = 3, notes = 1, tools = 2

    struct Keys { let enabled, mods, code, name: String }
    var keys: Keys {
        switch self {
        case .expand: return Keys(enabled: Prefs.hotkeyEnabled, mods: Prefs.hotkeyMods, code: Prefs.hotkeyCode, name: Prefs.hotkeyName)
        case .notes: return Keys(enabled: Prefs.quickHotkeyEnabled, mods: Prefs.quickHotkeyMods, code: Prefs.quickHotkeyCode, name: Prefs.quickHotkeyName)
        case .tools: return Keys(enabled: Prefs.toolsHotkeyEnabled, mods: Prefs.toolsHotkeyMods, code: Prefs.toolsHotkeyCode, name: Prefs.toolsHotkeyName)
        }
    }

    var title: String {
        switch self {
        case .expand: return tr("Развернуть чёлку", "Expand notch")
        case .notes: return tr("Заметки", "Notes")
        case .tools: return tr("Калькулятор и переводчик", "Calculator and translator")
        }
    }

    /// «⌃⇧N» для подсказок; nil — выключено.
    func displayName(in d: UserDefaults = .standard) -> String? { d.bool(forKey: keys.enabled) ? d.string(forKey: keys.name) : nil }

    /// Сочетание из настроек; nil — выключено.
    func shortcut(in d: UserDefaults = .standard) -> Shortcut? {
        guard d.bool(forKey: keys.enabled) else { return nil }
        return Shortcut(code: d.integer(forKey: keys.code), mods: d.integer(forKey: keys.mods))
    }

    /// Одно сочетание на две команды: побеждает та, что раньше в списке, а первой идёт «Развернуть чёлку».
    static func assigned(in d: UserDefaults = .standard) -> [HotkeyCommand: Shortcut] {
        var taken = Set<Shortcut>()
        return allCases.reduce(into: [:]) { result, command in
            if let shortcut = command.shortcut(in: d), taken.insert(shortcut).inserted { result[command] = shortcut }
        }
    }
}

struct Shortcut: Hashable {
    let code: Int, mods: Int   // mods — NSEvent.ModifierFlags

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: UInt(mods)).intersection([.command, .option, .control, .shift]) }

    var carbonMods: UInt32 {
        (flags.contains(.command) ? UInt32(cmdKey) : 0) | (flags.contains(.option) ? UInt32(optionKey) : 0)
            | (flags.contains(.shift) ? UInt32(shiftKey) : 0) | (flags.contains(.control) ? UInt32(controlKey) : 0)
    }

    /// Почему такое сочетание не годится; nil — годится.
    func problem(for command: HotkeyCommand, in d: UserDefaults = .standard, system: Set<Shortcut> = Shortcut.usedByMacOS()) -> String? {
        if flags.isDisjoint(with: [.command, .option, .control]) { return tr("Добавь ⌃, ⌥ или ⌘", "Add ⌃, ⌥ or ⌘") }
        if flags == .command { return tr("⌘ и одна клавиша заняты в программах", "Apps use ⌘ with a single key") }
        if Self.reserved.contains(self) || system.contains(where: { $0.code == code && $0.flags == flags }) { return tr("Это сочетание занято macOS", "macOS uses this shortcut") }
        if let other = HotkeyCommand.allCases.first(where: { $0 != command && $0.shortcut(in: d).map { $0.code == code && $0.flags == flags } == true }) {
            return tr("Уже занято: \(other.title)", "Already used: \(other.title)")
        }
        return nil
    }

    /// Системные сочетания, как они настроены на этом Mac: снимки экрана, Spotlight, столы, смена языка.
    static func usedByMacOS() -> Set<Shortcut> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(keys.compactMap { key in
            guard key[kHISymbolicHotKeyEnabled] as? Bool == true, let code = key[kHISymbolicHotKeyCode] as? Int, let mods = key[kHISymbolicHotKeyModifiers] as? Int else { return nil }
            let flags: [(Int, NSEvent.ModifierFlags)] = [(cmdKey, .command), (optionKey, .option), (shiftKey, .shift), (controlKey, .control)]
            return Shortcut(code: code, mods: Int(flags.reduce(into: NSEvent.ModifierFlags()) { if mods & $1.0 != 0 { $0.insert($1.1) } }.rawValue))
        })
    }

    /// Этих в списке macOS нет, но они тоже её.
    private static let reserved: Set<Shortcut> = {
        func s(_ code: Int, _ flags: NSEvent.ModifierFlags) -> Shortcut { Shortcut(code: code, mods: Int(flags.rawValue)) }
        return [s(kVK_ANSI_Q, [.control, .command]), s(kVK_ANSI_Q, [.shift, .command]), s(kVK_Escape, [.option, .command]), s(kVK_Tab, [.shift, .command])]
    }()

    /// «⌃⇧K». Буква — с латинской раскладки: на русской «K» и «Л» — одна и та же клавиша.
    var name: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
            + Self.keyName(code)
    }

    private static func keyName(_ code: Int) -> String {
        let special = [kVK_Space: tr("Пробел", "Space"), kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌅", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
                       kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_UpArrow: "↑",
                       kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
                       kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
        if let name = special[code] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "№\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var text = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, text.count, &length, &text)
        }
        let name = String(utf16CodeUnits: text, count: length).trimmed.uppercased()
        return name.isEmpty ? "№\(code)" : name
    }
}

/// Какие сочетания macOS не отдала: их уже держит другая программа. Видно в настройках.
@MainActor
final class HotkeyStatus: ObservableObject {
    static let shared = HotkeyStatus()
    @Published var refused: Set<HotkeyCommand> = []
}

/// Системная горячая клавиша: не печатает символ в открытой программе и не просит разрешений.
@MainActor
final class GlobalHotkey {
    let command: HotkeyCommand
    var onPress: (() -> Void)?
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var current: Shortcut?

    init(_ command: HotkeyCommand) { self.command = command }

    /// nil — выключить. Возвращает false, если сочетание не удалось занять.
    @discardableResult func set(_ shortcut: Shortcut?) -> Bool {
        guard let shortcut, !shortcut.flags.isEmpty else { unregister(); return true }
        if current == shortcut, hotkey != nil { return true }
        unregister()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context else { return noErr }
                let me = Unmanaged<GlobalHotkey>.fromOpaque(context).takeUnretainedValue()
                var pressed = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard pressed.id == MainActor.assumeIsolated({ me.command.rawValue }) else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated { me.onPress?() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let status = RegisterEventHotKey(UInt32(shortcut.code), shortcut.carbonMods, EventHotKeyID(signature: 0x4B4C4144, id: command.rawValue),
                                         GetApplicationEventTarget(), 0, &hotkey)
        guard status == noErr else { Log.write("Сочетание \(shortcut.name) занято: \(status)"); hotkey = nil; return false }
        current = shortcut
        return true
    }

    func unregister() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil; current = nil
    }
}
