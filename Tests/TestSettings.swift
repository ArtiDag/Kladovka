import Foundation

/// Настройки для проверок лежат во временной папке. С обычным именем macOS через десять секунд
/// оставляет в папке настроек пользователя пустой файл, и после каждого прогона их становилось больше.
enum TestSettings {
    private static let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-checks/" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestSettings.folder) }
        return url
    }()

    /// Имя набора для `UserDefaults(suiteName:)` и `removePersistentDomain(forName:)`.
    static func suite(_ name: String) -> String { folder.appendingPathComponent(name).path }
}
