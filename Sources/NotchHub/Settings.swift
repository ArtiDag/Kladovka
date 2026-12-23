import SwiftUI
import ServiceManagement
import ApplicationServices

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: SettingsSection.general.preferredHeight),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = tr("Настройки Кладовки", "Kladovka Settings")
            w.toolbarStyle = .unified
            w.titlebarAppearsTransparent = true
            // Настройки всегда тёмные, как сама челка: графит вместо системного серого.
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = SettingsDesign.windowNSColor
            w.contentMinSize = NSSize(width: 520, height: 340)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: model))
            w.center()
            window = w
        }
        window?.title = tr("Настройки Кладовки", "Kladovka Settings")
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }


}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, activities, mail
    case music, calendar, recording, widgets, timer, lockScreen, files, notifications
    static let rootTabs: [Self] = [.general, .activities, .mail, .widgets]
    static let features: [Self] = [.music, .calendar, .recording, .widgets, .timer, .lockScreen, .files, .notifications]
    var id: Self { self }
    var isLeaf: Bool { !Self.rootTabs.contains(self) }
    var root: Self {
        switch self {
        case .appearance, .lockScreen, .files: return .general
        case .music, .calendar, .recording, .timer, .notifications: return .activities
        default: return self
        }
    }
    var title: String {
        switch self {
        case .general: return tr("Общее", "General")
        case .appearance: return tr("Панель", "Panel")
        case .activities: return tr("Функции", "Features")
        case .mail: return tr("Почта", "Mail")
        case .music: return tr("Музыка", "Music")
        case .calendar: return tr("Календарь и встречи", "Calendar and meetings")
        case .recording: return tr("Запись экрана", "Screen recording")
        case .widgets: return tr("Виджеты", "Widgets")
        case .timer: return tr("Таймер", "Timer")
        case .lockScreen: return tr("Экран блокировки", "Lock screen")
        case .files: return tr("Файлы", "Files")
        case .notifications: return tr("Уведомления", "Notifications")
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "rectangle.topthird.inset.filled"
        case .activities: return "square.grid.2x2"
        case .mail: return "envelope"
        case .music: return "music.note"
        case .calendar: return "calendar"
        case .recording: return "record.circle"
        case .widgets: return "cloud.sun"
        case .timer: return "timer"
        case .lockScreen: return "lock"
        case .files: return "doc.on.doc"
        case .notifications: return "bell"
        }
    }
    var subtitle: String { "" }
    var preferredHeight: CGFloat { 520 }

}

/// Original four direct settings pages, with one scroll container per page.
/// No services are needed to render this shell in visual checks.
struct SettingsShell<Content: View>: View {
    @Binding var selection: SettingsSection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let content: (SettingsSection) -> Content

    init(selection: Binding<SettingsSection>, @ViewBuilder content: @escaping (SettingsSection) -> Content) {
        _selection = selection
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(tr("Раздел настроек", "Settings section"), selection: Binding(get: { selection.root }, set: { selection = $0 })) {
                ForEach(SettingsSection.rootTabs) { tab in Text(tab.title).tag(tab) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .font(SettingsDesign.body).controlSize(.regular)
            .padding(.horizontal, SettingsDesign.pageInset).padding(.vertical, 12)
            Rectangle().fill(SettingsDesign.dividerColor).frame(height: 1)
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        content(selection)
                            .frame(width: max(0, viewport.size.width - SettingsDesign.pageInset * 2), alignment: .topLeading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, SettingsDesign.pageInset).padding(.top, 16).padding(.bottom, 20)
                            .environment(\.settingsEmbedded, true)
                    }
                    .id(selection.root)
                    .onPreferenceChange(SettingsScrollTargetKey.self) { target in
                        guard let target else { return }
                        DispatchQueue.main.async {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(target, anchor: .top) }
                        }
                    }
                }
            }



        }
        .font(.system(size: 13))
        .background(SettingsDesign.windowColor)
        .frame(minWidth: 520, minHeight: 340)
        .overlayScrollbars()
    }
}

private struct SettingsScrollTargetKey: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) { value = nextValue() ?? value }
}

private struct SettingsEmbeddedKey: EnvironmentKey {
    static let defaultValue = false
}
private extension EnvironmentValues {
    var settingsEmbedded: Bool {
        get { self[SettingsEmbeddedKey.self] }
        set { self[SettingsEmbeddedKey.self] = newValue }
    }
}

/// Keep the native switch and its accessibility label while aligning every
/// control to the trailing edge of the available settings row.
private struct SettingsToggleRowStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch)
                .tint(SettingsDesign.accent)
                .fixedSize()
        }
        .frame(minHeight: 26)
    }
}

/// Controls can be embedded in a direct page without adding another scroller.
struct CompactSettingsForm<Content: View>: View {
    let content: Content
    @Environment(\.settingsEmbedded) private var embedded
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .toggleStyle(SettingsToggleRowStyle()).controlSize(.small)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
    var body: some View {
        Group {
            if embedded { controls }
            else {
                ScrollView {
                    controls.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 18)
                }.overlayScrollbars()
            }
        }
    }
}

/// Root settings use the full row width, with controls at a consistent trailing edge.
struct SettingsControlRow<Control: View>: View {
    let title: String
    var divider = true
    let control: Control
    init(_ title: String, divider: Bool = true, @ViewBuilder control: () -> Control) {
        self.title = title; self.divider = divider; self.control = control()
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(title).font(.system(size: 13)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                control.fixedSize(horizontal: true, vertical: false)
            }
            .frame(minHeight: 40)
            if divider { Rectangle().fill(SettingsDesign.dividerColor).frame(height: 1) }
        }
    }
}

private struct SettingsControlList<Content: View>: View {
    let content: Content
    @Environment(\.settingsEmbedded) private var embedded
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .toggleStyle(.switch).controlSize(.small)
            .tint(SettingsDesign.accent)
    }
    var body: some View {
        Group {
            if embedded { controls }
            else {
                ScrollView {
                    controls.padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 16)
                }.overlayScrollbars()
            }
        }
    }
}

private struct SettingsPageSection<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content
        }
    }
}

struct GeneralSettingsPage: View {
    var previewLockScreen: () -> Void = {}
    var lockScreenError: String?
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            GeneralSettings()
            LockScreenSettings(preview: previewLockScreen, error: lockScreenError)
            FileSettings()
        }
    }
}

struct NotchSettingsPage<Music: View, Recording: View, CalendarContent: View, Notifications: View>: View {
    let music: Music
    let recording: Recording
    let calendar: CalendarContent
    let notifications: Notifications
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            music
            recording
            calendar
            notifications
            QuickInputSettings()
            TimerSettings()
        }
    }
}

