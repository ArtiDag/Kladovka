import AppKit
import Network
import SwiftUI

// MARK: - Погода

/// Погода в раскрытой чёлке рядом с музыкой. Источник — Open-Meteo (без ключа и регистрации).
/// Город по умолчанию берём из часового пояса системы — без геолокации и разрешений.
@MainActor
final class WeatherService: ObservableObject {
    @Published private(set) var temp: Int?
    @Published private(set) var condition = ""   // WMO-код состояния
    @Published private(set) var precip: Double?  // осадки, мм (сейчас)
    @Published private(set) var dayLo: Int?
    @Published private(set) var dayHi: Int?
    @Published private(set) var isDay: Bool?
    @Published private(set) var city = ""
    @Published private(set) var searching = false
    @Published private(set) var refreshing = false
    @Published private(set) var forecastError: String?
    @Published private(set) var searchError: String?
    @Published private(set) var didSearch = false
    @Published private(set) var lastUpdated: Date?
    /// В каких градусах получен показанный прогноз.
    @Published private(set) var fahrenheit = false
    var loading: Bool { searching || refreshing }
    /// Варианты поиска города — выбирает пользователь (город, регион, страна).
    @Published private(set) var geoResults: [GeoResult] = []

    typealias Forecast = (Int, String, Double?, Int?, Int?, Bool?)
    private let defaults: UserDefaults
    private let fetchForecast: (Double, Double) async -> Forecast?
    enum LocationSearchResult { case success([GeoResult]), failure }
    private let fetchLocations: (String) async -> LocationSearchResult
    private let now: () -> Date
    private var forecastTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var forecastID = 0
    private var searchID = 0
    private var timer: Timer?
    private var retryTask: Task<Void, Never>?
    private var failures = 0
    private var network: NWPathMonitor?
    private var online = true

    /// После включения Mac сети ещё нет: повторяем через 1, 2, 4, 8 минут, дальше — обычные 15.
    static func retryDelay(afterFailures n: Int) -> TimeInterval? { (1...4).contains(n) ? 60 * pow(2, Double(n - 1)) : nil }

    private var savedCityTitle: String {
        // An empty registered display-title default must not hide the city
        // saved by an older installation before full location titles existed.
        for key in [Prefs.weatherTitle, Prefs.weatherCity] {
            if let value = defaults.string(forKey: key), !value.trimmed.isEmpty { return value }
        }
        return ""
    }

    var symbol: String { WeatherStyle.symbol(condition: condition, isDay: isDay) }
    var caption: String { WeatherStyle.caption(condition: condition) }
    var compactCaption: String { WeatherStyle.compactCaption(condition: condition) }
    var forecastIsStale: Bool {
        guard let lastUpdated else { return false }
        return forecastError != nil || now().timeIntervalSince(lastUpdated) > 30 * 60
    }

