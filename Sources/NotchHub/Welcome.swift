import AppKit
import Combine
import EventKit
import ServiceManagement
import SwiftUI

/// Знакомство: где живёт Кладовка, что показывать и что делать с файлами. Открывается при первом запуске,
/// потом его можно вызвать из настроек. macOS спрашивает доступ, только когда человек сам что-то включил.
@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    static let shared = WelcomeWindowController()
    private var window: NSWindow?
    private var state: WelcomeState?

    func show(model: AppModel) {
        let state = state ?? WelcomeState(model: model)
        self.state = state
        state.page = 0
        state.refresh()
        let w = window ?? makeWindow(state)
        window = w
        w.title = tr("Знакомство с Кладовкой", "Welcome to Kladovka")
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(_ state: WelcomeState) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: WelcomeContent.size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = SettingsDesign.windowNSColor
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = NSHostingView(rootView: WelcomeView(model: state.model, state: state, done: { [weak w] in w?.performClose(nil) }))
        w.setContentSize(WelcomeContent.size)
        w.center()
        return w
    }

    /// «Готово» или крестик: больше само не откроется. Выход из программы сюда не попадает — тогда знакомство начнётся снова.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        UserDefaults.standard.set(true, forKey: Prefs.welcomeDone)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        state = nil
    }

    func windowDidBecomeKey(_ notification: Notification) { state?.refresh() }   // могли вернуться из системных настроек
}

/// Что можно включить в знакомстве. Всё это есть и в настройках.
enum WelcomeFeature: CaseIterable, Identifiable {
    case calendar, reminders, mail, downloads, screenshots, weather, login
    var id: Self { self }

    var symbol: String {
        switch self {
        case .calendar: return "calendar"
        case .reminders: return "bell"
        case .mail: return "envelope"
        case .downloads: return "arrow.down.circle"
        case .screenshots: return "camera.viewfinder"
        case .weather: return "cloud.sun"
        case .login: return "power"
        }
    }

    var title: String {
        switch self {
        case .calendar: return tr("Календарь и встречи", "Calendar and meetings")
        case .reminders: return tr("Напоминания Apple", "Apple Reminders")
        case .mail: return tr("Новые письма", "New emails")
        case .downloads: return tr("Загрузки", "Downloads")
        case .screenshots: return tr("Снимки экрана", "Screenshots")
        case .weather: return tr("Погода", "Weather")
        case .login: return tr("Открывать при входе в систему", "Open at login")
        }
    }

    var why: String {
        switch self {
        case .calendar: return tr("Ближайшая встреча и напоминание за 5 минут", "Your next meeting and a reminder 5 minutes before")
        case .reminders: return tr("Карточка в чёлке, когда наступит срок", "A card in the notch when one is due")
        case .mail: return tr("Отправитель и тема из программы «Почта», когда она открыта", "Sender and subject from the Mail app while it is open")
        case .downloads: return tr("Сколько осталось и когда файл готов", "Progress and a mark when the file is ready")
        case .screenshots: return tr("Новый снимок сразу на полке и в буфере обмена", "New screenshots go to the shelf and the clipboard")
        case .weather: return tr("Город по часовому поясу, без геолокации", "City from the time zone, no location access")
        case .login: return tr("Кладовка будет на месте после перезагрузки", "Kladovka is there after a restart")
        }
    }

    /// Что ответила macOS, если доступа нет.
    var problem: String {
        switch self {
        case .calendar: return tr("macOS не дала доступ к календарю", "macOS denied access to the calendar")
        case .reminders: return tr("macOS не дала доступ к напоминаниям", "macOS denied access to Reminders")
        case .mail: return tr("macOS не разрешила читать «Почту»", "macOS denied access to Mail")
        case .downloads, .screenshots: return tr("macOS не дала доступ к папке", "macOS denied access to the folder")
        case .weather: return ""
        case .login: return tr("Подтверди в «Объектах входа»", "Confirm in Login Items")
        }
    }
}

@MainActor
final class WelcomeState: ObservableObject {
    @Published var page = 0
    @Published private(set) var on: Set<WelcomeFeature> = []
    @Published private(set) var blocked: Set<WelcomeFeature> = []
    @Published private(set) var opened = false
    let model: AppModel
    let wheel = WelcomeState.sampleWheel()
    private var closedFolders: Set<WelcomeFeature> = []
    private var bag: [AnyCancellable] = []