private struct SettingsRowLabel: View {
    let title: String
    var caption: String?
    var captionColor: Color = SettingsDesign.helpColor
    var alignmentID: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(SettingsDesign.body).foregroundStyle(.primary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .recordSettingsAlignment(.rowTitle, id: alignmentID ?? title)
            if let caption {
                Text(caption).font(SettingsDesign.help).foregroundStyle(captionColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .recordSettingsAlignment(.caption, id: alignmentID ?? title)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

struct FunctionsSettingsContent: View {
    var statuses: [SettingsSection: String] = [:]
    var warnings: Set<SettingsSection> = []
    var open: (SettingsSection) -> Void = { _ in }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(SettingsSection.features) { feature in
                    Button { open(feature) } label: {
                        HStack(spacing: 12) {
                            Text(feature.title).foregroundStyle(.primary)
                            Spacer(minLength: 12)
                            if let status = statuses[feature] {
                                Text(status).font(.system(size: 11))
                                    .foregroundStyle(warnings.contains(feature) ? Color.orange : Color.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(feature.title + (statuses[feature].map { ", " + $0 } ?? ""))
                    if feature != SettingsSection.features.last { Rectangle().fill(SettingsDesign.dividerColor).frame(height: 1) }
                }
            }
            .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 18)
        }
        .overlayScrollbars()
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @AppStorage(Prefs.language) private var language = "auto"
    @StateObject private var section = Box(SettingsSection.general)
    @StateObject private var mailEntry = MailEntryDraft()

    var body: some View {
        SettingsShell(selection: $section.value) { selected in
            Group {
                switch selected {
                case .general: GeneralSettingsPage(previewLockScreen: { model.onPreviewLockScreen?() }, lockScreenError: model.lockScreenError)
                case .appearance: AppearanceSettings()
                case .activities:
                    NotchSettingsPage(music: MusicSettings(media: model.media),
                                      recording: SystemRecordingSettings(service: model.recording),
                                      calendar: CalendarSettings(model: model, calendar: model.calendar),
                                      notifications: NotificationSettings(model: model))
                case .music: MusicSettings(media: model.media)
                case .calendar: CalendarSettings(model: model, calendar: model.calendar)
                case .recording: SystemRecordingSettings(service: model.recording)
                case .notifications: NotificationSettings(model: model)
                case .timer: TimerSettings()
                case .lockScreen: LockScreenSettings(preview: { model.onPreviewLockScreen?() }, error: model.lockScreenError)
                case .mail: MailSettings(mail: model.mail, cache: model.mailCache, draft: mailEntry)
                case .widgets: WidgetsSettings(model: model)
                case .files: FileSettings()
                }
            }
            .id(language)
        }
    }


}

// MARK: - Виджеты

struct WidgetsSettingsSnapshot {
    var city = ""
    var searching = false
    var didSearch = false
    var geoResults: [GeoResult] = []
    var searchError: String?
    var temp: Int?
    var caption = ""
    var lastUpdated: Date?
    var forecastIsStale = false
    var forecastError: String?
    var refreshing = false
}

struct WidgetsSettingsContent: View {
    @Binding var weatherOn: Bool
    @Binding var atmosphere: String
    @Binding var query: String
    var weather = WidgetsSettingsSnapshot()
    var search: () -> Void = {}
    var pick: (GeoResult) -> Void = { _ in }
    var refresh: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            SettingsDesignSection(tr("Погода", "Weather")) {
                SettingsDesignRow(tr("Показывать погоду", "Show weather"),
                                  caption: tr("В раскрытой чёлке", "In the expanded notch"), divider: weatherOn) {
                    Toggle(tr("Показывать погоду в чёлке", "Show weather in the notch"), isOn: $weatherOn).labelsHidden()
                }
                if weatherOn {
                    if let temperature = weather.temp {
                        SettingsDesignRow(tr("Сейчас", "Now"), caption: weather.caption) {
                            Text("\(temperature)°").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary).monospacedDigit()
                        }
                    }
                    SettingsDesignContentRow(minHeight: 52, alignmentID: "weather.forecast") {
                        SettingsRowLabel(title: tr("Прогноз", "Forecast"), caption: forecastStatus,
                                         captionColor: weather.forecastError != nil || weather.forecastIsStale ? .orange : SettingsDesign.helpColor,
                                         alignmentID: "weather.forecast")
                    } control: {
                        Button(weather.refreshing ? tr("Обновляю…", "Updating…") : tr("Обновить", "Refresh"), action: refresh)
                            .disabled(weather.refreshing || weather.city.isEmpty)
                    }
                    SettingsDesignDisclosure(tr("Источник данных", "Data source"), status: "Open-Meteo", divider: false) {
                        Text(tr("Город определяется по часовому поясу, без геолокации. Измени его поиском ниже, если он выбран неточно.",
                                "The city is inferred from the time zone without location access. Use the search below if it was not selected correctly."))
                    }
                }
            }
            if weatherOn {
                SettingsDesignSection(tr("Город", "City")) {
                    SettingsDesignRow(tr("Выбранный город", "Selected city")) {
                        Text(weather.city.isEmpty ? tr("Не выбран", "Not selected") : weather.city)
                            .font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                            .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.trailing)
                            .frame(maxWidth: SettingsDesign.controlColumnWidth, alignment: .trailing).help(weather.city)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(tr("Найти город", "Find a city")).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                            .recordSettingsAlignment(.rowTitle, id: "weather.search.label")
                        HStack(spacing: 8) {
                            TextField(tr("Название города", "City name"), text: $query)
                                .accessibilityLabel(tr("Название города", "City name"))
                                .frame(minWidth: 0, maxWidth: .infinity).onSubmit(search)
                            Button(tr("Найти", "Find"), action: search)
                                .disabled(query.trimmed.isEmpty || weather.searching)
                        }
                        if weather.searching {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(tr("Ищу города…", "Searching cities…")).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                            }
                        } else if let error = weather.searchError {
                            Text(error).font(SettingsDesign.help).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if weather.didSearch && weather.geoResults.isEmpty {
                            Text(tr("Город не найден. Уточни название.", "No cities found. Try a more specific name."))
                                .font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                        }
                    }
                    .padding(.vertical, 10)
                    ForEach(weather.geoResults) { result in
                        Button { pick(result) } label: {
                            SettingsDesignContentRow(divider: true, minHeight: 40, controlWidth: nil, alignmentID: "weather.result." + result.id.uuidString) {
                                Text(result.title).font(SettingsDesign.body).foregroundStyle(.primary)
                                    .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                    .recordSettingsAlignment(.rowTitle, id: "weather.result." + result.id.uuidString)
                            } control: {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(SettingsDesign.helpColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(result.title)
                    }
                }
            }
            SettingsDesignSection(tr("Атмосфера", "Atmosphere")) {
                SettingsDesignRow(tr("Эффект", "Effect"),
                                  caption: tr("Оттенок и короткая сцена в строке погоды", "Tint and a short scene in the weather row"), divider: false) {
                    Picker(tr("Режим атмосферы", "Atmosphere mode"), selection: $atmosphere) {
                        ForEach(Atmosphere.allCases, id: \.self) { mode in Text(mode.title).tag(mode.rawValue) }
                    }
                    .labelsHidden().fixedSize().frame(width: SettingsDesign.controlColumnWidth, alignment: .trailing)
                }
                SettingsDesignDisclosure(tr("Режим «По погоде»", "Follow weather mode"), divider: false) {
                    Text(tr("«По погоде» берёт текущую погоду. Иконка в покое статична и коротко оживает при открытии панели и при наведении на строку погоды. При уменьшении движения анимации нет.",
                            "Follow weather uses current conditions. The icon stays still and plays a short scene when the panel opens or you hover the weather row. With Reduce Motion, there is no animation."))
                }
            }
        }
    }
    private var forecastStatus: String {
        var parts: [String] = []
        if let date = weather.lastUpdated { parts.append(tr("Обновлено в ", "Updated at ") + Fmt.time(date)) }
        if weather.forecastIsStale { parts.append(tr("данные устарели", "outdated")) }
        if let error = weather.forecastError { parts.append(error) }
        if parts.isEmpty { return weather.refreshing ? tr("Загружаю прогноз…", "Loading forecast…") : tr("Прогноз ещё не загружен", "Forecast not loaded yet") }
        return parts.joined(separator: " · ")
    }

}

struct WidgetsSettings: View {
    let model: AppModel
    @ObservedObject var weather: WeatherService
    @AppStorage(Prefs.weatherEnabled) private var weatherOn = false
    @AppStorage(Prefs.atmosphere) private var atmosphere = "auto"
    @StateObject private var query = Box("")

    init(model: AppModel) {
        self.model = model
        _weather = ObservedObject(wrappedValue: model.weather)
    }
    var body: some View {
        WidgetsSettingsContent(weatherOn: Binding(get: { weatherOn }, set: { on in
            weatherOn = on
            if on { weather.start() } else { weather.stop() }
        }), atmosphere: $atmosphere, query: $query.value,
        weather: WidgetsSettingsSnapshot(city: weather.city, searching: weather.searching, didSearch: weather.didSearch,
                                         geoResults: weather.geoResults, searchError: weather.searchError, temp: weather.temp,
                                         caption: weather.caption, lastUpdated: weather.lastUpdated,
                                         forecastIsStale: weather.forecastIsStale, forecastError: weather.forecastError,
                                         refreshing: weather.refreshing),
        search: { weather.search(query.value) }, pick: { weather.pick($0) }, refresh: { weather.refresh() })
    }
}

// MARK: - Общее

struct GeneralSettings: View {
    @AppStorage(Prefs.expandOnHover) private var hover = true
    @AppStorage(Prefs.language) private var language = "auto"
    @AppStorage(Prefs.showMenuBarIcon) private var menuIcon = true
    @AppStorage(Prefs.notifySound) private var sound = true
    @AppStorage(Prefs.panelOpacity) private var opacity = 1.0
    @AppStorage(Prefs.stayAwakeAtLaunch) private var stayAwakeAtLaunch = false
    @StateObject private var login = Box(SMAppService.mainApp.status)
    @StateObject private var loginError = Box<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            SettingsDesignSection(tr("Приложение", "Application")) {
                SettingsDesignRow(tr("Открывать при входе в систему", "Open at login")) {
                    Toggle(tr("Открывать при входе в систему", "Open at login"),
                           isOn: Binding(get: { login.value == .enabled || login.value == .requiresApproval }, set: setLogin)).labelsHidden()
                }
                if login.value == .requiresApproval {
                    HStack(spacing: 10) {
                        Text(tr("Подтверди запуск в «Объектах входа».", "Confirm startup in Login Items."))
                            .font(SettingsDesign.help).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(tr("Открыть…", "Open…")) { SMAppService.openSystemSettingsLoginItems() }
                    }.padding(.vertical, 10)
                }
                if let error = loginError.value {
                    Text(error).font(SettingsDesign.help).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
                }
                SettingsDesignRow(tr("Экран не гаснет", "Keep display on"),
                                  caption: tr("Пока Кладовка запущена, Mac не выключает дисплей", "While Kladovka is running, your Mac keeps the display on")) {
                    Toggle(tr("Экран не гаснет", "Keep display on"),
                           isOn: Binding(get: { stayAwakeAtLaunch }, set: setStayAwakeAtLogin)).labelsHidden()
                }
                SettingsDesignRow(tr("Язык", "Language")) {
                    Picker(tr("Язык", "Language"), selection: $language) {
                        Text(tr("Как в системе", "System default")).tag("auto")
                        Text("Русский").tag("ru")
                        Text("English").tag("en")
                    }.labelsHidden().fixedSize().frame(width: 150, alignment: .trailing)
                }
                SettingsDesignRow(tr("Звук уведомлений", "Notification sounds")) {
                    Toggle(tr("Звук уведомлений", "Notification sounds"), isOn: $sound).labelsHidden()
                }
                SettingsDesignRow(tr("Иконка в строке меню", "Menu bar icon")) {
                    Toggle(tr("Иконка в строке меню", "Menu bar icon"), isOn: $menuIcon).labelsHidden()
                }
                UpdateSettings()
                SettingsDesignRow(tr("Горячая клавиша", "Keyboard shortcut"), divider: false, complex: true) { HotkeySettings() }
            }
            SettingsDesignSection(tr("Панель", "Panel")) {
                SettingsDesignRow(tr("Раскрывать при наведении", "Expand on hover")) {
                    Toggle(tr("Раскрывать при наведении", "Expand on hover"), isOn: $hover).labelsHidden()
                }
                SettingsDesignRow(tr("Расположение иконок", "Icon layout")) {
                    Button(tr("Настроить…", "Customize…")) { PanelCustomizationWindow.shared.show() }
                }
                SettingsDesignRow(tr("Прозрачность", "Transparency"), divider: false) {
                    HStack(spacing: 8) {
                        Slider(value: Binding(get: { 1 - opacity }, set: { opacity = 1 - $0 }), in: 0...0.7)
                            .frame(width: 140)
                            .accessibilityLabel(tr("Прозрачность чёлки", "Notch transparency"))
                        Text("\(Int(((1 - opacity) * 100).rounded())) %")
                            .font(SettingsDesign.body).monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                    .help(tr("0 % — чёрный, без прозрачности", "0% is black, no transparency"))
                }
            }
        }
        .onAppear { login.value = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.value = SMAppService.mainApp.status
        }
    }

    private func setStayAwakeAtLogin(_ on: Bool) {
        guard on else { stayAwakeAtLaunch = false; return }
        login.value = SMAppService.mainApp.status
        if login.value != .enabled && login.value != .requiresApproval { setLogin(true) }
        stayAwakeAtLaunch = login.value == .enabled || login.value == .requiresApproval
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else {
                try SMAppService.mainApp.unregister()
                stayAwakeAtLaunch = false
            }
            loginError.value = nil
        } catch {
            loginError.value = tr("Не получилось: \(error.localizedDescription). Перенеси Кладовку в «Программы» и попробуй снова.",
                                  "Failed: \(error.localizedDescription). Move Kladovka to Applications and try again.")
        }
        login.value = SMAppService.mainApp.status
    }
}

struct AppearanceSettings: View {
    var showsHover = true
    @AppStorage(Prefs.expandOnHover) private var hover = true
    @AppStorage(Prefs.panelOpacity) private var opacity = 1.0

    var body: some View {
        SettingsControlList {
            if showsHover {
            SettingsControlRow(tr("Раскрывать при наведении", "Expand on hover")) {
                Toggle(tr("Раскрывать при наведении", "Expand on hover"), isOn: $hover).labelsHidden()
            }
            }
            SettingsControlRow(tr("Расположение иконок", "Icon layout")) {
                Button(tr("Настроить…", "Customize…")) { PanelCustomizationWindow.shared.show() }
            }
            SettingsControlRow(tr("Прозрачность", "Transparency"), divider: false) {
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { 1 - opacity }, set: { opacity = 1 - $0 }), in: 0...0.7)
                        .frame(width: 170)
                        .accessibilityLabel(tr("Прозрачность чёлки", "Notch transparency"))
                    Text("\(Int(((1 - opacity) * 100).rounded())) %")
                        .monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                .help(tr("0 % — чёрный, без прозрачности", "0% is black, no transparency"))
            }
        }
    }

}