    init(defaults: UserDefaults = .standard, automaticallyStart: Bool = true,
         fetchForecast: ((Double, Double) async -> Forecast?)? = nil,
         fetchLocations: ((String) async -> [GeoResult])? = nil,
         fetchLocationResult: ((String) async -> LocationSearchResult)? = nil,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.fetchForecast = fetchForecast ?? { await Self.openMeteo(lat: $0, lon: $1) }
        if let fetchLocationResult { self.fetchLocations = fetchLocationResult }
        else if let fetchLocations { self.fetchLocations = { .success(await fetchLocations($0)) } }
        else { self.fetchLocations = { await Self.fetchGeoResult($0) } }
        self.now = now
        guard automaticallyStart else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshIfOn() }
        }
        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                // Сразу после подключения имена серверов ещё не находятся.
                if online { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                self?.networkChanged(online: online)
            }
        }
        network.start(queue: .global(qos: .utility))
        self.network = network
        if Prefs.bool(Prefs.weatherEnabled) { start() }
    }

    /// Градусы как в системе: «Язык и регион» → «Температура», а если там не выбрано — по региону.
    nonisolated static func usesFahrenheit(unit: String? = UserDefaults.standard.string(forKey: "AppleTemperatureUnit"),
                                           region: String? = Locale.current.region?.identifier) -> Bool {
        if let unit { return unit == "Fahrenheit" }
        return ["US", "BS", "BZ", "KY", "PW", "LR", "FM", "MH"].contains(region ?? "")
    }

    /// Сеть вернулась: не ждём очередной попытки, если погоды нет или она устарела.
    func networkChanged(online now: Bool) {
        defer { online = now }
        guard now, !online, lastUpdated == nil || forecastIsStale else { return }
        failures = 0
        refreshIfOn()
    }

    func start() {
        // Сначала — сохранённый выбор: он переживает перезагрузку, угадывать заново не надо.
        // Проверяем UserDefaults, а не свойство city: при запуске оно пустое, иначе угадайка
        // из часового пояса перезаписала бы выбранный город.
        let saved = savedCityTitle
        guard saved.isEmpty else {
            city = saved
            refresh()
            return
        }
        // Город из часового пояса (Europe/Moscow → Moscow) — стартовое предположение,
        // берём первый найденный вариант молча; неточно — поправится ручным поиском.
        let guess = TimeZone.current.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? ""
        searchID += 1
        let id = searchID
        searchTask?.cancel()
        searching = true
        searchError = nil
        searchTask = Task {
            let result = await fetchLocations(guess.isEmpty ? "Moscow" : guess)
            guard !Task.isCancelled, id == searchID else { return }
            searching = false
            switch result {
            case .success(let found):
                if let first = found.first { pick(first) }
                else { searchError = tr("Город не определён. Найди его по названию.", "City not found. Search for it by name.") }
            case .failure:
                searchError = tr("Не удалось определить город. Повтори поиск.", "Could not find a city. Try searching again.")
            }
        }
    }

    func stop() {
        forecastID += 1; searchID += 1
        forecastTask?.cancel(); searchTask?.cancel(); retryTask?.cancel()
        retryTask = nil; failures = 0
        forecastTask = nil; searchTask = nil
        refreshing = false; searching = false
        geoResults = []
        searchError = nil; didSearch = false
        clearForecast()
    }

    private func clearForecast() {
        temp = nil; condition = ""; precip = nil; dayLo = nil; dayHi = nil; isDay = nil
        lastUpdated = nil; forecastError = nil
    }

    private func refreshIfOn() {
        guard defaults.bool(forKey: Prefs.weatherEnabled) else { return }
        // Города ещё нет, если при первом запуске не было сети. Чужой поиск в настройках не перебиваем.
        if savedCityTitle.isEmpty { if !searching, geoResults.isEmpty { start() } } else { refresh() }
    }

    /// Поиск города (Open-Meteo Geocoding): показывает варианты — город, регион, страна.
    func search(_ query: String) {
        searchID += 1
        let id = searchID
        searchTask?.cancel()
        geoResults = []
        searchError = nil; didSearch = false
        guard !query.trimmed.isEmpty else { searching = false; return }
        searching = true
        searchTask = Task {
            let results = await fetchLocations(query)
            guard !Task.isCancelled, id == searchID else { return }
            switch results {
            case .success(let found): geoResults = found
            case .failure:
                searchError = tr("Не удалось выполнить поиск. Проверь подключение и повтори.",
                                 "Search failed. Check your connection and try again.")
            }
            didSearch = true
            searching = false
        }
    }

    nonisolated static func fetchGeo(_ query: String) async -> [GeoResult] {
        if case .success(let results) = await fetchGeoResult(query) { return results }
        return []
    }

    nonisolated private static func fetchGeoResult(_ query: String) async -> LocationSearchResult {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [URLQueryItem(name: "name", value: query), URLQueryItem(name: "count", value: "5"),
                                 URLQueryItem(name: "language", value: Lang.isRussian ? "ru" : "en")]
        guard let url = components.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] as? Bool != true else { return .failure }
        let list = obj["results"] as? [[String: Any]] ?? []
        return .success(list.compactMap { r in
            guard let lat = (r["latitude"] as? NSNumber)?.doubleValue,
                  let lon = (r["longitude"] as? NSNumber)?.doubleValue,
                  let name = r["name"] as? String else { return nil }
            let parts = [r["admin1"] as? String, r["country"] as? String].compactMap { $0 }
            return GeoResult(city: name, title: parts.isEmpty ? name : "\(name) · \(parts.joined(separator: ", "))",
                             lat: lat, lon: lon)
        })
    }

    /// Пользователь выбрал город из списка — запоминаем и сразу обновляем.
    func pick(_ r: GeoResult) {
        let d = defaults
        d.set(r.lat, forKey: Prefs.weatherLat)
        d.set(r.lon, forKey: Prefs.weatherLon)
        d.set(r.city, forKey: Prefs.weatherCity)
        d.set(r.title, forKey: Prefs.weatherTitle)
        searchID += 1
        searchTask?.cancel()
        searching = false
        searchError = nil; didSearch = false
        city = r.title
        geoResults = []
        clearForecast()
        refresh()
    }

    func refresh() {
        forecastID += 1
        let id = forecastID
        forecastTask?.cancel()
        retryTask?.cancel(); retryTask = nil
        refreshing = false
        forecastError = nil
        let title = savedCityTitle
        if city != title { clearForecast() }
        city = title
        guard !city.isEmpty,
              defaults.object(forKey: Prefs.weatherLat) != nil,
              defaults.object(forKey: Prefs.weatherLon) != nil else {
            if !city.isEmpty { forecastError = tr("Выбери город заново, чтобы обновить погоду.", "Select the city again to update the weather.") }
            return
        }
        let lat = defaults.double(forKey: Prefs.weatherLat), lon = defaults.double(forKey: Prefs.weatherLon)
        guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
            forecastError = tr("Не удалось определить координаты. Выбери город заново.", "Invalid city coordinates. Select the city again.")
            return
        }
        refreshing = true
        let fahrenheit = Self.usesFahrenheit()
        forecastTask = Task {
            let result = await fetchForecast(lat, lon)
            guard !Task.isCancelled, id == forecastID else { return }
            refreshing = false
            if let r = result {
                temp = r.0; condition = r.1; precip = r.2; dayLo = r.3; dayHi = r.4; isDay = r.5; self.fahrenheit = fahrenheit
                lastUpdated = now()
                failures = 0
            } else {
                forecastError = tr("Не удалось обновить погоду. Повтори попытку.", "Weather could not be updated. Try again.")
                failures += 1
                if failures == 1 { Log.write("Погода: не удалось обновить") }
                if timer != nil, let delay = Self.retryDelay(afterFailures: failures) { retry(after: delay) }
            }
        }
    }

    private func retry(after delay: TimeInterval) {
        retryTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            self?.refreshIfOn()
        }
    }

    // MARK: Источники

    /// Температура, код состояния WMO, осадки мм (nil, если сухо), мин/макс сегодня.
    private static func openMeteo(lat: Double, lon: Double) async -> Forecast? {
        let u = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)"
            + "&current=temperature_2m,weather_code,precipitation,is_day"
            + "&daily=temperature_2m_max,temperature_2m_min&forecast_days=1&timezone=auto"
            + (usesFahrenheit() ? "&temperature_unit=fahrenheit" : "")
        guard let url = URL(string: u),
              let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cur = obj["current"] as? [String: Any],
              let t = (cur["temperature_2m"] as? NSNumber)?.doubleValue else { return nil }
        let code = (cur["weather_code"] as? NSNumber).map(String.init) ?? ""
        let p = (cur["precipitation"] as? NSNumber).flatMap { $0.doubleValue > 0 ? $0.doubleValue : nil }
        let daily = obj["daily"] as? [String: Any]
        let lo = (daily?["temperature_2m_min"] as? [NSNumber])?.first.map { Int($0.doubleValue.rounded()) }
        let hi = (daily?["temperature_2m_max"] as? [NSNumber])?.first.map { Int($0.doubleValue.rounded()) }
        let daylight = (cur["is_day"] as? NSNumber)?.boolValue
        return (Int(t.rounded()), code, p, lo, hi, daylight)
    }
}

