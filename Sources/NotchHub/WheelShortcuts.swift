import AppKit

/// Combinations offered for the wheel. ⌃ and ⌥⌘ are left out on purpose: macOS
/// narrows a drag to `.link` for them, which not every source app allows.
enum WheelKeys: String, CaseIterable, Identifiable {
    case shift, option, command, shiftOption, shiftCommand

    var id: Self { self }
    var flags: NSEvent.ModifierFlags {
        switch self {
        case .shift: return .shift
        case .option: return .option
        case .command: return .command
        case .shiftOption: return [.shift, .option]
        case .shiftCommand: return [.shift, .command]
        }
    }
    var label: String {
        switch self {
        case .shift: return "⇧"
        case .option: return "⌥"
        case .command: return "⌘"
        case .shiftOption: return "⇧⌥"
        case .shiftCommand: return "⇧⌘"
        }
    }
    var weight: Int { label.count }
}

struct WheelShortcuts: Equatable {
    var formats = WheelKeys.shift
    var tools = WheelKeys.shiftOption
    var actions = WheelKeys.shiftCommand

    static func key(for mode: ConvertMode) -> String {
        switch mode {
        case .formats: return Prefs.wheelKeysFormats
        case .tools: return Prefs.wheelKeysTools
        case .actions: return Prefs.wheelKeysActions
        }
    }

    /// Unknown or duplicated stored values fall back to the default set.
    static func load(_ defaults: UserDefaults = .standard) -> WheelShortcuts {
        func value(_ mode: ConvertMode) -> WheelKeys? { defaults.string(forKey: key(for: mode)).flatMap(WheelKeys.init) }
        guard let formats = value(.formats), let tools = value(.tools), let actions = value(.actions),
              Set([formats, tools, actions]).count == 3 else { return WheelShortcuts() }
        return WheelShortcuts(formats: formats, tools: tools, actions: actions)
    }

    func save(_ defaults: UserDefaults = .standard) {
        for mode in ConvertMode.allCases { defaults.set(self[mode].rawValue, forKey: Self.key(for: mode)) }
    }

    subscript(mode: ConvertMode) -> WheelKeys {
        switch mode {
        case .formats: return formats
        case .tools: return tools
        case .actions: return actions
        }
    }

    /// A combination already in use changes places with the edited one.
    func assigning(_ keys: WheelKeys, to mode: ConvertMode) -> WheelShortcuts {
        var values = Dictionary(uniqueKeysWithValues: ConvertMode.allCases.map { ($0, self[$0]) })
        if let owner = values.first(where: { $0.value == keys })?.key { values[owner] = self[mode] }
        values[mode] = keys
        return WheelShortcuts(formats: values[.formats]!, tools: values[.tools]!, actions: values[.actions]!)
    }

    /// The most specific held combination wins, so ⇧⌘ is not mistaken for ⇧.
    func mode(for flags: NSEvent.ModifierFlags) -> ConvertMode? {
        ConvertMode.allCases.filter { flags.isSuperset(of: self[$0].flags) }
            .max { self[$0].weight < self[$1].weight }
    }
}

extension ConvertMode {
    static let allCases: [ConvertMode] = [.formats, .tools, .actions]
    var title: String {
        switch self {
        case .formats: return tr("Форматы", "Formats")
        case .tools: return tr("Инструменты", "Tools")
        case .actions: return tr("Действия", "Actions")
        }
    }
}
