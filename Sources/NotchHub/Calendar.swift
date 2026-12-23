import AppKit
import EventKit

struct Meeting: Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var link: URL?
}

enum MeetingLink {
    // Full service domains, never a substring of an arbitrary host.
    static let domains = ["zoom.us", "telemost.yandex.ru", "telemost.yandex.com", "meet.google.com",
                          "teams.microsoft.com", "teams.live.com", "facetime.apple.com"]

    static func isSupported(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        let normalized = host.hasSuffix(".") ? String(host.dropLast()) : host
        return domains.contains { normalized == $0 || normalized.hasSuffix("." + $0) }
    }

    static func first(in texts: [String]) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url, isSupported(url) { return url }
            }
        }
        return nil
    }
}

/// Календарь из «Календаря» macOS: свой, iCloud, Google, Exchange — всё, что добавлено в системе.
struct CalendarInfo: Identifiable, Equatable {
    var id: String
    var title: String
    var account: String
    var color: NSColor
    var isGoogle: Bool
    var allowsEdits = true
}

/// Ближайшая встреча на сегодня из системного Календаря и «выезд» за 5 минут до начала.
/// Google Календарь подключается аккаунтом в macOS (Учётные записи интернета) — его события
/// приходят сюда же, без отдельного входа в NotchHub.
@MainActor
final class CalendarService: ObservableObject {
    @Published private(set) var next: Meeting?
    @Published private(set) var hasAccess = false
    @Published private(set) var calendars: [CalendarInfo] = []
    /// Доступ к Календарю запрещён — подсказать, где включить.
    @Published private(set) var denied = false
    @Published private(set) var monthEvents: [CalendarEntry] = []
    private var displayedMonth: Date?
    private var requestingAccess = false

    var hasGoogle: Bool { calendars.contains(where: \.isGoogle) }

    var onSoon: (@MainActor (Meeting) -> Void)?
    /// Встречи, которые сейчас есть в календаре: отменённые перестают ждать ответа.
    var onReload: (@MainActor ([Meeting]) -> Void)?

    private let store = EKEventStore()
    private var timer: Timer?
    private var notified = Set<String>()
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            // Сюда же приходит и «добавили аккаунт Google в macOS».
            Task { @MainActor in self?.refreshCalendars(); self?.reload(); self?.reloadMonth() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        start()
    }