/// Город из поиска: короткое имя для хранения и полное «имя · регион, страна» для показа.
struct GeoResult: Identifiable {
    let city: String
    let title: String
    let lat: Double
    let lon: Double
    let id = UUID()
}

// MARK: - Состояние → иконка и подпись

enum WeatherStyle {
    /// Short display labels for the compact strip. The complete caption remains
    /// available for Settings and hover help, including weather hazards.
    static func compactCaption(condition: String) -> String {
        guard let code = Int(condition) else { return caption(condition: condition) }
        switch code {
        case 1: return tr("Почти ясно", "Mostly clear")
        case 2: return tr("Облачно", "Partly cloudy")
        default: return caption(condition: condition)
        }
    }

    /// WMO weather interpretation codes (Open-Meteo) → SF Symbol.
    static func symbol(condition: String, isDay: Bool? = nil) -> String {
        guard let c = Int(condition) else { return "cloud.fill" }
        switch c {
        case 0, 1: return isDay == false ? "moon.stars.fill" : "sun.max.fill"
        case 2: return isDay == false ? "cloud.moon.fill" : "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...55, 56, 57: return "cloud.drizzle.fill"
        case 61...65, 66, 67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95: return "cloud.bolt.rain.fill"
        case 96, 99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    static func caption(condition: String) -> String {
        guard let c = Int(condition) else { return "" }
        switch c {
        case 0: return tr("Ясно", "Clear")
        case 1: return tr("Преимущественно ясно", "Mostly clear")
        case 2: return tr("Переменная облачность", "Partly cloudy")
        case 3: return tr("Пасмурно", "Overcast")
        case 45, 48: return tr("Туман", "Fog")
        case 51...55: return tr("Морось", "Drizzle")
        case 56, 57: return tr("Ледяная морось", "Freezing drizzle")
        case 61, 63, 80: return tr("Небольшой дождь", "Light rain")
        case 65, 81, 82: return tr("Дождь", "Rain")
        case 66, 67: return tr("Ледяной дождь", "Freezing rain")
        case 71, 73, 77, 85: return tr("Небольшой снег", "Light snow")
        case 75, 86: return tr("Снег", "Snow")
        case 95: return tr("Гроза", "Thunderstorm")
        case 96, 99: return tr("Гроза с градом", "Thunderstorm with hail")
        default: return ""
        }
    }
}
