import Foundation

/// A fixed source is an explicit routing choice for both metadata and controls.
/// Automatic remains the default for existing installations.
enum MusicSource: String, CaseIterable, Identifiable, Sendable {
    case automatic = "auto"
    case yandex = "yandex"

    var id: Self { self }

    var bundleID: String? {
        switch self {
        case .automatic: return nil
        case .yandex: return "ru.yandex.desktop.music"
        }
    }

    var title: String {
        switch self {
        case .automatic: return tr("Автоматически", "Automatic")
        case .yandex: return tr("Яндекс Музыка", "Yandex Music")
        }
    }

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: Prefs.musicSource).flatMap(Self.init(rawValue:)) ?? .automatic
    }
}
