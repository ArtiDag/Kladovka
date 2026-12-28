import AppKit
import SwiftUI

/// Раз в день узнаёт у GitHub номер последней версии. Сама ничего не скачивает и не ставит:
/// только сообщает и открывает страницу загрузки.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    /// Страница постоянная: адрес из ответа сервера не открываем.
    static let page = URL(string: "https://github.com/ArtiDag/Kladovka/releases/latest")!
    private nonisolated static let source = URL(string: "https://api.github.com/repos/ArtiDag/Kladovka/releases/latest")!
    private enum Key { static let latest = "updateLatest", checked = "updateChecked", announced = "updateAnnounced" }

    enum Status: Equatable { case idle, checking, upToDate, failed }
    @Published private(set) var status: Status = .idle
    @Published private(set) var latest: String?
    /// Возвращает false, если показать сейчас нельзя: попробуем при следующей проверке.
    var onNew: (@MainActor (String) -> Bool)?

    let current: String
    private let defaults: UserDefaults
    private let fetch: @Sendable () async -> String?
    private let now: () -> Date
    private var timer: Timer?

    init(current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         fetch: @escaping @Sendable () async -> String? = { await UpdateChecker.latestTag() }) {
        self.current = current; self.defaults = defaults; self.now = now; self.fetch = fetch
        latest = defaults.string(forKey: Key.latest)
    }

    /// Версия новее установленной, если она есть.
    var available: String? { latest.flatMap { Self.isNewer($0, than: current) ? $0 : nil } }

    func start() {
        guard timer == nil else { return }
        // Не сразу при входе в систему: сеть может ещё не подняться.
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in Task { @MainActor in await self?.tick() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in Task { @MainActor in await self?.tick() } }
    }

    func tick() async {
        guard defaults.bool(forKey: Prefs.checkUpdates) else { return }
        let last = defaults.object(forKey: Key.checked) as? Date ?? .distantPast
        if abs(now().timeIntervalSince(last)) >= 86_400 { await check() }
        announce()
    }

    func check() async {
        guard status != .checking else { return }
        status = .checking
        guard let tag = await fetch(), let version = Self.version(tag) else { status = .failed; return }
        latest = version
        defaults.set(version, forKey: Key.latest)
        defaults.set(now(), forKey: Key.checked)
        status = available == nil ? .upToDate : .idle
    }

    /// О каждой версии — один раз.
    private func announce() {
        guard let version = available, defaults.string(forKey: Key.announced) != version, onNew?(version) == true else { return }
        defaults.set(version, forKey: Key.announced)
    }

    func openPage() { NSWorkspace.shared.open(Self.page) }

    /// «v1.2.0» → «1.2.0»; всё, что не похоже на номер версии, отбрасываем.
    nonisolated static func version(_ tag: String) -> String? {
        let s = tag.trimmed.lowercased().hasPrefix("v") ? String(tag.trimmed.dropFirst()) : tag.trimmed
        return s.range(of: #"^\d{1,4}(\.\d{1,4}){1,3}$"#, options: .regularExpression) == nil ? nil : s
    }
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    nonisolated static func latestTag() async -> String? {
        struct Release: Decodable { let tag_name: String }
        var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Release.self, from: data))?.tag_name
    }
}

/// Строки настроек: переключатель и состояние.
struct UpdateSettings: View {
    @AppStorage(Prefs.checkUpdates) private var enabled = true
    @ObservedObject var updates = UpdateChecker.shared

    private var caption: String {
        if let v = updates.available { return tr("Вышла версия \(v)", "Version \(v) is available") }
        switch updates.status {
        case .checking: return tr("Проверяю…", "Checking…")
        case .upToDate: return tr("Новее пока нет", "You're up to date")
        case .failed: return tr("Не удалось проверить. Попробуй позже", "Couldn't check. Try again later")
        case .idle: return tr("Новая версия скачивается вручную", "You download and install new versions yourself")
        }
    }

    var body: some View {
        SettingsDesignRow(tr("Сообщать о новых версиях", "Notify about new versions"),
                          caption: tr("Раз в день узнаёт у GitHub номер последней версии", "Asks GitHub for the latest version number once a day")) {
            Toggle(tr("Сообщать о новых версиях", "Notify about new versions"), isOn: $enabled).labelsHidden()
        }
        SettingsDesignRow(tr("Версия \(updates.current)", "Version \(updates.current)"), caption: caption) {
            if updates.available != nil { Button(tr("Скачать…", "Download…")) { updates.openPage() } }
            else { Button(tr("Проверить", "Check now")) { Task { await updates.check() } }.disabled(updates.status == .checking) }
        }
    }
}