    init(model: AppModel) {
        self.model = model
        model.$isExpanded.filter { $0 }.first().sink { [weak self] _ in self?.opened = true }.store(in: &bag)
        // Ответ на системный запрос приходит, когда человек вернулся в программу.
        model.objectWillChange.merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in () })
            .throttle(for: .seconds(0.5), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }.store(in: &bag)
    }

    func refresh() {
        let enabled = Set(WelcomeFeature.allCases.filter(isOn))
        if on != enabled { on = enabled }
        let denied = enabled.filter(isBlocked)
        if blocked != denied { blocked = denied }
    }

    private func isOn(_ feature: WelcomeFeature) -> Bool {
        switch feature {
        case .calendar: return Prefs.bool(Prefs.calendarEnabled)
        case .reminders: return Prefs.bool(Prefs.remindersEnabled)
        case .mail: return Prefs.bool(Prefs.mailEnabled) && Prefs.bool(Prefs.mailFromApple)
        case .downloads: return Prefs.bool(Prefs.downloadsEnabled)
        case .screenshots: return Prefs.watchesScreenshots
        case .weather: return Prefs.bool(Prefs.weatherEnabled)
        case .login: return [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
        }
    }

    private func isBlocked(_ feature: WelcomeFeature) -> Bool {
        switch feature {
        case .calendar: return model.calendar.denied
        case .reminders: return [.denied, .restricted].contains(EKEventStore.authorizationStatus(for: .reminder))
        case .mail: if case .denied? = model.mail.appleError { return true } else { return false }
        case .downloads, .screenshots: return closedFolders.contains(feature)
        case .weather: return false
        case .login: return SMAppService.mainApp.status == .requiresApproval
        }
    }

    func set(_ feature: WelcomeFeature, _ value: Bool) {
        let d = UserDefaults.standard
        switch feature {
        case .calendar:
            d.set(value, forKey: Prefs.calendarEnabled)
            model.calendar.start()
        case .reminders:
            d.set(value, forKey: Prefs.remindersEnabled)
            if value { model.reminders.start() } else { model.reminders.stop() }
        case .mail:
            d.set(value, forKey: Prefs.mailFromApple)
            if value { d.set(true, forKey: Prefs.mailEnabled) }
            Task { await model.mail.checkAll() }
        case .downloads:
            d.set(value, forKey: Prefs.downloadsEnabled)
            if value { model.downloads.start(); askForFolder(feature, .downloadsDirectory) } else { model.downloads.stop() }
        case .screenshots:   // следить за папкой начнёт AppDelegate: он слушает настройки
            d.set(value, forKey: Prefs.screenshotsOnShelf)
            d.set(value, forKey: Prefs.screenshotsCopied)
            if value { askForFolder(feature, ScreenshotMonitor.saveDirectory()) }
        case .weather:
            d.set(value, forKey: Prefs.weatherEnabled)
            if value { model.weather.start() } else { model.weather.stop() }
        case .login:
            do { if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { Log.write("Запуск при входе не изменён: \(error.localizedDescription)") }
        }
        refresh()
    }

    /// macOS спрашивает о папке при первом чтении. Пусть спросит сейчас, пока понятно, о чём речь. Чтение ждёт ответа, поэтому в фоне.
    private func askForFolder(_ feature: WelcomeFeature, _ folder: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let allowed = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
            Task { @MainActor in
                guard let self else { return }
                if allowed { self.closedFolders.remove(feature) } else { self.closedFolders.insert(feature) }
                self.refresh()
            }
        }
    }

    func openPrivacy(_ feature: WelcomeFeature) {
        switch feature {
        case .calendar: CalendarService.openPrivacy()
        case .reminders: CalendarService.openRemindersPrivacy()
        case .mail: AppleMail.openAutomationPrivacy()
        case .login: SMAppService.openSystemSettingsLoginItems()
        default: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
        }
    }

    /// Настоящее колесо для картинки, с выбранным первым форматом.
    static func sampleWheel() -> WheelModel {
        let wheel = WheelModel(describe: { _ in "" }, inspect: { _ in [] })
        wheel.load([URL(fileURLWithPath: "/tmp/" + tr("Фото.heic", "Photo.heic"))], mode: .formats)
        wheel.updateHover(.center)
        wheel.updateHover(.sector(0))
        return wheel
    }
}

private struct WelcomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: WelcomeState
    @ObservedObject private var hotkeys = HotkeyStatus.shared
    let done: () -> Void

    var body: some View {
        let assigned = HotkeyCommand.assigned()
        WelcomeContent(page: $state.page, hasNotch: model.geometry.hasNotch, opensOnHover: Prefs.bool(Prefs.expandOnHover), opened: state.opened,
                       keys: assigned.filter { !hotkeys.refused.contains($0.key) }.mapValues(\.name), on: state.on, blocked: state.blocked,
                       wheelKeys: WheelShortcuts.load(), wheel: state.wheel, set: state.set, openPrivacy: state.openPrivacy, done: done)
    }
}

