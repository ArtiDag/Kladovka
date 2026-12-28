import Foundation

struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var created: Date
    var remindAt: Date?
    var fired = false   // уже напомнили
    var seen = true     // сработавшее напоминание видели в списке
    // Необязательные: в заметках, сохранённых прежними версиями, этих полей нет.
    var pinned: Bool?
    var repeats: ReminderRepeat?
    var waitingSince: Date?   // напомнили и ждём ответа; время — когда был срок
    var snoozedUntil: Date?   // отложенный повтор; сам график при этом не сдвигается

    /// Когда напомнить в следующий раз.
    var due: Date? { [snoozedUntil, fired ? nil : remindAt].compactMap { $0 }.min() }
}

/// «Каждый понедельник», «по будням», «каждые 2 дня», «каждый месяц».
struct ReminderRepeat: Codable, Equatable {
    enum Unit: String, Codable { case minute, hour, day, week, month, year }
    var unit: Unit
    var step = 1
    var weekdays: [Int] = []   // 1 — воскресенье; только для недели
    var day: Int?              // число месяца: 31-е не должно «сползти» после февраля

    static let workdays = [2, 3, 4, 5, 6], weekend = [1, 7]

    func next(after now: Date, from base: Date, calendar: Calendar = .current) -> Date? {
        if unit == .minute || unit == .hour {
            let seconds = Double(step) * (unit == .minute ? 60 : 3600)
            return base.addingTimeInterval(max(1, (now.timeIntervalSince(base) / seconds).rounded(.down) + 1) * seconds)
        }
        let time = calendar.dateComponents([.hour, .minute], from: base)
        func at(_ d: Date) -> Date? { calendar.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: d) }
        if unit == .week, step == 1, !weekdays.isEmpty {
            let start = calendar.startOfDay(for: max(now, base))
            for k in 0...8 {
                guard let d = calendar.date(byAdding: .day, value: k, to: start).flatMap(at) else { continue }
                if d > now, d > base, weekdays.contains(calendar.component(.weekday, from: d)) { return d }
            }
            return nil
        }
        let parts = calendar.dateComponents([.day, .month, .year], from: base, to: max(now, base))
        let passed: Int
        switch unit {
        case .day, .week: passed = (calendar.dateComponents([.day], from: base, to: max(now, base)).day ?? 0) / (unit == .week ? 7 : 1)
        case .month: passed = (parts.year ?? 0) * 12 + (parts.month ?? 0)
        default: passed = parts.year ?? 0
        }
        for k in max(1, passed / step)...(max(1, passed / step) + 3) {
            let date: Date?
            switch unit {
            case .week: date = calendar.date(byAdding: .day, value: 7 * k * step, to: base)
            case .month:
                date = calendar.dateInterval(of: .month, for: base).flatMap { calendar.date(byAdding: .month, value: k * step, to: $0.start) }.flatMap { first in
                    let last = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
                    return calendar.date(byAdding: .day, value: min(day ?? calendar.component(.day, from: base), last) - 1, to: first)
                }
            case .year: date = calendar.date(byAdding: .year, value: k * step, to: base)
            default: date = calendar.date(byAdding: .day, value: k * step, to: base)
            }
            if let d = date.flatMap(at), d > now, d > base { return d }
        }
        return nil
    }

    /// «каждый понедельник в 10:00», «по будням в 9:00», «каждый месяц, 5-го в 9:00».
    func label(_ date: Date) -> String {
        let c = Lang.calendar, time = Fmt.time(date)
        func every(_ one: (String, String), _ few: String, _ many: String, _ en: String) -> String {
            if step == 1 { return tr(one.0, one.1) }
            let few1 = (2...4).contains(step % 10) && !(12...14).contains(step % 100)
            return tr("каждые \(step) \(few1 ? few : many)", "every \(step) \(en)")
        }
        let what: String
        switch unit {
        case .minute: return every(("каждую минуту", "every minute"), "минуты", "минут", "minutes")
        case .hour: return every(("каждый час", "every hour"), "часа", "часов", "hours")
        case .day: what = every(("каждый день", "every day"), "дня", "дней", "days")
        case .week where step > 1: what = every(("", ""), "недели", "недель", "weeks")
        case .week:
            let days = weekdays.isEmpty ? [c.component(.weekday, from: date)] : weekdays
            if Set(days) == Set(Self.workdays) { what = tr("по будням", "on weekdays") }
            else if Set(days) == Set(Self.weekend) { what = tr("по выходным", "on weekends") }
            else if days.count == 1 {
                let ru = ["каждое воскресенье", "каждый понедельник", "каждый вторник", "каждую среду", "каждый четверг", "каждую пятницу", "каждую субботу"]
                let en = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
                what = tr(ru[days[0] - 1], "every " + en[days[0] - 1])
            } else {
                let ru = ["вс", "пн", "вт", "ср", "чт", "пт", "сб"], en = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                what = days.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }.map { tr(ru[$0 - 1], en[$0 - 1]) }.joined(separator: ", ")
            }
        case .month:
            let d = day ?? c.component(.day, from: date)
            what = every(("каждый месяц, \(d)-го", "monthly on day \(d)"), "месяца", "месяцев", "months")
        case .year: what = every(("каждый год, ", "yearly, "), "года", "лет", "years") + (step == 1 ? date.formatted(.dateTime.locale(Lang.locale).day().month(.abbreviated)) : "")
        }
        return what + tr(" в ", " at ") + time
    }
}

// MARK: - Хранилище

@MainActor
final class NotesStore: ObservableObject {
    static let key = "quickNotes.v1"
    @Published private(set) var notes: [Note] = []
    /// Возвращает false, если показать сейчас нельзя (экран заблокирован, режим показа): попробуем позже.
    var onDue: (@MainActor ([Note]) -> Bool)?

