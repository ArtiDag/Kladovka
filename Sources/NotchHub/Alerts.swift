import Combine
import SwiftUI

/// Напоминание, встреча или закончившийся таймер, на которые ещё не ответили.
struct PendingAlert: Identifiable, Equatable, Codable {
    enum Source: String, Codable { case note, reminder, meeting, timer }
    var id: String
    var source: Source
    var title: String
    var date: Date
    var allDay = false
    var link: URL?
    var note: UUID?
    var snoozedUntil: Date?
    var minutes: Int?        // таймер: на сколько был заведён
    var afterBreak: Bool?    // таймер: закончился перерыв «Помодоро»

    /// Через 10 минут после начала звать на встречу уже поздно.
    static let meetingLimit: TimeInterval = 600
    var expires: Date? { source == .meeting ? date.addingTimeInterval(Self.meetingLimit) : nil }

    var icon: String { source == .meeting ? "calendar" : source == .timer ? "timer" : "bell.fill" }
    var tint: Color { source == .meeting ? Theme.silver : Theme.orange }

    func subtitle(at now: Date) -> String {
        if source == .meeting {
            let left = date.timeIntervalSince(now)
            return (left > 60 ? Fmt.until(date, now: now) : left > -60 ? tr("Начинается", "Starting") : tr("Уже идёт", "In progress")) + " · " + Fmt.time(date)
        }
        let late = !allDay && now.timeIntervalSince(date) > 120
        if source == .timer {
            let what = afterBreak == true ? tr("Начнём следующий круг?", "Ready for the next round?") : tr("Таймер на \(minutes ?? 0) мин", "\(minutes ?? 0)-minute timer")
            return what + (late ? tr(" · с \(Fmt.time(date))", " · since \(Fmt.time(date))") : "")
        }
        return tr("Напоминание", "Reminder") + (late ? ", " + ReminderParser.label(date) : "")
    }

    static func meeting(_ m: Meeting) -> Self { Self(id: "meeting-" + m.id, source: .meeting, title: m.title, date: m.start, link: m.link) }
    static let timerID = "timer"
    static func timer(_ done: FocusTimer.Finished) -> Self {
        Self(id: timerID, source: .timer, title: done.phase == .rest ? tr("Перерыв окончен", "Break is over") : tr("Время вышло", "Time's up"),
             date: done.date, minutes: done.minutes, afterBreak: done.phase == .rest)
    }
    static func reminder(_ key: String, title: String, date: Date, allDay: Bool) -> Self {
        Self(id: "reminder-" + key, source: .reminder, title: title, date: date, allDay: allDay)
    }
}

/// Всё, что ждёт ответа. Заметки хранят это у себя, напоминания Apple, встречи и таймер — здесь.
@MainActor
final class AlertCenter: ObservableObject {
    static let key = "pendingAlerts.v1"
    @Published private var stored: [PendingAlert] = [] { didSet { if stored != oldValue { save() } } }
    /// Пришли, но карточку ещё не видели: чёлка была занята или экран заблокирован.
    private(set) var unshown: Set<String> = []
    var onArrive: (@MainActor () -> Void)?

    private let notes: NotesStore
    private let defaults: UserDefaults
    private let now: () -> Date
    private var timer: Timer?
    private var notesObservation: AnyCancellable?

    init(notes: NotesStore, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.notes = notes
        self.defaults = defaults
        self.now = now
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([PendingAlert].self, from: data) { stored = saved }
        unshown = Set(pending.map(\.id))   // не ответили до перезапуска — покажем снова
        notesObservation = notes.$notes.map { $0.filter { $0.waitingSince != nil }.map { [$0.id.uuidString, $0.text, "\($0.waitingSince!)"] } }
            .removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        schedule()
    }

    /// Новые сверху; встреча впереди напоминаний — она вот-вот начнётся.
    var pending: [PendingAlert] {
        let current = now()
        let mine = notes.notes.compactMap { n in n.waitingSince.map { PendingAlert(id: "note-" + n.id.uuidString, source: .note, title: n.text.replacingOccurrences(of: "\n", with: " "), date: $0, note: n.id) } }
        return (mine + stored.filter { ($0.snoozedUntil ?? .distantPast) <= current && ($0.expires ?? .distantFuture) > current }).sorted { $0.date > $1.date }
    }
    /// Что показать: сперва ещё не виденное.
    var next: PendingAlert? { let all = pending; return all.first { unshown.contains($0.id) } ?? all.first }
    var hasUnshown: Bool { !unshown.isEmpty && pending.contains { unshown.contains($0.id) } }
    func contains(_ id: String) -> Bool { pending.contains { $0.id == id } }

    func arrived(notes ids: [UUID]) { arrive(ids.map { "note-" + $0.uuidString }) }
    func arrived(_ alert: PendingAlert) {
        stored.removeAll { $0.id == alert.id }
        stored.append(alert)
        arrive([alert.id])
    }
    private func arrive(_ ids: [String]) {
        unshown.formUnion(ids)
        schedule()
        onArrive?()
    }

    func shown() { unshown = [] }
    func showAgain(_ id: String) { unshown.insert(id) }

    /// Ответили: карточка и колокольчик больше не нужны.
    func answer(_ id: String) { remove(id, seen: true) }
    /// Время карточки вышло, а держать её не просили: у заметки остаётся число на значке.
    func expire(_ id: String) { remove(id, seen: false) }
    private func remove(_ id: String, seen: Bool) {
        unshown.remove(id)
        stored.removeAll { $0.id == id }
        if let note = pending.first(where: { $0.id == id })?.note { notes.answered([note], seen: seen) }
        schedule()
    }

    func snooze(_ alert: PendingAlert, until: Date) {
        unshown.remove(alert.id)
        if let note = alert.note { notes.snooze([note], until: until); return }
        var later = alert
        later.snoozedUntil = until
        stored.removeAll { $0.id == alert.id }
        stored.append(later)
        schedule()
    }

    /// Встречу отменили, напоминание выполнили на телефоне — ждать больше нечего.
    func keep(_ source: PendingAlert.Source, ids: Set<String>) {
        let kept = stored.filter { $0.source != source || ids.contains($0.id) }
        if kept != stored { stored = kept; unshown.formIntersection(pending.map(\.id)) }
    }

    /// Отложенное возвращается, прошедшие встречи уходят.
    func check() {
        let current = now()
        let back = stored.filter { $0.snoozedUntil.map { $0 <= current } ?? false }.map(\.id)
        let left = stored.filter { ($0.expires ?? .distantFuture) > current }.map { a -> PendingAlert in
            var a = a
            if back.contains(a.id) { a.snoozedUntil = nil }
            return a
        }
        if left != stored { stored = left; unshown.formIntersection(Set(pending.map(\.id)).union(back)) }
        if back.isEmpty { schedule() } else { arrive(back) }
    }

    private func schedule() {
        timer?.invalidate(); timer = nil
        guard let next = stored.compactMap({ $0.snoozedUntil ?? $0.expires }).min() else { return }
        // Не дальше полуминуты: после сна Mac длинный таймер опаздывает.
        let t = Timer(timeInterval: min(max(next.timeIntervalSince(now()), 0.2), 30), repeats: false) { [weak self] _ in Task { @MainActor in self?.check() } }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    /// Встречи не храним: календарь сам напомнит о них после перезапуска.
    private func save() {
        let kept = stored.filter { $0.source != .meeting }
        if kept.isEmpty { defaults.removeObject(forKey: Self.key) } else if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: Self.key) }
    }
}