struct LockScreenSettings: View {
    var preview: () -> Void = {}
    var error: String?
    @AppStorage(Prefs.lockScreenEnabled) private var enabled = true
    @AppStorage(Prefs.lockScreenPlayer) private var player = true
    @AppStorage(Prefs.lockScreenTimer) private var timer = true
    @AppStorage(Prefs.lockScreenAlerts) private var alerts = true
    @AppStorage(Prefs.lockScreenAlertText) private var alertText = true

    var body: some View {
        SettingsDesignSection(tr("Экран блокировки", "Lock screen")) {
            SettingsDesignRow(tr("Показывать карточки", "Show cards"),
                              caption: tr("Напоминания, музыка, таймер и «Не выключать экран»", "Reminders, music, timer, and Keep Display Awake")) {
                Toggle(tr("Показывать карточки", "Show cards"), isOn: $enabled).labelsHidden()
            }
            if enabled {
                SettingsDesignRow(tr("Напоминания и встречи", "Reminders and meetings")) {
                    Toggle(tr("Напоминания и встречи", "Reminders and meetings"), isOn: $alerts).labelsHidden()
                }
                if alerts {
                    SettingsDesignRow(tr("Показывать их текст", "Show their text"), caption: tr("Без входа его увидит любой, кто рядом", "Anyone nearby can read it without unlocking")) {
                        Toggle(tr("Показывать их текст", "Show their text"), isOn: $alertText).labelsHidden()
                    }
                }
                SettingsDesignRow(tr("Плеер", "Music player")) {
                    Toggle(tr("Плеер", "Music player"), isOn: $player).labelsHidden()
                }
                SettingsDesignRow(tr("Таймер", "Timer")) {
                    Toggle(tr("Таймер", "Timer"), isOn: $timer).labelsHidden()
                }
            }
            SettingsDesignRow(tr("Предпросмотр", "Preview"), divider: enabled && error != nil) {
                Button(tr("Показать", "Show"), action: preview)
            }
            if enabled, let error {
                Text(error).font(SettingsDesign.help).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
            }
        }
    }

}

struct FileSettings: View {
    @AppStorage(Prefs.converterWheel) private var wheel = true
    @AppStorage(Prefs.wheelHints) private var hints = true
    @StateObject private var shortcuts = Box(WheelShortcuts.load())
    @AppStorage(Prefs.screenshotsOnShelf) private var screenshots = true
    @AppStorage(Prefs.screenshotsCopied) private var copied = true
    @StateObject private var immediateSave = Box(ScreenshotSystemPreferences.savesImmediately)

