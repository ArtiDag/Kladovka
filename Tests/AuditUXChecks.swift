import AppKit
import SwiftUI

private struct AuditUXFailure: Error { let message: String }

private struct AuditHomeFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

@MainActor private final class AuditHomeFrames { var values: [String: CGRect] = [:] }

private extension View {
    func auditHomeFrame(_ row: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: AuditHomeFramesKey.self, value: [row: geometry.frame(in: .global)])
        })
    }
}

@MainActor
func runAuditUXChecks() async throws {
    func check(_ value: Bool, _ message: String) throws {
        if !value { throw AuditUXFailure(message: message) }
    }
    func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw AuditUXFailure(message: "Weather state did not settle")
    }

    var thresholds = BatteryWarningThresholds()
    var warnings: [Int] = []
    for percent in [100, 16, 15, 14, 13, 11, 10, 9, 8, 6, 5, 4, 3, 2, 1, 0] {
        if let warning = thresholds.consume(percent: percent) { warnings.append(warning) }
    }
    try check(warnings == [15, 10, 5], "Warnings must fire at 15/10/5 only")
    _ = thresholds.consume(percent: 21)
    try check(thresholds.consume(percent: 9) == 9, "A jump across thresholds should emit one current warning")
    try check(thresholds.consume(percent: 11) == nil && thresholds.consume(percent: 9) == nil,
              "Threshold oscillation must not repeat the warning")
    try check(thresholds.consume(percent: 4) == 4, "A subsequent lower threshold should still warn")
    try check(thresholds.consume(percent: -1) == nil && thresholds.consume(percent: 101) == nil,
              "Invalid battery samples must not change threshold state")

    let suite = TestSettings.suite("Kladovka.AuditUX." + UUID().uuidString)
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("Test city", forKey: Prefs.weatherCity)
    defaults.set("Test city", forKey: Prefs.weatherTitle)
    defaults.set(0.0, forKey: Prefs.weatherLat)
    defaults.set(0.0, forKey: Prefs.weatherLon)
    var forecast: WeatherService.Forecast?
    var locationResult = WeatherService.LocationSearchResult.success([])
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let weather = WeatherService(defaults: defaults, automaticallyStart: false,
                                 fetchForecast: { _, _ in forecast },
                                 fetchLocationResult: { _ in locationResult }, now: { clock })
    weather.refresh()
    try await wait { !weather.refreshing }
    try check(weather.city == "Test city" && weather.temp == nil && weather.forecastError != nil,
              "Forecast failure must retain selected city and publish an error")
    forecast = (12, "1", nil, 5, 14, true)
    weather.refresh()
    try await wait { !weather.refreshing }
    try check(weather.temp == 12 && weather.lastUpdated == clock && weather.forecastError == nil && !weather.forecastIsStale,
              "Successful retry must publish a timestamp and clear the error")
    clock = clock.addingTimeInterval(31 * 60)
    try check(weather.forecastIsStale, "Old data must be marked stale even before a retry")
    forecast = nil
    weather.refresh()
    try await wait { !weather.refreshing }
    try check(weather.temp == 12 && weather.forecastError != nil && weather.forecastIsStale,
              "Failed refresh must retain useful data with a stale state")
    forecast = (15, "0", nil, 6, 17, false)
    weather.refresh()
    try await wait { !weather.refreshing }
    try check(weather.isDay == false && weather.symbol == "moon.stars.fill", "night forecasts use the moon")
    let expected: [(String, Int, WeatherPhenomenon)] = [("48", -3, .fog), ("53", 4, .drizzle),
        ("66", -1, .freezingRain), ("73", 0, .wetSnow), ("75", -5, .snow), ("95", 17, .thunder)]
    for (code, temperature, scene) in expected {
        try check(WeatherPhenomenon.current(condition: code, isDay: true, temperature: temperature) == scene,
                  "forecast code selects the matching animation layers")
    }
    let sceneDuration = AnimatedWeatherIcon.sceneDuration
    try check(AnimatedWeatherIcon.sceneProgress(elapsed: -1) == 0
              && AnimatedWeatherIcon.sceneProgress(elapsed: sceneDuration / 2) == 0.5
              && AnimatedWeatherIcon.sceneProgress(elapsed: sceneDuration + 1) == 1
              && AnimatedWeatherIcon.replayInterval >= sceneDuration,
              "a weather scene plays once, clamps at both ends and cannot be restarted mid-scene")
    for (phenomenon, frozen) in [(WeatherPhenomenon.rain, false), (.snow, true)] {
        for index in 0..<3 {
            let idle = WeatherIconFrame(phenomenon: phenomenon).precipitationMotion(at: index, frozen: frozen)
            for phase in [0.0, 1.0] {
                let edge = WeatherIconFrame(phenomenon: phenomenon, scene: phase).precipitationMotion(at: index, frozen: frozen)
                try check(edge == idle, "precipitation starts and ends at the resting pose")
            }
        }
    }
    let fading = WeatherIconFrame(phenomenon: .rain, scene: 0.379).precipitationMotion(at: 1, frozen: false)
    let reset = WeatherIconFrame(phenomenon: .rain, scene: 0.381).precipitationMotion(at: 1, frozen: false)
    try check(fading.progress == 1 && reset.progress == 0 && fading.opacity < 0.001 && reset.opacity < 0.001,
              "a drop is invisible as it moves back to the top")
    try check(weather.temp == 15 && !weather.forecastIsStale && weather.forecastError == nil,
              "Successful later refresh must restore fresh state")
    weather.search("Unknown city")
    try await wait { !weather.searching }
    try check(weather.didSearch && weather.geoResults.isEmpty && weather.searchError == nil,
              "No results is a successful empty search, not a network error")
    locationResult = .failure
    weather.search("Another city")
    try await wait { !weather.searching }
    try check(weather.didSearch && weather.searchError != nil && weather.geoResults.isEmpty,
              "Network search failure must be distinct from no results")
    locationResult = .success([GeoResult(city: "Found", title: "Found", lat: 2, lon: 3)])
    weather.search("Found")
    try await wait { !weather.searching }
    try check(weather.geoResults.count == 1 && weather.searchError == nil,
              "Search retry must clear an old error")
    weather.stop()
    try check(weather.temp == nil && weather.lastUpdated == nil && weather.forecastError == nil && weather.searchError == nil,
              "Stopping weather must clear previous results and errors")

    defaults.set("Legacy city", forKey: Prefs.weatherCity)
    defaults.removeObject(forKey: Prefs.weatherTitle)
    defaults.register(defaults: [Prefs.weatherTitle: ""])
    weather.start()
    try await wait { !weather.loading }
    try check(weather.city == "Legacy city" && weather.temp == 15,
              "An empty registered location title overwrote an older saved city with a time-zone guess")
    weather.refresh()
    try await wait { !weather.refreshing }
    try check(weather.city == "Legacy city" && weather.temp == 15,
              "Refreshing an older saved city discarded its name")
    weather.stop()

    let previousLanguage = Lang.modeForTests
    defer { Lang.modeForTests = previousLanguage }
    Lang.modeForTests = "en"
    let english = CalendarMonth(containing: clock)
    try check(english.calendar.firstWeekday == Calendar.current.firstWeekday
              && english.calendar.timeZone == Calendar.current.timeZone,
              "Language must not change the user's first weekday or time zone")
    try check(english.weekdays.contains("Mon"), "Calendar weekday labels must follow selected English")
    Lang.modeForTests = "ru"
    let russianWeekdays = CalendarMonth(containing: clock).weekdays
    try check(russianWeekdays.map { $0.lowercased(with: Lang.locale) }.contains("пн"),
              "Calendar weekday labels must follow selected Russian: \(russianWeekdays)")

    // Compact strip wording must not erase freezing precipitation or hail, and
    // the detailed captions used by Settings/help remain available unchanged.
    for language in ["ru", "en"] {
        Lang.modeForTests = language
        let compact = language == "ru" ? ["1": "Почти ясно", "2": "Облачно"]
                                        : ["1": "Mostly clear", "2": "Partly cloudy"]
        for (code, expected) in compact {
            try check(WeatherStyle.compactCaption(condition: code) == expected,
                      "Compact weather caption is incorrect for \(language)/\(code)")
        }
        for code in ["0", "3", "45", "48", "56", "57", "66", "67", "75", "95", "96", "99", "", "invalid", "999"] {
            try check(WeatherStyle.compactCaption(condition: code) == WeatherStyle.caption(condition: code),
                      "Compact wording lost detailed weather meaning for \(language)/\(code)")
        }
        if language == "ru" {
            try check(WeatherStyle.caption(condition: "1") == "Преимущественно ясно"
                      && WeatherStyle.caption(condition: "2") == "Переменная облачность",
                      "Compact labels must not replace the full captions in Settings and help")
        }
    }
    Lang.modeForTests = "ru"

    // Optional Home rows must reserve exactly the space the shared view renders.
    // This catches the former 40 pt reservation for a 28 pt meeting and prevents
    // a weather preference from changing unrelated Files/compose geometry.
    for weatherVisible in [false, true] {
        for meetingVisible in [false, true] {
            let frames = AuditHomeFrames()
            let home = HomePanelContent(showsWeather: weatherVisible, showsMeeting: meetingVisible,
                                        music: Color.clear.auditHomeFrame("music"),
                                        weather: Color.clear.auditHomeFrame("weather"),
                                        meeting: Color.clear.auditHomeFrame("meeting"))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: PanelLayout.mediaWidth - 2 * PanelLayout.horizontalInset)
                .onPreferenceChange(AuditHomeFramesKey.self) { frames.values = $0 }
            let host = NSHostingView(rootView: home)
            let actual = host.fittingSize.height
            let reserved = PanelLayout.contentHeight(tab: .home, weather: weatherVisible, meeting: meetingVisible)
                - PanelLayout.topInset - PanelLayout.bottomInset
            try check(abs(actual - reserved) < 0.5,
                      "Home row geometry differs from reserved space: weather=\(weatherVisible), meeting=\(meetingVisible), actual=\(actual), reserved=\(reserved)")
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000,
                width: PanelLayout.mediaWidth - 2 * PanelLayout.horizontalInset, height: actual),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            for _ in 0..<20 where frames.values.count < 1 + (weatherVisible ? 1 : 0) + (meetingVisible ? 1 : 0) {
                try await Task.sleep(nanoseconds: 5_000_000)
                host.layoutSubtreeIfNeeded()
            }
            guard let music = frames.values["music"] else { throw AuditUXFailure(message: "Music geometry was not captured") }
            if weatherVisible {
                guard let weather = frames.values["weather"] else { throw AuditUXFailure(message: "Weather geometry was not captured") }
                try check(weather.maxY < music.minY,
                          "Weather must appear above music immediately under navigation, not below the player")
            } else {
                try check(frames.values["weather"] == nil, "Disabled weather must not leave a hidden row")
            }
            if meetingVisible {
                guard let meeting = frames.values["meeting"] else { throw AuditUXFailure(message: "Meeting geometry was not captured") }
                try check(music.maxY < meeting.minY, "Meeting context must remain below the music player")
            }
            try check(PanelLayout.contentHeight(tab: .shelf, weather: weatherVisible, meeting: meetingVisible)
                      == PanelLayout.contentHeight(tab: .shelf, weather: false, meeting: false),
                      "Weather or meetings must not enlarge the Files tab")
            try check(PanelLayout.contentHeight(tab: .home, weather: weatherVisible, meeting: meetingVisible, composing: true)
                      == PanelLayout.contentHeight(tab: .shelf, weather: false, meeting: false, composing: true),
                      "Compose geometry must be independent of the underlying tab and optional rows")
        }
    }
    let homeWidth = PanelLayout.expandedWidth(tab: .home, notchWidth: 185)
    let dataWidth = PanelLayout.expandedWidth(tab: .calendar, notchWidth: 185)
    try check(homeWidth < dataWidth, "Music Home must retain a compact width compared with data panes")
    for notchWidth: CGFloat in [0, 185, 400] {
        for tab: PanelTab in [.home, .shelf, .monitor, .calendar, .notes, .quick] {
            try check(PanelLayout.expandedWidth(tab: tab, notchWidth: notchWidth) >= notchWidth + 380,
                      "Expanded panels must leave the minimum control wings beside the physical notch")
        }
        try check(PanelLayout.expandedWidth(tab: .home, notchWidth: notchWidth, composing: true)
                  == PanelLayout.expandedWidth(tab: .shelf, notchWidth: notchWidth),
                  "File composition must use the data-pane width even when opened from compact Music Home")
    }

    let navigationSuite = TestSettings.suite("Kladovka.NavigationAudit." + UUID().uuidString)
    let navigationDefaults = UserDefaults(suiteName: navigationSuite)!
    defer { navigationDefaults.removePersistentDomain(forName: navigationSuite) }
    navigationDefaults.set(["home", "shelf", "monitor", "calendar", "quick"], forKey: "panelNavigation.tabs.v1")
    try check(PanelNavigationPreferences(defaults: navigationDefaults).tabs == [.home, .shelf, .monitor, .calendar, .notes, .quick],
              "Notes must appear next to the calendar in an order saved before the update")
    navigationDefaults.set(["calendar", "calendar", "mail", "unknown", "home"], forKey: "panelNavigation.tabs.v1")
    navigationDefaults.set(["timer", "home", "timer", "awake"], forKey: "panelNavigation.actions.v1")
    navigationDefaults.set(["home", "unknown", "calendar", "timer"], forKey: "panelNavigation.hidden.v1")
    let navigation = PanelNavigationPreferences(defaults: navigationDefaults)
    try check(navigation.tabs == [.calendar, .notes, .quick, .home, .shelf, .monitor]
              && navigation.actions == [.timer, .awake, .mail],
              "Saved panel order must reject unknown/duplicate/wrong-group entries and restore missing items")
    try check(navigation.hidden == [.calendar, .timer], "Home must remain visible even with corrupt saved visibility")
    navigation.move(.mail, to: .home)
    try check(navigation.tabs == [.calendar, .notes, .quick, .home, .shelf, .monitor]
              && navigation.actions == [.timer, .awake, .mail], "Items must not move between navigation and utility groups")
    navigation.move(.calendar, to: .monitor)
    navigation.move(.mail, to: .timer)
    navigation.setVisible(false, item: .home)
    navigation.setVisible(false, item: .awake)
    let reloadedNavigation = PanelNavigationPreferences(defaults: navigationDefaults)
    try check(reloadedNavigation.tabs == [.notes, .quick, .home, .shelf, .monitor, .calendar]
              && reloadedNavigation.actions == [.mail, .timer, .awake]
              && reloadedNavigation.hidden == [.calendar, .timer, .awake],
              "Reorder and visibility changes must persist without hiding Home")
    reloadedNavigation.reset()
    let resetNavigation = PanelNavigationPreferences(defaults: navigationDefaults)
    try check(resetNavigation.tabs == PanelNavigationPreferences.defaultTabs
              && resetNavigation.actions == PanelNavigationPreferences.defaultActions && resetNavigation.hidden.isEmpty,
              "Reset must restore and persist default order and visibility")

    // A recreated System view may overlap a detached sample from its predecessor.
    // Exercise the shared production counters from independent worker tasks.
    let samples = await withTaskGroup(of: SystemSnapshot?.self) { group in
        for _ in 0..<8 { group.addTask { SystemStats.sample() } }
        var results: [SystemSnapshot] = []
        for await result in group { if let result { results.append(result) } }
        return results
    }
    try check(samples.count == 8, "Concurrent production system sampling failed")
    for sample in samples {
        try check(sample.cpu.isFinite && (0...100).contains(sample.cpu)
                  && sample.memTotal > 0 && sample.memUsed <= sample.memTotal,
                  "Concurrent sampling produced an invalid CPU or memory snapshot")
        try check(sample.apps.flatMap(\.processes).allSatisfy { $0.cpu.isFinite && $0.cpu >= 0 },
                  "Concurrent process counters produced invalid CPU usage")
    }
}