/// Три экрана. Сервисов внутри нет, поэтому их можно снять на картинку в проверках.
struct WelcomeContent: View {
    static let size = CGSize(width: 620, height: 532)
    static let pages = 3

    @Binding var page: Int
    var hasNotch = true
    var opensOnHover = true
    var opened = false
    var keys: [HotkeyCommand: String] = [:]
    var on: Set<WelcomeFeature> = []
    var blocked: Set<WelcomeFeature> = []
    var wheelKeys = WheelShortcuts()
    let wheel: WheelModel
    var set: (WelcomeFeature, Bool) -> Void = { _, _ in }
    var openPrivacy: (WelcomeFeature) -> Void = { _ in }
    var done: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: start
                case 1: features
                default: files
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 32).padding(.top, 12)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(SettingsDesign.windowColor)
        .toggleStyle(SilverSwitch())
        .environment(\.colorScheme, .dark)
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: TextSize.display, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Text(text).font(.system(size: TextSize.regular)).foregroundStyle(Theme.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(SettingsDesign.sectionColor))
    }

    private var divider: some View { Rectangle().fill(SettingsDesign.dividerColor).frame(height: 1) }

    private func keyCap(_ keys: String) -> some View {
        Text(keys).font(.system(size: TextSize.regular, weight: .semibold)).foregroundStyle(Theme.text)
            .padding(.horizontal, 8).frame(minWidth: 26, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Theme.fillStrong))
            .fixedSize()
    }

    // MARK: Где живёт

    private var invitation: String {
        switch (hasNotch, opensOnHover) {
        case (true, true): return tr("Наведи курсор на чёлку, и она раскроется.", "Move the pointer to the notch and it opens.")
        case (true, false): return tr("Нажми на чёлку, и она раскроется.", "Click the notch and it opens.")
        case (false, true): return tr("Наведи курсор на середину верхнего края экрана, и панель раскроется.", "Move the pointer to the middle of the top edge and the panel opens.")
        case (false, false): return tr("Нажми на середину верхнего края экрана, и панель раскроется.", "Click the middle of the top edge and the panel opens.")
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            heading(hasNotch ? tr("Кладовка живёт в чёлке", "Kladovka lives in the notch") : tr("Кладовка живёт у верхнего края экрана", "Kladovka lives at the top of the screen"),
                    invitation + " " + tr("Попробуй прямо сейчас.", "Try it now."))
            WelcomeNotchPicture(opened: opened)
            if !keys.isEmpty {
                card {
                    ForEach(HotkeyCommand.allCases.filter { keys[$0] != nil }, id: \.self) { command in
                        if command != HotkeyCommand.allCases.first(where: { keys[$0] != nil }) { divider }
                        HStack(spacing: 12) {
                            Text(command.title).font(.system(size: TextSize.regular)).foregroundStyle(Theme.text)
                            Spacer(minLength: 12)
                            keyCap(keys[command] ?? "")
                        }
                        .frame(height: 38).accessibilityElement(children: .combine)
                    }
                }
            }
            Text(tr("Музыка, таймер, заметки, калькулятор, переводчик и полка для файлов уже работают. Доступы для них не нужны.",
                    "Music, timer, notes, calculator, translator, and the file shelf already work. They need no permissions."))
                .font(.system(size: TextSize.body)).foregroundStyle(Theme.tertiary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Что показывать

    private var features: some View {
        VStack(spacing: 16) {
            heading(tr("Что показывать", "What to show"),
                    tr("Включи то, что нужно. macOS спросит доступ только к тому, что ты включишь. Поменять выбор можно в настройках.",
                       "Turn on what you need. macOS asks for access only to what you turn on. You can change this in Settings."))
            card {
                ForEach(WelcomeFeature.allCases) { feature in
                    if feature != WelcomeFeature.allCases.first { divider }
                    row(feature)
                }
            }
        }
    }

    private func row(_ feature: WelcomeFeature) -> some View {
        let denied = blocked.contains(feature)
        return HStack(spacing: 12) {
            Image(systemName: feature.symbol).font(.system(size: TextSize.large, weight: .medium)).foregroundStyle(Theme.secondary).frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.system(size: TextSize.regular)).foregroundStyle(Theme.text)
                Text(denied ? feature.problem : feature.why).font(.system(size: TextSize.body)).foregroundStyle(denied ? Theme.orange : Theme.tertiary)
            }.lineLimit(1)
            Spacer(minLength: 8)
            if denied { Button(tr("Открыть…", "Open…")) { openPrivacy(feature) }.buttonStyle(GlassButtonStyle()) }
            Toggle(feature.title, isOn: Binding(get: { on.contains(feature) }, set: { set(feature, $0) }))
        }
        .frame(height: 50)
    }

    // MARK: Файлы

    private var files: some View {
        VStack(spacing: 14) {
            heading(tr("Что делать с файлами", "What to do with files"),
                    tr("Возьми любой файл мышкой и удерживай \(wheelKeys.formats.label). Вокруг курсора раскроется колесо: отпусти файл на нужном формате, и готовая копия появится рядом с ним.",
                       "Drag any file and hold \(wheelKeys.formats.label). A wheel opens around the pointer: drop the file on a format and the converted copy appears next to it."))
            HStack(alignment: .center, spacing: 24) {
                wheelPicture
                VStack(alignment: .leading, spacing: 16) {
                    mode(.formats, tr("Картинки, видео, звук, PDF и документы", "Images, video, audio, PDF, and documents"))
                    mode(.tools, tr("Сжать, повернуть, обрезать, достать текст", "Compress, rotate, trim, extract text"))
                    mode(.actions, tr("AirDrop, путь к файлу, терминал, ZIP", "AirDrop, file path, Terminal, ZIP"))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            card {
                HStack(spacing: 12) {
                    Image(systemName: "tray").font(.system(size: TextSize.large, weight: .medium)).foregroundStyle(Theme.secondary).frame(width: 24).accessibilityHidden(true)
                    Text(tr("Перетащи файл на саму чёлку, и он останется на полке, пока не понадобится.", "Drop a file on the notch itself and it stays on the shelf until you need it."))
                        .font(.system(size: TextSize.regular)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 12)
            }
        }
    }

    private var wheelPicture: some View {
        let scale: CGFloat = 0.72, side = WheelGeometry.outerRadius * 2 * scale
        return WheelView(model: wheel)
            .scaleEffect(scale).frame(width: side, height: side)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func mode(_ mode: ConvertMode, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            keyCap(wheelKeys[mode].label).frame(width: 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.title).font(.system(size: TextSize.regular, weight: .medium)).foregroundStyle(Theme.text)
                Text(text).font(.system(size: TextSize.body)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    // MARK: Низ окна

    private var footer: some View {
        let last = page == Self.pages - 1
        return ZStack {
            HStack(spacing: 7) {
                ForEach(0..<Self.pages, id: \.self) { Circle().fill($0 == page ? Theme.silver : Theme.fillStrong).frame(width: 7, height: 7) }
            }
            .accessibilityElement().accessibilityLabel(tr("Экран \(page + 1) из \(Self.pages)", "Screen \(page + 1) of \(Self.pages)"))
            HStack {
                if page > 0 { Button(tr("Назад", "Back")) { page -= 1 }.buttonStyle(GlassButtonStyle()) }
                Spacer()
                Button(last ? tr("Готово", "Done") : tr("Дальше", "Next")) { if last { done() } else { page += 1 } }
                    .buttonStyle(SilverButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 32).frame(height: 60)
    }
}

/// Верх экрана: чёлка в покое, а когда её раскрыли по-настоящему, раскрывается и здесь.
private struct WelcomeNotchPicture: View {
    let opened: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(white: 0.42), Color(white: 0.24)], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(Color.black.opacity(0.18)).frame(height: 20)
            NotchShape(topRadius: opened ? 8 : 4, bottomRadius: opened ? 18 : 7).fill(.black)
                .frame(width: opened ? 300 : 120, height: opened ? 96 : 20)
                .overlay(alignment: .top) { if opened { panel.transition(.opacity) } }
            Image(systemName: "cursorarrow").font(.system(size: TextSize.display, weight: .medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 2, y: 1).offset(x: 12, y: 12)
            HStack(spacing: 6) {
                if opened { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green) }
                Text(opened ? tr("Получилось", "That's it") : tr("Сюда", "Here"))
            }
            .font(.system(size: TextSize.regular, weight: .medium)).foregroundStyle(.white)
            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, opened ? 12 : 48)
        }
        .frame(height: 140)
        .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: opened)
        .accessibilityElement().accessibilityLabel(opened ? tr("Панель раскрыта", "The panel is open") : tr("Чёлка в середине верхнего края экрана", "The notch in the middle of the top edge"))
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                ForEach(["house.fill", "tray", "calendar", "timer"], id: \.self) { Image(systemName: $0) }
                Spacer()
                Image(systemName: "gearshape")
            }.font(.system(size: TextSize.mini, weight: .medium)).foregroundStyle(Theme.secondary)
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Theme.fillStrong).frame(width: 40, height: 40)
                    .overlay(Image(systemName: "music.note").font(.system(size: TextSize.large)).foregroundStyle(Theme.tertiary))
                VStack(alignment: .leading, spacing: 7) {
                    Capsule().fill(Theme.secondary).frame(width: 96, height: 6)
                    Capsule().fill(Theme.disabled).frame(width: 64, height: 5)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 8)
    }
}