    var body: some View {
        SettingsDesignSection(tr("Файлы", "Files")) {
            SettingsDesignRow(tr("Скриншоты на полку", "Screenshots on shelf"),
                              caption: tr("Показывать карточку после снимка и добавлять сохранённый файл на полку",
                                          "Show a card after capture and add the saved file to the shelf")) {
                Toggle(tr("Скриншоты на полку", "Screenshots on shelf"), isOn: $screenshots).labelsHidden()
            }
            SettingsDesignRow(tr("Копировать скриншоты", "Copy screenshots"),
                              caption: immediateSave.value
                                ? tr("Снимок сразу можно вставить через ⌘V. Файл тоже сохраняется", "Paste a capture right away with ⌘V. The file is saved too")
                                : tr("Вставить через ⌘V можно, когда исчезнет миниатюра в углу экрана. Чтобы сразу — включи «Сохранять снимки сразу»",
                                     "Paste with ⌘V once the thumbnail in the corner disappears. To paste right away, turn on “Save screenshots immediately”")) {
                Toggle(tr("Копировать скриншоты", "Copy screenshots"), isOn: $copied).labelsHidden()
            }
            if screenshots || copied {
                SettingsDesignRow(tr("Сохранять снимки сразу", "Save screenshots immediately"),
                                  caption: tr("Выключает плавающую миниатюру macOS для снимков и записей",
                                              "Turns off the macOS floating thumbnail for screenshots and recordings")) {
                    Toggle(tr("Сохранять снимки сразу", "Save screenshots immediately"), isOn: Binding(
                        get: { immediateSave.value },
                        set: {
                            if !ScreenshotSystemPreferences.setSavesImmediately($0) { NSSound.beep() }
                            immediateSave.value = ScreenshotSystemPreferences.savesImmediately
                        }
                    )).labelsHidden()
                }
            }
            SettingsDesignRow(tr("Колесо форматов", "Format wheel"),
                              caption: tr("При перетаскивании удерживай \(shortcuts.value.formats.label)", "Hold \(shortcuts.value.formats.label) while dragging a file")) {
                Toggle(tr("Колесо форматов", "Format wheel"), isOn: $wheel).labelsHidden()
            }
            if wheel {
                ForEach(ConvertMode.allCases, id: \.self) { mode in
                    SettingsDesignRow(tr("Клавиши: \(mode.title.lowercased())", "Keys: \(mode.title.lowercased())")) {
                        Picker(mode.title, selection: Binding(
                            get: { shortcuts.value[mode] },
                            set: { shortcuts.value = shortcuts.value.assigning($0, to: mode); shortcuts.value.save() }
                        )) {
                            ForEach(WheelKeys.allCases) { Text($0.label).tag($0) }
                        }.labelsHidden().fixedSize().frame(width: 150, alignment: .trailing)
                    }
                }
                SettingsDesignRow(tr("Подсказка под колесом", "Hint below the wheel"),
                                  caption: tr("Показывает режимы и их клавиши", "Shows the modes and their keys")) {
                    Toggle(tr("Подсказка под колесом", "Hint below the wheel"), isOn: $hints).labelsHidden()
                }
            }
            SettingsDesignDisclosure(tr("Как пользоваться колесом", "How to use the wheel")) {
                Text(tr("Форматы, инструменты и действия (AirDrop, путь, Терминал) открываются своими клавишами. Занятое сочетание меняется местами с прежним. ⌥ и ⌘ в Finder отвечают за копирование и перенос: выбирай их, только если это не мешает. Чтобы увидеть остальные варианты, задержи файл на «Ещё». Результат появится рядом с оригиналом и на полке; оригинал сохраняется.",
                        "Formats, tools, and actions (AirDrop, path, Terminal) each have their own keys. A combination already in use swaps places. In Finder, ⌥ copies and ⌘ moves, so choose them only if that suits you. Rest the file on More to see the other options. Results appear beside the original and on the shelf; the original is preserved."))
                Text(tr("Файлы можно оставить на полке, перетащив их прямо на чёлку.", "Drop files directly onto the notch to keep them on the shelf."))
            }
            SettingsDesignDisclosure(tr("Дополнительные форматы", "Additional formats"),
                                     status: Converter.ffmpeg == nil ? tr("Нужен ffmpeg", "Needs ffmpeg") : tr("Доступны", "Available"), divider: false) {
                Text(ffmpegStatus)
                if Converter.ffmpeg == nil {
                    Text("brew install ffmpeg").font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            immediateSave.value = ScreenshotSystemPreferences.savesImmediately
        }
    }

    private var ffmpegStatus: String {
        guard Converter.ffmpeg != nil else {
            return tr("MP3, MKV, WebM, AVI, OGG и Opus доступны после установки ffmpeg через Homebrew.",
                      "MP3, MKV, WebM, AVI, OGG, and Opus become available after installing ffmpeg with Homebrew.")
        }
        let webp = Converter.ffEncoders.contains("libwebp")
        return tr("Доступны MP3, MKV, WebM, AVI, OGG, Opus" + (webp ? " и WebP." : ". Для WebP нужен ffmpeg с libwebp."),
                  "MP3, MKV, WebM, AVI, OGG, and Opus available" + (webp ? ", plus WebP." : ". WebP needs ffmpeg with libwebp."))
    }
}

// MARK: - События в чёлке

struct MusicSettingsContent: View {
    @Binding var musicPeek: Bool
    @Binding var mediaKeys: Bool
    @Binding var source: MusicSource
    var playerName: String?
    var playerIcon: NSImage?
    var controlAuthorized: Bool
    var requestControlAccess: () -> Void

    init(musicPeek: Binding<Bool>, mediaKeys: Binding<Bool>, source: Binding<MusicSource> = .constant(.automatic),
         playerName: String? = nil, playerIcon: NSImage? = nil,
         controlAuthorized: Bool = true, requestControlAccess: @escaping () -> Void = {}) {
        _musicPeek = musicPeek; _mediaKeys = mediaKeys; _source = source
        self.playerName = playerName; self.playerIcon = playerIcon
        self.controlAuthorized = controlAuthorized; self.requestControlAccess = requestControlAccess
    }

    var body: some View {
        SettingsDesignSection(tr("Музыка", "Music")) {
            SettingsDesignRow(tr("Источник музыки", "Music source"), caption: source == .automatic
                              ? tr("Из приложения, которое играет сейчас", "From the app currently playing")
                              : tr("Всегда Яндекс Музыка. Остальные приложения игнорируются.",
                                   "Always Yandex Music. Other apps are ignored.")) {
                Picker(tr("Источник музыки", "Music source"), selection: $source) {
                    ForEach(MusicSource.allCases) { item in Text(item.title).tag(item) }
                }
                .labelsHidden().frame(width: SettingsDesign.controlColumnWidth)
            }
            if source == .yandex, !controlAuthorized {
                SettingsDesignRow(tr("Управление плеером", "Playback controls"),
                                  caption: tr("Для кнопок нужен «Универсальный доступ»", "Buttons need Accessibility access")) {
                    Button(tr("Разрешить…", "Allow…"), action: requestControlAccess)
                }
            }
            SettingsDesignRow(tr("Показывать новый трек", "Show track changes"), divider: source == .automatic) {
                Toggle(tr("Показывать новый трек", "Show track changes"), isOn: $musicPeek).labelsHidden()
            }
            if source == .automatic {
                SettingsDesignRow(tr("Медиаклавиши", "Media keys"),
                                  caption: tr("Запасной способ управления плеером", "Fallback playback controls")) {
                    Toggle(tr("Управлять через медиаклавиши", "Control via media keys"), isOn: $mediaKeys).labelsHidden()
                }
                SettingsDesignDisclosure(tr("Если кнопки плеера не работают", "If playback controls do not respond"), divider: false) {
                    Text(tr("Обычно Кладовка управляет музыкой напрямую. Включи медиаклавиши, если кнопки не реагируют; для этого нужен «Универсальный доступ».",
                            "Kladovka normally controls music directly. Enable media keys if the buttons do not respond; this needs Accessibility."))
                }
            }
        }
    }

}

struct MusicSettings: View {
    @ObservedObject var media: MediaService
    @AppStorage(Prefs.musicPeek) private var musicPeek = true
    @AppStorage(Prefs.mediaKeys) private var mediaKeys = false
    @StateObject private var controlAccess = Box(YandexPlaybackController.authorized)
    var body: some View {
        MusicSettingsContent(musicPeek: $musicPeek, mediaKeys: Binding(get: { mediaKeys }, set: { on in
            mediaKeys = on
            if on {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
        }), source: Binding(get: { media.source }, set: { media.setSource($0) }),
           playerName: media.player?.name, playerIcon: media.player?.icon,
           controlAuthorized: controlAccess.value, requestControlAccess: {
               YandexPlaybackController.requestAuthorization()
               controlAccess.value = YandexPlaybackController.authorized
           })
        .onAppear { controlAccess.value = YandexPlaybackController.authorized }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controlAccess.value = YandexPlaybackController.authorized
        }
    }
}

struct CalendarSettingsItem: Identifiable {
    let id: String
    let title: String
    let account: String
    var color: Color = .secondary
    var shown = true
}

struct CalendarSettingsContent: View {
    @Binding var enabled: Bool
    var calendars: [CalendarSettingsItem] = []
    var denied = false
    var setShown: (String, Bool) -> Void = { _, _ in }
    var allow: () -> Void = {}
    var accounts: () -> Void = {}
    var body: some View {
        SettingsDesignSection(tr("Календарь", "Calendar")) {
            SettingsDesignRow(tr("Календарь и встречи", "Calendar and meetings"), divider: enabled) {
                Toggle(tr("Календарь и встречи", "Calendar and meetings"), isOn: $enabled).labelsHidden()
            }
            if enabled {
                if denied {
                    SettingsDesignContentRow(minHeight: 52, alignmentID: "calendar.access") {
                        SettingsRowLabel(title: tr("Доступ к календарям", "Calendar access"),
                                         caption: tr("Разреши чтение событий", "Allow access to events"), captionColor: .orange, alignmentID: "calendar.access")
                    } control: {
                        Button(tr("Разрешить…", "Allow…"), action: allow)
                    }
                }
                ForEach(calendars) { item in
                    SettingsDesignContentRow(minHeight: 52, controlWidth: nil, alignmentID: "calendar." + item.id) {
                        SettingsRowLabel(title: item.title, caption: item.account, alignmentID: "calendar." + item.id)
                            .help(item.title + " · " + item.account)
                    } control: {
                        HStack(spacing: 8) {
                            Circle().fill(item.color).frame(width: 8, height: 8).accessibilityHidden(true)
                            Toggle(item.title, isOn: Binding(get: { item.shown }, set: { setShown(item.id, $0) }))
                                .labelsHidden()
                        }
                    }
                }
                SettingsDesignRow(tr("Учётные записи", "Accounts"),
                                  caption: tr("Google, iCloud и другие календари", "Google, iCloud, and other calendars")) {
                    Button(tr("Открыть…", "Open…"), action: accounts)
                }
                SettingsDesignDisclosure(tr("Подключить Google Календарь", "Connect Google Calendar"), divider: false) {
                    Text(tr("В macOS открой «Учётные записи интернета» → Google и включи «Календари». События появятся автоматически.",
                            "In macOS, open Internet Accounts → Google and enable Calendars. Events appear automatically."))
                }
            }
        }
    }

}

struct CalendarSettings: View {
    let model: AppModel
    @ObservedObject var calendar: CalendarService
    @AppStorage(Prefs.calendarEnabled) private var calendarOn = true
    var body: some View {
        CalendarSettingsContent(enabled: Binding(get: { calendarOn }, set: { calendarOn = $0; model.calendar.start() }),
                                calendars: calendar.calendars.map { item in
                                    CalendarSettingsItem(id: item.id, title: item.title, account: item.account,
                                                         color: Color(nsColor: item.color), shown: calendar.isShown(item.id))
                                }, denied: calendar.denied, setShown: { calendar.setShown($0, $1) },
                                allow: { CalendarService.openPrivacy() }, accounts: { CalendarService.openInternetAccounts() })
            .onAppear { calendar.refreshCalendars() }
    }
}

struct QuickInputSettings: View {
    var body: some View {
        SettingsDesignSection(tr("Заметки и инструменты", "Notes and tools")) {
            SettingsDesignRow(tr("Открыть заметки", "Open notes")) {
                HotkeySettings(.notes)
            }
            SettingsDesignRow(tr("Открыть инструменты", "Open tools"),
                              caption: tr("Калькулятор и переводчик", "Calculator and translator")) {
                HotkeySettings(.tools)
            }
            SettingsDesignDisclosure(tr("Как пользоваться", "How to use it"), divider: false) {
                Text(tr("⌘C копирует ответ или перевод, Enter добавляет его в историю. Если в заметке есть время, например «Позвонить в 15:00», «через 20 минут» или «каждый понедельник в 10:00», чёлка напомнит. В калькуляторе ⇧Enter оставляет в строке ответ, чтобы считать дальше от него.",
                        "⌘C copies the answer or translation; Enter adds it to the history. If a note contains a time, such as “Call at 3 pm”, “in 20 minutes”, or “every Monday at 10:00”, the notch reminds you. In the calculator, ⇧Enter keeps the answer in the line so you can continue from it."))
                Text(tr("Снимок можно перетащить или вставить прямо в окно переводчика. Языки меняются нажатием на их названия.",
                        "Drop or paste a screenshot right into the translator. Click a language name to change it."))
                Text(tr("Микрофон в строке ввода печатает то, что ты говоришь. Чтобы получить текст из аудио или видео, перетащи файл на чёлку и выбери «В текст». Нужна macOS 26 или новее.",
                        "The microphone in the input line types what you say. To get text from audio or video, drag the file to the notch and choose To text. Requires macOS 26 or later."))
                Text(tr("Переводит сама macOS, без отправки текста в интернет. Нужна macOS 15 или новее, языки скачиваются один раз.",
                        "macOS translates on this Mac without sending the text online. Requires macOS 15 or later and a one-time language download."))
            }
        }
    }
}

struct TimerSettings: View {
    @AppStorage(Prefs.pomodoro) private var pomodoro = false
    var body: some View {
        SettingsDesignSection(tr("Таймер", "Timer")) {
            SettingsDesignRow(tr("Режим «Помодоро»", "Pomodoro mode"),
                              caption: tr("25 минут фокуса, затем 5 минут отдыха", "25 minutes of focus, then a 5-minute break")) {
                Toggle(tr("Режим «Помодоро»", "Pomodoro mode"), isOn: $pomodoro).labelsHidden()
            }
            SettingsDesignDisclosure(tr("Управление таймером", "Timer controls"), divider: false) {
                Text(tr("Таймер запускается значком в чёлке. Нажми на счётчик для паузы, изменения времени и остановки.",
                        "Start a timer from its notch icon. Click the countdown to pause, adjust time, or stop."))
            }
        }
    }

}

struct NotificationSettingsContent: View {
    @Binding var airpods: Bool
    @Binding var downloads: Bool
    @Binding var reminders: Bool
    @Binding var batteryWarnings: Bool
    var keepAlerts: Binding<Bool> = .constant(true)
    var remindersAuthorized = true
    var preview: () -> Void = {}
    var allowReminders: () -> Void = {}
    var body: some View {
        SettingsDesignSection(tr("Уведомления", "Notifications")) {
            SettingsDesignRow(tr("Заряд AirPods", "AirPods battery"),
                              caption: tr("При подключении наушников", "When headphones connect")) {
                HStack(spacing: 8) {
                    Button(tr("Пример", "Preview"), action: preview)
                    Toggle(tr("Заряд AirPods при подключении", "AirPods battery on connect"), isOn: $airpods).labelsHidden()
                }
            }
            SettingsDesignRow(tr("Загрузки", "Downloads"),
                              caption: tr("Прогресс и завершение", "Progress and completion")) {
                Toggle(tr("Прогресс загрузок", "Download progress"), isOn: $downloads).labelsHidden()
            }
            SettingsDesignRow(tr("Напоминания", "Reminders"),
                              caption: tr("Когда наступает срок", "When due")) {
                Toggle(tr("Напоминания при наступлении срока", "Reminders when due"), isOn: $reminders).labelsHidden()
            }
            if reminders, !remindersAuthorized {
                SettingsDesignContentRow(minHeight: 52, alignmentID: "reminders.access") {
                    SettingsRowLabel(title: tr("Доступ к напоминаниям", "Reminders access"),
                                     caption: tr("Нет разрешения на чтение", "Read access is not allowed"), captionColor: .orange, alignmentID: "reminders.access")
                } control: {
                    Button(tr("Разрешить…", "Allow…"), action: allowReminders)
                }
            }
            SettingsDesignRow(tr("Держать напоминания, пока не отвечу", "Keep reminders until I respond"),
                              caption: tr("Напоминания и встречи ждут в колокольчике у чёлки", "Reminders and meetings wait in a bell beside the notch")) {
                Toggle(tr("Держать напоминания, пока не отвечу", "Keep reminders until I respond"), isOn: keepAlerts).labelsHidden()
            }
            SettingsDesignRow(tr("Низкий заряд батареи", "Low battery warnings"),
                              caption: tr("Предупреждать при 15, 10 и 5 %", "Warn at 15, 10, and 5%"), divider: false) {
                Toggle(tr("Низкий заряд батареи", "Low battery warnings"), isOn: $batteryWarnings).labelsHidden()
            }
        }
    }

}

struct NotificationSettings: View {
    let model: AppModel
    @AppStorage(Prefs.airpodsEnabled) private var airpods = true
    @AppStorage(Prefs.downloadsEnabled) private var downloads = true
    @AppStorage(Prefs.remindersEnabled) private var reminders = false
    @AppStorage(Prefs.batteryWarnings) private var batteryWarnings = true
    @AppStorage(Prefs.keepAlerts) private var keepAlerts = true
    var body: some View {
        NotificationSettingsContent(airpods: $airpods, downloads: Binding(get: { downloads }, set: { on in
            downloads = on
            if on { model.downloads.start() } else { model.downloads.stop() }
        }), reminders: Binding(get: { reminders }, set: { on in
            reminders = on
            if on { model.reminders.start() } else { model.reminders.stop() }
        }), batteryWarnings: $batteryWarnings, keepAlerts: $keepAlerts, remindersAuthorized: RemindersService.authorized,
        preview: { model.demoHeadphones() }, allowReminders: { CalendarService.openRemindersPrivacy() })
    }
}

struct ScreenRecordingSettingsContent: View {
    @Binding var enabled: Bool
    var hasPermission = true
    var requestPermission: () -> Void = {}
    var body: some View {
        SettingsDesignSection(tr("Запись экрана", "Screen recording")) {
            SettingsDesignRow(tr("Запись через ⌘⇧5", "Recordings with ⌘⇧5"),
                              caption: tr("Время записи и кнопка остановки по бокам чёлки. Готовый ролик появится на полке",
                                          "Elapsed time and a stop button beside the notch. Finished videos appear on the shelf"), divider: enabled) {
                Toggle(tr("Подхватывать запись через ⌘⇧5", "Follow recordings started with ⌘⇧5"), isOn: $enabled).labelsHidden()
            }
            if enabled {
                SettingsDesignContentRow(minHeight: hasPermission ? 36 : 52, alignmentID: "recording.access") {
                    SettingsRowLabel(title: tr("Универсальный доступ", "Accessibility"),
                                     caption: hasPermission ? nil : tr("Нужен для обнаружения записи", "Needed to detect recordings"),
                                     captionColor: hasPermission ? SettingsDesign.helpColor : .orange, alignmentID: "recording.access")
                } control: {
                    if hasPermission {
                        Text(tr("Разрешён", "Allowed")).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                    } else { Button(tr("Разрешить…", "Allow…"), action: requestPermission) }
                }
                SettingsDesignDisclosure(tr("Как работает запись", "How recording works"), divider: false) {
                    Text(tr("Начни запись через ⌘⇧5. Чтобы закончить, нажми красный квадрат справа от чёлки или системную кнопку в строке меню.",
                            "Start recording with ⌘⇧5. To stop, click the red square beside the notch or the macOS menu bar button."))
                }
            }
        }
    }

}

private struct SystemRecordingSettings: View {
    @ObservedObject var service: SystemRecordingMonitor
    @AppStorage(Prefs.systemRecording) private var enabled = true
    var body: some View {
        ScreenRecordingSettingsContent(enabled: Binding(get: { enabled }, set: { enabled = $0; service.refresh() }),
                                       hasPermission: service.hasPermission, requestPermission: { service.requestPermission() })
    }
}

// MARK: - Почта

struct MailSettingsAccount: Identifiable {
    var id = UUID()
    let email: String
    let detail: String
    var tint: Color = .secondary
    var hasError = false
    var removable = false
}

struct MailSettingsIssue: Identifiable {
    let id: String
    let message: String
    var actionTitle: String?
    var action: () -> Void = {}
}

/// Account summaries and mail preferences, without constructing network services.
struct MailAccountsContent<Advanced: View>: View {
    @Binding var enabled: Bool
    @Binding var notify: Bool
    @Binding var badge: String
    let accounts: [MailSettingsAccount]
    var entry: AnyView?
    var issues: [MailSettingsIssue]
    var add: () -> Void
    var remove: (UUID) -> Void
    var check: () -> Void
    let advanced: Advanced

    init(enabled: Binding<Bool>, notify: Binding<Bool>, badge: Binding<String>, accounts: [MailSettingsAccount],
         issues: [MailSettingsIssue] = [], entry: AnyView? = nil, add: @escaping () -> Void = {}, remove: @escaping (UUID) -> Void = { _ in },
         check: @escaping () -> Void = {}, @ViewBuilder advanced: () -> Advanced) {
        _enabled = enabled; _notify = notify; _badge = badge
        self.accounts = accounts; self.issues = issues; self.entry = entry; self.add = add; self.remove = remove; self.check = check
        self.advanced = advanced()
    }

    @Environment(\.settingsEmbedded) private var embedded
    private var controls: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            SettingsDesignSection(tr("Почта", "Mail")) {
                SettingsDesignRow(tr("Проверять почту", "Check mail"), caption: tr("Каждую минуту", "Every minute")) {
                    Toggle(tr("Проверять почту", "Check mail"), isOn: $enabled).labelsHidden()
                }
                SettingsDesignRow(tr("Показывать новые письма", "Show new emails"), caption: tr("Отправитель и тема в чёлке", "Sender and subject in the notch")) {
                    Toggle(tr("Показывать новые письма", "Show new emails"), isOn: $notify).labelsHidden()
                }
                SettingsDesignRow(tr("Значок непрочитанных", "Unread badge"), divider: false) {
                    Picker(tr("Значок непрочитанных", "Unread badge"), selection: $badge) {
                        Text(tr("Точка", "Dot")).tag("dot")
                        Text(tr("Число", "Number")).tag("number")
                        Text(tr("Скрыть", "Hidden")).tag("hidden")
                    }
                    .labelsHidden().fixedSize().frame(width: 150, alignment: .trailing)
                }
            }
            SettingsDesignSection(tr("Ящики", "Accounts")) {
                ForEach(accounts) { account in
                    SettingsDesignContentRow(minHeight: 52, controlWidth: nil, alignmentID: "mail." + account.id.uuidString) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(account.email).font(SettingsDesign.body).foregroundStyle(.primary)
                                .lineLimit(1).truncationMode(.middle).help(account.email)
                                .recordSettingsAlignment(.rowTitle, id: "mail." + account.id.uuidString)
                            Text(account.detail).font(SettingsDesign.help)
                                .foregroundStyle(account.hasError ? Color.red : SettingsDesign.helpColor)
                                .fixedSize(horizontal: false, vertical: true)
                                .recordSettingsAlignment(.caption, id: "mail." + account.id.uuidString)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    } control: {
                        HStack(spacing: 8) {
                            Circle().fill(account.tint).frame(width: 7, height: 7).accessibilityHidden(true)
                            if account.removable {
                                Button { remove(account.id) } label: {
                                    Image(systemName: "trash").font(.system(size: 12)).frame(width: 22, height: 24)
                                }
                                .buttonStyle(.borderless).help(tr("Убрать ящик", "Remove account"))
                                .accessibilityLabel(tr("Убрать ящик ", "Remove account ") + account.email)
                            } else { Text("macOS").font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor) }
                        }
                    }
                }
                SettingsDesignRow(accounts.isEmpty ? tr("Подключённых ящиков нет", "No connected accounts") : tr("Управление ящиками", "Manage accounts"), divider: false) {
                    HStack(spacing: 8) {
                        Button(tr("Добавить…", "Add…"), action: add)
                        Button(tr("Проверить", "Check now"), action: check)
                    }
                }
            }
            if let entry {
                entry
                    .id("mail-account-entry")
                    .preference(key: SettingsScrollTargetKey.self, value: "mail-account-entry")
            }
            if !issues.isEmpty || Advanced.self != EmptyView.self {
            SettingsDesignSection(tr("Подключение", "Connection")) {
                ForEach(issues) { issue in
                    SettingsDesignContentRow(minHeight: 52, alignmentID: "mail.issue." + issue.id) {
                        SettingsRowLabel(title: tr("Нужен доступ", "Access needed"), caption: issue.message,
                                         captionColor: .orange, alignmentID: "mail.issue." + issue.id)
                    } control: {
                        if let title = issue.actionTitle {
                            Button(action: issue.action) {
                                Text(title).lineLimit(2).multilineTextAlignment(.center)
                                    .frame(maxWidth: 168)
                            }
                        }
                    }
                }
                advanced
            }
            }
        }
        .environment(\.settingsEmbedded, true)
    }
    var body: some View {
        Group {
            if embedded { controls }
            else { ScrollView { controls.padding(22) }.overlayScrollbars() }
        }
    }

}