    func start() {
        guard Prefs.bool(Prefs.calendarEnabled) else { next = nil; monthEvents = []; return }
        if Self.authorized { granted(true); return }
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .denied || status == .restricted { granted(false); return }
        guard !requestingAccess else { return }
        requestingAccess = true
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents { [weak self] ok, _ in
                Task { @MainActor in self?.granted(ok) }
            }
        } else {
            store.requestAccess(to: .event) { [weak self] ok, _ in
                Task { @MainActor in self?.granted(ok) }
            }
        }
    }

    private func granted(_ ok: Bool) {
        requestingAccess = false
        hasAccess = ok
        denied = !ok
        refreshCalendars()
        reload()
        reloadMonth()
    }

    // MARK: Календари

    func refreshCalendars() {
        guard Self.authorized else { calendars = []; return }
        store.refreshSourcesIfNecessary()
        let list = store.calendars(for: .event).map { c -> CalendarInfo in
            let account = c.source?.title ?? ""
            let google = account.lowercased().contains("google") || account.lowercased().hasSuffix("gmail.com")
                || c.title.lowercased().hasSuffix("gmail.com")
            return CalendarInfo(id: c.calendarIdentifier, title: c.title, account: account, color: c.color ?? .systemBlue,
                                isGoogle: google, allowsEdits: c.allowsContentModifications)
        }
        .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
        if list != calendars { calendars = list }
    }

    private var hidden: Set<String> { Set(UserDefaults.standard.stringArray(forKey: Prefs.hiddenCalendars) ?? []) }

    func isShown(_ id: String) -> Bool { !hidden.contains(id) }

    func setShown(_ id: String, _ on: Bool) {
        var h = hidden
        if on { h.remove(id) } else { h.insert(id) }
        UserDefaults.standard.set(Array(h), forKey: Prefs.hiddenCalendars)
        objectWillChange.send()
        reload()
        reloadMonth()
    }

    /// Системные настройки → Учётные записи интернета (там добавляют Google).
    static func openInternetAccounts() {
        let urls = ["x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension",
                    "x-apple.systempreferences:com.apple.preferences.internetaccounts"]
        for u in urls { if let url = URL(string: u), NSWorkspace.shared.open(url) { return } }
    }

    static func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
    }

    static func openRemindersPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
    }

    static var authorized: Bool {
        let s = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) { return s == .fullAccess }
        return s == .authorized
    }

    func join() {
        if let url = next?.link { NSWorkspace.shared.open(url) }
    }

    private func tick() {
        let authorized = Self.authorized
        if hasAccess != authorized { hasAccess = authorized; refreshCalendars(); reloadMonth() }
        if !Prefs.bool(Prefs.calendarEnabled), !monthEvents.isEmpty { monthEvents = [] }
        let meetings = reload()
        for m in Self.dueNotifications(in: meetings, at: Date(), notified: notified) {
            notified.insert(m.id)
            onSoon?(m)
        }
    }

    func showMonth(containing date: Date) {
        displayedMonth = CalendarMonth(containing: date).start
        hasAccess = Self.authorized
        refreshCalendars()
        reloadMonth()
    }

    private func reloadMonth() {
        guard let displayedMonth, Prefs.bool(Prefs.calendarEnabled), Self.authorized else {
            if !monthEvents.isEmpty { monthEvents = [] }
            return
        }
        let shown = store.calendars(for: .event).filter { isShown($0.calendarIdentifier) }
        guard !shown.isEmpty else { monthEvents = []; return }
        let interval = CalendarMonth(containing: displayedMonth).interval
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: shown)
        let matches: [EKEvent] = store.events(matching: predicate)
        var entries: [CalendarEntry] = []
        for event in matches where event.status != .canceled && !Self.declined(event) {
            guard let start = event.startDate, let end = event.endDate, let calendar = event.calendar else { continue }
            let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
            let entry = CalendarEntry(id: identifier + "\(start.timeIntervalSince1970)", eventID: event.calendarItemIdentifier,
                                      title: event.title ?? tr("Событие", "Event"), start: start, end: end,
                                      allDay: event.isAllDay, calendarID: calendar.calendarIdentifier,
                                      color: calendar.color ?? .systemBlue, link: Self.link(in: event))
            entries.append(entry)
        }
        entries.sort { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
        if entries != monthEvents { monthEvents = entries }
    }

    func open(_ entry: CalendarEntry) {
        if let url = entry.calendarURL { NSWorkspace.shared.open(url) }
    }

    func createEvent(title: String, start: Date, end: Date, calendarID: String) throws {
        guard Self.authorized, Prefs.bool(Prefs.calendarEnabled) else {
            throw NSError(domain: "Kladovka.Calendar", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: tr("Нет доступа к календарю", "No calendar access")])
        }
        guard !title.trimmed.isEmpty, end > start, let calendar = store.calendar(withIdentifier: calendarID),
              calendar.allowsContentModifications else {
            throw NSError(domain: "Kladovka.Calendar", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: tr("Проверь название, время и доступность календаря", "Check the title, times, and calendar availability")])
        }
        let event = EKEvent(eventStore: store)
        event.title = title.trimmed; event.startDate = start; event.endDate = end; event.calendar = calendar
        try store.save(event, span: .thisEvent)
        reload(); reloadMonth()
    }

    /// Встреча для строки на главной: та, что начнётся в ближайшие 10 минут; иначе — начавшаяся
    /// последней (созвон внутри длинного блока «Работа»); иначе — просто следующая.
    static func featured(in meetings: [Meeting], at now: Date) -> Meeting? {
        let alive = meetings.filter { $0.end > now }.sorted { $0.start < $1.start }
        let upcoming = alive.first { $0.start > now }
        if let upcoming, upcoming.start.timeIntervalSince(now) <= 600 { return upcoming }
        return alive.last { $0.start <= now } ?? upcoming
    }

    static func dueNotifications(in meetings: [Meeting], at now: Date, notified: Set<String>) -> [Meeting] {
        meetings.filter {
            let left = $0.start.timeIntervalSince(now)
            return !notified.contains($0.id) && left <= 300 && left > -PendingAlert.meetingLimit
        }.sorted { $0.start < $1.start }
    }

    @discardableResult
    private func reload() -> [Meeting] {
        guard Prefs.bool(Prefs.calendarEnabled), Self.authorized else { next = nil; onReload?([]); return [] }
        let now = Date()
        let end = Calendar.current.date(byAdding: .hour, value: 12, to: now) ?? now
        let shown = store.calendars(for: .event).filter { isShown($0.calendarIdentifier) }
        guard !shown.isEmpty else { next = nil; onReload?([]); return [] }
        let pred = store.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: end, calendars: shown)
        let meetings = store.events(matching: pred)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled && !Self.declined($0) }
            .sorted { $0.startDate < $1.startDate }
            .map {
                Meeting(id: ($0.eventIdentifier ?? "") + "\($0.startDate.timeIntervalSince1970)",
                        title: $0.title ?? tr("Встреча", "Meeting"), start: $0.startDate, end: $0.endDate, link: Self.link(in: $0))
            }
        let featured = Self.featured(in: meetings, at: now)
        if featured != next { next = featured }
        notified.formIntersection(meetings.map(\.id))
        onReload?(meetings)
        return meetings
    }

    private static func declined(_ e: EKEvent) -> Bool {
        e.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    /// Ссылка на звонок: Zoom, Телемост, Google Meet, Teams — из ссылки, места или заметок события.
    private static func link(in e: EKEvent) -> URL? {
        var texts: [String] = []
        if let u = e.url { texts.append(u.absoluteString) }
        if let l = e.location { texts.append(l) }
        if let n = e.notes { texts.append(n) }
        return MeetingLink.first(in: texts)
    }
}