    /// Отметили как сработавшие и ждущие ответа.
    var onFired: (@MainActor ([UUID]) -> Void)?

    /// Внутренняя копия на случай, если настройки macOS испортятся или пропадут. Это зеркало, а не история:
    /// стёрли заметку — её нет и здесь. Включает только само приложение, поэтому проверки чужие заметки не трогают.
    static var backup: URL?

    private let defaults: UserDefaults
    private let now: () -> Date
    private let backup: URL?
    private var timer: Timer?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init, backup: URL? = nil) {
        self.defaults = defaults
        self.now = now
        let backup = backup ?? Self.backup
        self.backup = backup
        let data = defaults.data(forKey: Self.key)
        if let data, let saved = try? JSONDecoder().decode([Note].self, from: data) {
            notes = saved
            if let backup, !FileManager.default.fileExists(atPath: backup.path) { mirror(data) }
            return
        }
        if let data {
            // Не прочиталось — не затираем: копия остаётся рядом.
            defaults.set(data, forKey: Self.key + ".broken")
            Log.write("Заметки не прочитаны, копия сохранена")
        }
        guard let backup, let copy = try? Data(contentsOf: backup), let saved = try? JSONDecoder().decode([Note].self, from: copy), !saved.isEmpty else { return }
        notes = saved
        defaults.set(copy, forKey: Self.key)
        Log.write("Заметки восстановлены из внутренней копии: \(saved.count)")
    }

    private func mirror(_ data: Data) {
        guard let backup else { return }
        do {
            try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: backup, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        } catch { Log.write("Внутренняя копия заметок не записалась: \((error as NSError).code)") }
    }

    var unseen: Int { notes.filter { !$0.seen }.count }
    /// Закреплённые сверху, остальное — от новых к старым.
    var listed: [Note] { notes.filter { $0.pinned == true } + notes.filter { $0.pinned != true } }
    func togglePin(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].pinned = notes[i].pinned == true ? nil : true
        save()
    }

    @discardableResult func add(_ text: String, remindAt: Date? = nil, repeats: ReminderRepeat? = nil) -> Note? {
        guard !text.trimmed.isEmpty else { return nil }
        let note = Note(text: text.trimmed, created: now(), remindAt: remindAt, repeats: remindAt == nil ? nil : repeats)
        notes.insert(note, at: 0)
        save()
        return note
    }

    func update(_ id: UUID, text: String, remindAt: Date?, repeats: ReminderRepeat? = nil) {
        guard let i = notes.firstIndex(where: { $0.id == id }), !text.trimmed.isEmpty else { return }
        notes[i].text = text.trimmed
        notes[i].repeats = remindAt == nil ? nil : repeats
        if notes[i].remindAt != remindAt { notes[i].remindAt = remindAt; notes[i].snoozedUntil = nil; notes[i].waitingSince = nil; notes[i].fired = false; notes[i].seen = true }
        save()
    }

    func remove(_ id: UUID) { notes.removeAll { $0.id == id }; save() }
    func removeAll() { notes = []; save() }
    func restore(_ old: [Note]) { notes = old; save() }

    func cancelReminder(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].remindAt = nil; notes[i].waitingSince = nil; notes[i].repeats = nil; notes[i].snoozedUntil = nil; notes[i].fired = false; notes[i].seen = true
        save()
    }

    static func tomorrowMorning(_ now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: 1, to: now).flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) } ?? now.addingTimeInterval(86_400)
    }

    func snooze(_ ids: [UUID], until: Date) {
        for i in notes.indices where ids.contains(notes[i].id) {
            if notes[i].repeats != nil { notes[i].snoozedUntil = until } else { notes[i].remindAt = until }
            notes[i].fired = false; notes[i].seen = true; notes[i].waitingSince = nil
        }
        save()
    }

    func answered(_ ids: [UUID], seen: Bool) {
        for i in notes.indices where ids.contains(notes[i].id) { notes[i].waitingSince = nil; if seen { notes[i].seen = true } }
        save()
    }

    func markSeen() {
        guard unseen > 0 else { return }
        for i in notes.indices { notes[i].seen = true }
        save()
    }

    func start() { check() }
    func stop() { timer?.invalidate(); timer = nil }

    /// Проверка срока. Таймер ставится не дальше полуминуты: после сна Mac длинный таймер опаздывает.
    func check() {
        let current = now()
        let due = notes.filter { $0.due.map { $0 <= current } ?? false }
        if !due.isEmpty, onDue?(due) == true {
            for i in notes.indices where due.contains(where: { $0.id == notes[i].id }) {
                notes[i].seen = false
                notes[i].waitingSince = notes[i].due
                if let s = notes[i].snoozedUntil, s <= current { notes[i].snoozedUntil = nil }
                guard let time = notes[i].remindAt, time <= current else { continue }
                // Повтор сразу встаёт на следующий раз; пропущенные, пока Mac спал, не копятся.
                if let next = notes[i].repeats?.next(after: current, from: time) { notes[i].remindAt = next } else { notes[i].fired = true }
            }
            save()
            onFired?(due.map(\.id))
            return
        }
        schedule()
    }

    private func schedule() {
        timer?.invalidate(); timer = nil
        guard onDue != nil, let next = notes.compactMap(\.due).min() else { return }
        let left = next.timeIntervalSince(now())
        let t = Timer(timeInterval: left <= 0 ? 15 : min(max(left, 0.2), 30), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(notes) { defaults.set(data, forKey: Self.key); mirror(data) }
        schedule()
    }
}