extension MailAccountsContent where Advanced == EmptyView {
    init(enabled: Binding<Bool>, notify: Binding<Bool>, badge: Binding<String>, accounts: [MailSettingsAccount],
         issues: [MailSettingsIssue] = [], entry: AnyView? = nil, add: @escaping () -> Void = {}, remove: @escaping (UUID) -> Void = { _ in },
         check: @escaping () -> Void = {}) {
        self.init(enabled: enabled, notify: notify, badge: badge, accounts: accounts, issues: issues, entry: entry,
                  add: add, remove: remove, check: check) { EmptyView() }
    }
}

/// Secure entry is shared by the inline account flow and isolated visual checks.
struct MailAccountFormContent: View {
    @Binding var provider: MailAccount.Provider
    @Binding var email: String
    @Binding var password: String
    @Binding var host: String
    var busy = false
    var error: String?
    var submit: () -> Void = {}
    var cancel: () -> Void = {}
    var inline = false
    @FocusState private var addressFocused: Bool

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsDesignRow(tr("Почта", "Provider")) {
                Picker(tr("Почта", "Provider"), selection: $provider) {
                    Text("Gmail").tag(MailAccount.Provider.gmail)
                    Text(tr("Яндекс", "Yandex")).tag(MailAccount.Provider.yandex)
                    Text("Mail.ru").tag(MailAccount.Provider.mailru)
                    Text(tr("Другой (IMAP)", "Other (IMAP)")).tag(MailAccount.Provider.custom)
                }
                .labelsHidden().fixedSize().frame(width: SettingsDesign.controlColumnWidth, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(tr("Адрес", "Address")).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                    .recordSettingsAlignment(.rowTitle, id: "mail.entry.email.label")
                TextField(tr("Адрес", "Address"), text: $email, prompt: Text("name@example.com"))
                    .accessibilityLabel(tr("Адрес", "Address"))
                    .frame(minWidth: 0, maxWidth: .infinity).focused($addressFocused)
                    .recordSettingsAlignment(.control, id: "mail.entry.email.field")
                    .recordSettingsAlignment(.controlColumn, id: "mail.entry.email.field")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(tr("Пароль приложения", "App password")).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                    .recordSettingsAlignment(.rowTitle, id: "mail.entry.password.label")
                SecureField(tr("Пароль приложения", "App password"), text: $password)
                    .accessibilityLabel(tr("Пароль приложения", "App password"))
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .recordSettingsAlignment(.control, id: "mail.entry.password.field")
                    .recordSettingsAlignment(.controlColumn, id: "mail.entry.password.field")
            }
            if provider == .custom {
                VStack(alignment: .leading, spacing: 5) {
                    Text(tr("IMAP-сервер", "IMAP server")).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                        .recordSettingsAlignment(.rowTitle, id: "mail.entry.host.label")
                    TextField(tr("IMAP-сервер", "IMAP server"), text: $host, prompt: Text("imap.example.com"))
                        .accessibilityLabel(tr("IMAP-сервер", "IMAP server"))
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .recordSettingsAlignment(.control, id: "mail.entry.host.field")
                        .recordSettingsAlignment(.controlColumn, id: "mail.entry.host.field")
                }
            }
            Text(helpText).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                .fixedSize(horizontal: false, vertical: true)
            if let url = MailAccount.preset(provider, email: "").appPasswordHelp {
                Link(tr("Получить пароль приложения", "Get an app password"), destination: url).font(SettingsDesign.help)
            }
            if let error {
                SettingsRowLabel(title: tr("Не удалось подключиться", "Connection failed"), caption: error,
                                 captionColor: .red, alignmentID: "mail.entry.error")
            }
        }
        .controlSize(.small).disabled(busy)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
    private var entryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            fields
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                Button(tr("Отмена", "Cancel"), action: cancel).keyboardShortcut(.cancelAction).disabled(busy)
                Button(busy ? tr("Проверяю…", "Checking…") : tr("Добавить", "Add"), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || email.trimmed.isEmpty || password.isEmpty || (provider == .custom && host.trimmed.isEmpty))
            }
            .controlSize(.small)
        }
        .padding(.vertical, 12)
    }
    var body: some View {
        Group {
            if inline {
                SettingsDesignSection(tr("Добавить ящик", "Add account")) { entryContent }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(tr("Добавить ящик", "Add account")).font(SettingsDesign.title)
                    ScrollView { entryContent }.overlayScrollbars()
                }
                .padding(22).frame(width: 480, height: 390)
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear { addressFocused = true }
    }

    private var helpText: String {
        switch provider {
        case .gmail:
            return tr("Используй пароль приложения Google, а не пароль учётной записи. Он хранится в Связке ключей этого Mac.",
                      "Use a Google app password, not your account password. It is stored in this Mac's Keychain.")
        case .yandex:
            return tr("Создай пароль приложения типа «Почта» и включи IMAP в настройках Яндекс Почты. Пароль хранится в Связке ключей.",
                      "Create a Mail app password and enable IMAP in Yandex Mail settings. The password is stored in Keychain.")
        case .mailru:
            return tr("Используй пароль для внешнего приложения из настроек безопасности Mail.ru. Он хранится в Связке ключей.",
                      "Use an external app password from Mail.ru security settings. It is stored in Keychain.")
        case .custom:
            return tr("IMAP по SSL, порт 993. Пароль хранится в Связке ключей этого Mac.",
                      "IMAP over SSL, port 993. The password is stored in this Mac's Keychain.")
        }
    }
}