// MARK: - Напоминания

/// Напоминания из «Напоминаний» macOS: «выезд», когда срок наступил (или наступает прямо сейчас).
/// Отдельное разрешение у macOS — спрашивается при включении в Настройках → События.
@MainActor
final class RemindersService {
    var onDue: (@MainActor (PendingAlert) -> Void)?
    /// Невыполненные: остальные перестают ждать ответа. nil — напоминания выключили.
    var onActive: (@MainActor (Set<String>) -> Void)?
    private static let checkedKey = "remindersChecked", shownKey = "remindersShown"

    /// Пока Mac спал или приложение не работало, срок мог пройти: ищем с прошлой проверки, но не глубже суток.
    nonisolated static func isDue(_ due: Date, now: Date, checked: Date?) -> Bool {
        due <= now && due > max(now.addingTimeInterval(-86_400), min(checked ?? now, now.addingTimeInterval(-900)))
    }

    /// «Готово» на карточке отмечает напоминание выполненным и в приложении Apple.
    func complete(_ alert: PendingAlert) {
        let id = alert.id.dropFirst("reminder-".count).split(separator: "|").first.map(String.init) ?? ""
        guard let item = store.calendarItem(withIdentifier: id) as? EKReminder, !item.isCompleted else { return }
        item.isCompleted = true
        do { try store.save(item, commit: true) } catch { Log.write("Напоминание не отмечено выполненным: \(error.localizedDescription)") }
    }

    private let store = EKEventStore()
    private var timer: Timer?
    private var shown = Set(UserDefaults.standard.stringArray(forKey: RemindersService.shownKey) ?? [])
    private var requestingAccess = false
    private let authorizationStatus: () -> EKAuthorizationStatus
    private let requestPermission: (@escaping (Bool) -> Void) -> Void
    private let isEnabled: () -> Bool

    init(authorizationStatus: @escaping () -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: .reminder) },
         isEnabled: @escaping () -> Bool = { Prefs.bool(Prefs.remindersEnabled) },
         requestPermission: ((@escaping (Bool) -> Void) -> Void)? = nil) {
        self.authorizationStatus = authorizationStatus
        self.isEnabled = isEnabled
        let store = self.store
        self.requestPermission = requestPermission ?? { completion in
            if #available(macOS 14.0, *) {
                store.requestFullAccessToReminders { ok, _ in completion(ok) }
            } else {
                store.requestAccess(to: .reminder) { ok, _ in completion(ok) }
            }
        }
    }

    func start() {
        guard isEnabled() else { stop(); return }
        guard timer == nil, !requestingAccess else { return }
        let status = authorizationStatus()
        guard status != .notDetermined else { requestAccess(); return }
        guard status != .denied, status != .restricted else { return }
        if #available(macOS 14.0, *), status != .fullAccess { return }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        UserDefaults.standard.removeObject(forKey: Self.checkedKey)
        onActive?([])
    }

    static var authorized: Bool {
        let s = EKEventStore.authorizationStatus(for: .reminder)
        if #available(macOS 14.0, *) { return s == .fullAccess }
        return s == .authorized
    }

    private func requestAccess() {
        requestingAccess = true
        requestPermission { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                self.requestingAccess = false
                if ok { self.start() }
            }
        }
    }

    private func tick() {
        store.fetchReminders(matching: store.predicateForReminders(in: nil)) { [weak self] list in
            Task { @MainActor in
                guard let self, self.isEnabled(), self.timer != nil else { return }
                let now = Date(), checked = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date
                var alive = Set<String>(), fresh: [PendingAlert] = []
                for r in list ?? [] where !r.isCompleted {
                    guard let due = r.dueDateComponents?.date else { continue }
                    // Срок входит в ключ: у повторяющегося напоминания он каждый раз новый.
                    let alert = PendingAlert.reminder(r.calendarItemIdentifier + "|\(Int(due.timeIntervalSince1970))",
                                                      title: r.title?.isEmpty == false ? r.title : tr("Напоминание", "Reminder"), date: due, allDay: r.dueDateComponents?.hour == nil)
                    alive.insert(alert.id)
                    if Self.isDue(due, now: now, checked: checked), self.shown.insert(alert.id).inserted { fresh.append(alert) }
                }
                self.onActive?(alive)
                fresh.sorted { $0.date < $1.date }.forEach { self.onDue?($0) }
                self.shown.formIntersection(alive)
                UserDefaults.standard.set(Array(self.shown), forKey: Self.shownKey)
                UserDefaults.standard.set(now, forKey: Self.checkedKey)
            }
        }
    }
}
