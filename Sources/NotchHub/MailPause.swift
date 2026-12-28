import AppKit
import SwiftUI

/// Одно письмо или несколько для одной карточки: самое свежее и сколько всего.
struct MailNote {
    var count: Int
    var from: String
    var subject: String
    var boxes: String
    var tint: Color
    var canOpen = true
    var at = Date()
    var open: @MainActor () -> Void
}

/// Письма на паузе: карточек нет, пропущенное придёт одной сводкой, когда пауза кончится.
/// Срок переживает перезапуск. Из писем сохраняется только их число: отправителям и темам в настройках не место.
@MainActor
final class MailPause: ObservableObject {
    @Published private(set) var until: Date?
    private(set) var missed = 0
    private(set) var newest: MailNote?
    /// Сколько пропущено, самое свежее письмо (если известно) и сам ли человек прервал паузу.
    var onEnd: (@MainActor (_ missed: Int, _ newest: MailNote?, _ byHand: Bool) -> Void)?

    private let defaults: UserDefaults
    private let now: () -> Date
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        let saved = defaults.double(forKey: Prefs.mailPausedUntil)
        guard saved > 0 else { return }
        until = Date(timeIntervalSince1970: saved)
        missed = defaults.integer(forKey: Prefs.mailPausedMissed)
    }

    deinit { observers.forEach { $0.0.removeObserver($0.1) } }

    /// Вызывается, когда `onEnd` уже подключён: пауза могла кончиться, пока Кладовка была закрыта.
    func start() {
        guard observers.isEmpty else { return }
        // Таймер во сне стоит, поэтому после пробуждения и перевода часов сверяемся со временем.
        for (center, name) in [(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification), (.default, .NSSystemClockDidChange)] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.check() }
            }))
        }
        check()
    }

    var isActive: Bool { until.map { now() < $0 } ?? false }

    func pause(until date: Date) {
        until = date
        save()
        schedule()
    }

    func collect(_ note: MailNote) {
        missed += note.count
        newest = note
        save()
    }

    /// Карточки, которые ждали очереди, когда нажали «Пауза»: чьи они, уже не разбираем.
    func collect(waiting count: Int) {
        guard count > 0 else { return }
        missed += count
        save()
    }

    func resume() { if until != nil { finish(byHand: true) } }

    /// Уведомления выключили совсем: сводка не нужна.
    func cancel() { _ = clear() }

    func check() {
        guard let until else { return }
        if now() >= until { finish(byHand: false) } else { schedule() }
    }

    private func finish(byHand: Bool) {
        let (count, note) = clear()
        if count > 0 { onEnd?(count, note, byHand) }
    }

    private func clear() -> (Int, MailNote?) {
        defer { until = nil; missed = 0; newest = nil; timer?.invalidate(); timer = nil; save() }
        return (missed, newest)
    }

    private func schedule() {
        timer?.invalidate()
        guard let until else { return }
        let next = Timer(timeInterval: max(until.timeIntervalSince(now()), 0.1), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        next.tolerance = 2
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func save() {
        if let until {
            defaults.set(until.timeIntervalSince1970, forKey: Prefs.mailPausedUntil)
            defaults.set(missed, forKey: Prefs.mailPausedMissed)
        } else if defaults.object(forKey: Prefs.mailPausedUntil) != nil {
            defaults.removeObject(forKey: Prefs.mailPausedUntil)
            defaults.removeObject(forKey: Prefs.mailPausedMissed)
        }
    }

    /// После полуночи «до завтра» — это ближайшее утро, а не сутки с лишним.
    static func isNight(_ now: Date, calendar: Calendar = .current) -> Bool { calendar.component(.hour, from: now) < 5 }
    static func morning(_ now: Date = Date(), calendar: Calendar = .current) -> Date {
        if isNight(now, calendar: calendar), let today = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now) { return today }
        return NotesStore.tomorrowMorning(now, calendar: calendar)
    }
    nonisolated static func title(until: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(until, inSameDayAs: now)
            ? tr("Пауза до \(Fmt.time(until))", "Paused until \(Fmt.time(until))")
            : tr("Пауза до завтра, \(Fmt.time(until))", "Paused until tomorrow, \(Fmt.time(until))")
    }
}

/// Приходят ли письма прямо сейчас, а если нет — почему. Первая строка в меню конверта.
enum MailState: Equatable {
    case arriving, paused(Date), off, closed, denied, noDiskAccess, failing

    static func of(enabled: Bool, notify: Bool, pausedUntil: Date?, own: [Bool], fromMail: Bool, mailRunning: Bool,
                   mailError: AppleMail.Failure?, fromCache: Bool, cacheDenied: Bool = false) -> MailState {
        guard enabled, notify else { return .off }
        if let pausedUntil { return .paused(pausedUntil) }
        if own.contains(true) { return .arriving }        // хотя бы один свой ящик отвечает
        guard fromMail || fromCache else { return own.isEmpty ? .arriving : .failing }
        guard mailRunning else { return .closed }
        if fromCache, !cacheDenied { return .arriving }
        guard fromMail else { return .noDiskAccess }
        switch mailError {
        case .denied: return .denied
        case .failed: return .failing
        case .closed, nil: return .arriving               // только что открыли, проверка вот-вот пройдёт
        }
    }

    var isSilent: Bool { if case .paused = self { return true }; return self == .off }

    func title(now: Date = Date()) -> String {
        switch self {
        case .arriving: return tr("Письма приходят", "New emails are shown")
        case .paused(let until): return MailPause.title(until: until, now: now)
        case .off: return tr("Уведомления выключены", "Notifications are off")
        case .closed: return tr("«Почта» закрыта, письма не приходят", "Mail is closed, no new emails")
        case .denied: return tr("macOS не разрешает читать «Почту»", "macOS doesn't allow reading Mail")
        case .noDiskAccess: return tr("Нет доступа к уведомлениям «Почты»", "No access to Mail notifications")
        case .failing: return tr("Почта не отвечает", "Mail doesn't respond")
        }
    }
}