struct MailConnectionSettingsContent: View {
    @Binding var fromApple: Bool
    @Binding var launchApple: Bool
    @Binding var fromCache: Bool
    var cacheStatusText = ""
    var cacheStatusColor: Color = .secondary
    var openAccounts: () -> Void = {}
    var body: some View {
        Group {
            SettingsDesignRow(tr("Приложение «Почта»", "Mail app"),
                              caption: tr("Использовать ящики macOS", "Use macOS mail accounts")) {
                Toggle(tr("Письма из приложения «Почта»", "Use the Mail app"), isOn: $fromApple).labelsHidden()
            }
            if fromApple {
                SettingsDesignRow(tr("Запускать «Почту» в фоне", "Launch Mail in the background")) {
                    Toggle(tr("Запускать «Почту» в фоне", "Launch Mail in the background"), isOn: $launchApple).labelsHidden()
                }
                SettingsDesignRow(tr("Ящики macOS", "macOS accounts")) {
                    Button(tr("Открыть…", "Open…"), action: openAccounts)
                }
            }
            SettingsDesignRow(tr("Уведомления «Почты»", "Mail notifications"),
                              caption: tr("Читать из системного кэша", "Read from the system cache")) {
                Toggle(tr("Читать уведомления «Почты»", "Read Mail notifications"), isOn: $fromCache).labelsHidden()
            }
            if fromCache {
                SettingsDesignRow(tr("Доступ к уведомлениям", "Notification access")) {
                    Text(cacheStatusText).font(SettingsDesign.help).foregroundStyle(cacheStatusColor)
                        .multilineTextAlignment(.trailing)
                        .frame(width: SettingsDesign.controlColumnWidth, alignment: .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(cacheStatusText)
                }
            }
            SettingsDesignDisclosure(tr("О подключении и доступе", "About accounts and access"), divider: false) {
                Text(tr("macOS «Почта» входит в ящики сама; Кладовка читает отправителя и тему новых писем. Уведомления читаются из копии системной базы, без изменения оригинала. Для этого нужен полный доступ к диску.",
                        "macOS Mail signs in to its accounts; Kladovka reads the sender and subject of new messages. Notifications are read from a copy of the system database without changing it, which needs Full Disk Access."))
            }
        }
    }
}

/// A draft belongs to the settings window, so navigation cannot reset an
/// in-flight connection or lose its error. Credentials are never written to defaults.
@MainActor
final class MailEntryDraft: ObservableObject {
    @Published var adding = false
    @Published var provider = MailAccount.Provider.gmail
    @Published var email = ""
    @Published var password = ""
    @Published var host = ""
    @Published var busy = false
    @Published var error: String?
}

struct MailSettings: View {
    @ObservedObject var mail: MailService
    @ObservedObject var cache: MailNotificationCache
    @AppStorage(Prefs.mailFromCache) private var fromCache = true
    @AppStorage(Prefs.mailEnabled) private var enabled = true
    @AppStorage(Prefs.mailNotify) private var notify = true
    @AppStorage(Prefs.mailBadge) private var badge = "dot"
    @AppStorage(Prefs.mailFromApple) private var fromApple = false
    @AppStorage(Prefs.mailLaunchApple) private var launchApple = true
    @ObservedObject var draft: MailEntryDraft

    var body: some View {
        MailAccountsContent(enabled: $enabled, notify: $notify, badge: $badge, accounts: summaries, issues: issues,
                            entry: accountEntry, add: { draft.adding = true }, remove: remove, check: { Task { await mail.checkAll() } }) {
            MailConnectionSettingsContent(fromApple: $fromApple, launchApple: $launchApple, fromCache: $fromCache,
                                          cacheStatusText: cacheStatus.text, cacheStatusColor: cacheStatus.color,
                                          openAccounts: { CalendarService.openInternetAccounts() })
                .onChange(of: fromApple) { _ in Task { await mail.checkAll() } }
                .onChange(of: fromCache) { _ in cache.check() }

        }
    }

    private var accountEntry: AnyView? {
        guard draft.adding else { return nil }
        return AnyView(MailAccountFormContent(provider: $draft.provider, email: $draft.email,
                                              password: $draft.password, host: $draft.host, busy: draft.busy,
                                              error: draft.error, submit: add, cancel: cancelEntry, inline: true))
    }
    private func cancelEntry() {
        guard !draft.busy else { return }
        clearEntry()
        draft.adding = false
    }

    private var summaries: [MailSettingsAccount] {
        (mail.accounts + (fromApple ? mail.appleAccounts : [])).map { account in
            MailSettingsAccount(id: account.id, email: account.email, detail: statusText(account), tint: account.tint,
                                hasError: mail.status[account.id]?.error != nil, removable: mail.accounts.contains(where: { $0.id == account.id }))
        }
    }
    private var issues: [MailSettingsIssue] {
        var result: [MailSettingsIssue] = []
        if fromApple, let error = mail.appleError {
            let denied: Bool
            if case .denied = error { denied = true } else { denied = false }
            result.append(MailSettingsIssue(id: "apple", message: error.text,
                                            actionTitle: denied ? tr("Разрешить управление «Почтой»…", "Allow Mail control…") : tr("Учётные записи macOS…", "macOS accounts…"),
                                            action: { if denied { AppleMail.openAutomationPrivacy() } else { CalendarService.openInternetAccounts() } }))
        }
        if fromCache {
            switch cache.access {
            case .denied:
                result.append(MailSettingsIssue(id: "cache", message: tr("Нет доступа к уведомлениям «Почты».", "No access to Mail notifications."),
                                               actionTitle: tr("Открыть доступ к диску…", "Open disk access…"), action: { NotificationCache.openPrivacy() }))
            case .error(let message):
                result.append(MailSettingsIssue(id: "cache", message: message,
                                               actionTitle: tr("Открыть доступ к диску…", "Open disk access…"), action: { NotificationCache.openPrivacy() }))
            default: break
            }
        }
        return result
    }
    private var cacheStatus: (text: String, color: Color) {
        switch cache.access {
        case .unknown: return (tr("Проверяю…", "Checking…"), .secondary)
        case .ok: return (tr("Доступ есть", "Access granted"), .secondary)
        case .denied: return (tr("Нет доступа", "No access"), .orange)
        case .error(let message): return (message, .orange)
        }
    }
    private func statusText(_ account: MailAccount) -> String {
        guard let status = mail.status[account.id] else { return account.name + " · " + tr("Проверяю…", "Checking…") }
        if let error = status.error { return account.name + " · " + error }
        return account.name + " · " + tr("Непрочитанных: \(status.unread ?? 0)", "Unread: \(status.unread ?? 0)")
    }
    private func remove(_ id: UUID) {
        if let account = mail.accounts.first(where: { $0.id == id }) { mail.remove(account) }
    }
    private func clearEntry() {
        guard !draft.busy else { return }
        draft.password = ""
        draft.error = nil
    }
    private func add() {
        guard !draft.busy else { return }
        var account = MailAccount.preset(draft.provider, email: draft.email.trimmed)
        if draft.provider == .custom { account.host = draft.host.trimmed }
        let submittedPassword = draft.password
        draft.busy = true
        draft.error = nil
        Task { @MainActor in
            let failure = await mail.add(account, password: submittedPassword)
            draft.busy = false
            if let failure { draft.error = failure }
            else {
                draft.email = ""; draft.password = ""; draft.host = ""
                draft.adding = false
            }
        }
    }
}

// MARK: - Горячая клавиша раскрытия

/// Выбор сочетания клавиш: переключатель, текущее значение и запись нового —
/// «Изменить», затем нажать желаемое сочетание (Esc — отмена).
struct HotkeySettings: View {
    enum Command { case expand, notes, tools }
    @AppStorage private var enabled: Bool
    @AppStorage private var mods: Int
    @AppStorage private var code: Int
    @AppStorage private var name: String

    init(_ command: Command = .expand) {
        let keys: (enabled: String, mods: String, code: String, name: String, key: Int, label: String)
        switch command {
        case .expand: keys = (Prefs.hotkeyEnabled, Prefs.hotkeyMods, Prefs.hotkeyCode, Prefs.hotkeyName, 40, "⇧⌥K")
        case .notes: keys = (Prefs.quickHotkeyEnabled, Prefs.quickHotkeyMods, Prefs.quickHotkeyCode, Prefs.quickHotkeyName, 45, "⇧⌥N")
        case .tools: keys = (Prefs.toolsHotkeyEnabled, Prefs.toolsHotkeyMods, Prefs.toolsHotkeyCode, Prefs.toolsHotkeyName, 8, "⇧⌥C")
        }
        _enabled = AppStorage(wrappedValue: true, keys.enabled)
        _mods = AppStorage(wrappedValue: 655_360, keys.mods)
        _code = AppStorage(wrappedValue: keys.key, keys.code)
        _name = AppStorage(wrappedValue: keys.label, keys.name)
    }

    @StateObject private var recording = Box(false)
    @StateObject private var monitor = HotkeyRecorderMonitor()

    var body: some View {
        HStack(spacing: 8) {
            Button { recording.value.toggle() } label: {
                HStack(spacing: 6) {
                    Text(recording.value ? tr("Нажми клавиши", "Press keys…") : name)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(recording.value ? Color.orange : Color.primary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: recording.value ? "xmark" : "pencil")
                        .font(.system(size: 10, weight: .medium))
                }
                .frame(maxWidth: .infinity, minHeight: 16)
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help(recording.value ? tr("Отменить запись сочетания", "Cancel shortcut recording") : tr("Изменить горячую клавишу", "Change keyboard shortcut"))
            .accessibilityLabel(recording.value ? tr("Отменить запись сочетания", "Cancel shortcut recording") : tr("Изменить горячую клавишу", "Change keyboard shortcut"))
            .accessibilityValue(recording.value ? tr("Ожидаю сочетание", "Waiting for a shortcut") : name)
            Toggle(tr("Горячая клавиша включена", "Keyboard shortcut enabled"), isOn: $enabled)
                .labelsHidden().fixedSize()
        }
        .frame(width: SettingsDesign.controlColumnWidth)
        .onAppear {
            monitor.start { event in
                guard recording.value else { return event }
                if event.keyCode == 53 { recording.value = false; return nil }   // Esc — отмена
                let m = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).rawValue
                guard m != 0, let ch = event.charactersIgnoringModifiers?.uppercased(), !ch.isEmpty else { return nil }
                mods = Int(m)
                code = Int(event.keyCode)
                name = Self.printed(flags: m, ch: ch)
                recording.value = false
                return nil
            }
        }
        .onDisappear { monitor.stop() }
    }

    /// 658_304 (⌃⌥) + "K" → «⌃⌥K»
    private static func printed(flags: UInt, ch: String) -> String {
        var s = ""
        if flags & UInt(NSEvent.ModifierFlags.control.rawValue) != 0 { s += "⌃" }
        if flags & UInt(NSEvent.ModifierFlags.option.rawValue) != 0 { s += "⌥" }
        if flags & UInt(NSEvent.ModifierFlags.shift.rawValue) != 0 { s += "⇧" }
        if flags & UInt(NSEvent.ModifierFlags.command.rawValue) != 0 { s += "⌘" }
        return s + ch
    }
}

/// Локальный монитор клавиатуры для записи сочетания: живёт, пока открыты настройки.
/// Возвращает nil из обработчика — событие проглочено, event — передано дальше.
final class HotkeyRecorderMonitor: ObservableObject {
    private var token: Any?

    func start(_ handler: @escaping (NSEvent) -> NSEvent?) {
        stop()
        token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: handler)
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    deinit { if let token { NSEvent.removeMonitor(token) } }
}
