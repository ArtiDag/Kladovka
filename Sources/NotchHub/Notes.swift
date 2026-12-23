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

// MARK: - Время из текста заметки

/// «Позвонить в 15:00», «завтра в 9 утра», «через 20 минут», «в пятницу», «25 декабря».
enum ReminderParser {
    static func date(in text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? { schedule(in: text, now: now, calendar: calendar)?.date }

    static func schedule(in text: String, now: Date = Date(), calendar: Calendar = .current) -> (date: Date, repeats: ReminderRepeat?)? {
        let s = " " + text.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "\n", with: " ") + " "
        guard case (var rule, let hour)? = repeats(in: s) else { return single(s, now: now, calendar: calendar).map { ($0, nil) } }
        if rule.unit == .minute || rule.unit == .hour { return rule.next(after: now, from: now, calendar: calendar).map { ($0, rule) } }
        let t = time(in: s) ?? dayTime(in: s) ?? (hour, 0)
        let today = calendar.startOfDay(for: now)
        func at(_ d: Date?) -> Date? { d.flatMap { calendar.date(bySettingHour: t.h, minute: t.m, second: 0, of: $0) } }
        let first: Date?
        if rule.unit == .day || !rule.weekdays.isEmpty {
            first = (0...7).lazy.compactMap { k in at(calendar.date(byAdding: .day, value: k, to: today)) }
                .first { $0 > now && (rule.weekdays.isEmpty || rule.weekdays.contains(calendar.component(.weekday, from: $0))) }
        } else {
            let unit: Calendar.Component = rule.unit == .week ? .weekOfYear : rule.unit == .month ? .month : .year
            first = single(s, now: now, calendar: calendar) ?? at(calendar.date(byAdding: unit, value: 1, to: today))
        }
        guard let first else { return nil }
        if rule.unit == .week, rule.step > 1 { rule.weekdays = [] }   // «каждую вторую пятницу»: день задан первой датой
        if rule.unit == .week, rule.weekdays.isEmpty, rule.step == 1 { rule.weekdays = [calendar.component(.weekday, from: first)] }
        if rule.unit == .month { rule.day = calendar.component(.day, from: first) }
        return (first, rule)
    }

    /// Повтор и час по умолчанию.
    private static func repeats(in s: String) -> (ReminderRepeat, Int)? {
        let l = "(?<![а-яa-z])", r = "(?![а-яa-z])"
        if match(l + #"(?:по\s+будн[а-я]+|кажд[а-я]+\s+(?:будн[а-я]+|рабоч[а-я]+)(?:\s+день)?|every\s+weekday|on\s+weekdays)"# + r, s) != nil { return (.init(unit: .week, weekdays: ReminderRepeat.workdays), 9) }
        if match(l + #"(?:по\s+выходным|кажд[а-я]+\s+выходн[а-я]+|every\s+weekend|on\s+weekends)"# + r, s) != nil { return (.init(unit: .week, weekdays: ReminderRepeat.weekend), 9) }
        // «каждый вторник и четверг», «по средам, пятницам»
        func list(_ day: String) -> String { "(" + day + #"(?:(?:\s*,\s*(?:и\s+|and\s+)?|\s+и\s+|\s+and\s+)(?:кажд[а-я]+\s+|every\s+)?"# + day + ")*)" }
        let one = "(?:понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)", many = "(?:понедельник|вторник|сред|четверг|пятниц|суббот|воскресень)[ая]м"
        let en = "(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?"
        let stems = [["воскресен", "sunday"], ["понедельник", "monday"], ["вторник", "tuesday"], ["сред", "wednesday"], ["четверг", "thursday"], ["пятниц", "friday"], ["суббот", "saturday"]]
        if let day = (match(l + #"кажд[а-я]+\s+втор(?:ой|ую|ое)\s+("# + one + ")" + r, s) ?? match(l + #"every\s+(?:other|second)\s+("# + en + ")" + r, s))?[1],
           let k = stems.firstIndex(where: { $0.contains { day.hasPrefix($0) } }) { return (.init(unit: .week, step: 2, weekdays: [k + 1]), 9) }
        if let days = (match(l + #"кажд[а-я]+\s+"# + list(one) + r, s) ?? match(l + #"по\s+"# + list(many) + r, s) ?? match(l + #"every\s+"# + list(en) + r, s))?[1] {
            return (.init(unit: .week, weekdays: stems.indices.filter { k in stems[k].contains { days.contains($0) } }.map { $0 + 1 }), 9)
        }
        if match(l + #"кажд[а-я]+\s+\d{1,2}(?:\s*-?\s*(?:го|ое|е|ого))?\s+числ"#, s) != nil { return (.init(unit: .month), 9) }
        for (word, unit) in [("ежечасно|hourly", ReminderRepeat.Unit.hour), ("ежедневно|daily", .day), ("еженедельно|weekly", .week), ("ежемесячно|monthly", .month), ("ежегодно|yearly|annually", .year)]
            where match(l + "(?:" + word + ")" + r, s) != nil { return (.init(unit: unit), 9) }
        guard let m = match(l + #"(?:кажд[а-я]+|раз\s+в|every|once\s+an?)\s+(?:(\d{1,3}|два|две|три|четыре|пять|десять|two|three)\s+)?(минут[а-я]*|час(?:а|ов)?|день|дня|дней|сутки|утро|вечер|недел[а-я]*|месяц[а-я]*|год[а-я]*|лет|minutes?|hours?|days?|morning|evening|weeks?|months?|years?)"# + r, s),
              let word = m[2] else { return nil }
        let words = ["два": 2, "две": 2, "two": 2, "три": 3, "three": 3, "четыре": 4, "пять": 5, "десять": 10]
        let step = m[1].flatMap { Int($0) ?? words[$0] } ?? 1
        guard step > 0 else { return nil }
        func has(_ p: String...) -> Bool { p.contains { word.hasPrefix($0) } }
        if has("минут", "minute") { return step >= 5 ? (.init(unit: .minute, step: step), 9) : nil }   // чаще — уже помеха
        if has("час", "hour") { return (.init(unit: .hour, step: step), 9) }
        if has("недел", "week") { return (.init(unit: .week, step: step), 9) }
        if has("месяц", "month") { return (.init(unit: .month, step: step), 9) }
        if has("год", "лет", "year") { return (.init(unit: .year, step: step), 9) }
        return (.init(unit: .day, step: step), has("вечер", "evening") ? 19 : 9)
    }

    private static func single(_ s: String, now: Date, calendar: Calendar) -> Date? {

        // Через сколько
        var dayOffset: Int?, later: Date?
        if match(#"(?<![а-я])через\s+полчаса(?![а-я])|\bin\s+half\s+an\s+hour\b"#, s) != nil { return now.addingTimeInterval(1800) }
        if match(#"(?<![а-я])через\s+полтора\s+часа(?![а-я])"#, s) != nil { return now.addingTimeInterval(5400) }
        let count = #"(\d{1,3}|один|одну|два|две|три|четыре|пять|шесть|семь|восемь|девять|десять|пару|an?|one|two|three|five|ten)"#
        if let m = match(#"(?<![а-я])через\s+(?:"# + count + #"\s+)?(минут[а-я]*|мин|час[а-я]*|день|дня|дней|недел[а-я]*|месяц[а-я]*|год[а-я]*|лет)(?![а-я])"#, s)
            ?? match(#"\bin\s+"# + count + #"\s+(minutes?|mins?|hours?|days?|weeks?|months?|years?)\b"#, s) {
            let words = ["два": 2, "две": 2, "two": 2, "пару": 2, "три": 3, "three": 3, "четыре": 4, "пять": 5, "five": 5,
                         "шесть": 6, "семь": 7, "восемь": 8, "девять": 9, "десять": 10, "ten": 10]
            let n = m[1].flatMap { Int($0) ?? words[$0] } ?? 1
            guard n > 0 else { return nil }
            let unit = m[2] ?? ""
            if unit.hasPrefix("мин") || unit.hasPrefix("min") { return now.addingTimeInterval(Double(n) * 60) }
            if unit.hasPrefix("час") || unit.hasPrefix("hour") { return now.addingTimeInterval(Double(n) * 3600) }
            let year = ["год", "лет", "year"].contains { unit.hasPrefix($0) }
            if year || unit.hasPrefix("месяц") || unit.hasPrefix("month") {
                later = calendar.date(byAdding: year ? .year : .month, value: n, to: calendar.startOfDay(for: now))
            } else { dayOffset = unit.hasPrefix("недел") || unit.hasPrefix("week") ? n * 7 : n }
        }

        // День
        let today = calendar.startOfDay(for: now)
        var day: Date?, weekday = false, dayOfMonth: Int?
        // Точная дата важнее дня недели: «в пятницу 25».
        let monthDay = #"(?<!\d)(\d{1,2})(?:-?(?:го|ое|е|ого))?\s+(январ|феврал|март|апрел|ма[йя]|июн|июл|август|сентябр|октябр|ноябр|декабр)[а-я]*"#
        let weekdayName = #"(?<![а-я])(?:во?\s+|на\s+)?(понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)(?![а-я])"#
        let names = ["воскресенье": 1, "понедельник": 2, "вторник": 3, "среду": 4, "четверг": 5, "пятницу": 6, "субботу": 7,
                     "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7]
        let en = "(monday|tuesday|wednesday|thursday|friday|saturday|sunday)"
        if let later { day = later }
        else if let dayOffset { day = calendar.date(byAdding: .day, value: dayOffset, to: today) }
        else if let m = match(monthDay, s), let d = m[1].flatMap({ Int($0) }), let name = m[2] {
            let months = ["январ", "феврал", "март", "апрел", "ма", "июн", "июл", "август", "сентябр", "октябр", "ноябр", "декабр"]
            // «март» проверяем раньше «ма»: порядок в списке это уже даёт.
            if let month = months.firstIndex(where: { name.hasPrefix($0) }) { day = upcoming(day: d, month: month + 1, year: nil, today: today, calendar: calendar) }
            guard day != nil else { return nil }
        } else if let m = match(#"(?<![\d.])(\d{2})\.(\d{2})(?:\.(20\d{2}))?(?![\d.]*\d)"#, s), match(#"(?:(?<![а-я])[вк]|\bat)\s+\d{2}\.\d{2}(?!\.?\d)"#, s) == nil,
                  let d = m[1].flatMap({ Int($0) }), let month = m[2].flatMap({ Int($0) }) {
            day = upcoming(day: d, month: month, year: m[3].flatMap { Int($0) }, today: today, calendar: calendar)
            if day == nil, (1...12).contains(month) { return nil }   // «30.02»: такой даты нет, а не «завтра»
        } else if let m = match(#"(?<![\d.:])(\d{1,2})(?:\s*-?\s*(?:го|ое|е|ого))?\s+числ[а-я]*"#, s)          // «27 число», «27-го числа»
                    ?? match(#"(?<![\d.:])(\d{1,2})\s*-?\s*(?:го|ого)(?![а-я])"#, s)                        // «27-го»
                    ?? match(#"(?<![а-я])на\s+(\d{1,2})\s*-?\s*(?:е|ое)(?![а-я])"#, s)                      // «на 27-е»
                    ?? match(weekdayName + #",?\s+(\d{1,2})(?![\d:.%]|\s*(?:час|мин|утра|дня|вечера|ночи|шт|руб|₽|-))"#, s).map({ [$0[0], $0[2]] })   // «в пятницу 25»
                    ?? match(#"\b(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)\b"#, s),
                  let d = m[1].flatMap({ Int($0) }) {
            dayOfMonth = d
            day = upcoming(dayOfMonth: d, from: today, calendar: calendar)
            guard day != nil else { return nil }
        }
        else if match(#"(?<![а-я])послезавтра(?![а-я])"#, s) != nil { day = calendar.date(byAdding: .day, value: 2, to: today) }
        else if match(#"(?<![а-я])завтра(?![а-я])|\btomorrow\b"#, s) != nil { day = calendar.date(byAdding: .day, value: 1, to: today) }
        else if match(#"(?<![а-я])сегодня(?![а-я])|\btoday\b"#, s) != nil { day = today }
        else if match(#"(?<![а-я])(?:поза)?вчера(?![а-я])|\byesterday\b"#, s) != nil { return nil }
        else if let name = (match(#"(?<![а-я])(?:во?|на)\s+следующ[а-я]+\s+(понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)(?![а-я])"#, s) ?? match(#"\bnext\s+"# + en + #"\b"#, s))?[1] {
            // Следующая неделя начинается с понедельника.
            let monday = (9 - calendar.component(.weekday, from: now)) % 7
            day = calendar.date(byAdding: .day, value: (monday == 0 ? 7 : monday) + ((names[name] ?? 2) + 5) % 7, to: today)
        }
        else if let name = (match(#"(?<![а-я])(?:во?|на)\s+(?:эт[а-я]+\s+|ближайш[а-я]+\s+)?(понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)(?![а-я])"#, s)
                    ?? match(#"\b(?:on|this)\s+"# + en + #"\b"#, s) ?? match(#"\b"# + en + #"(?=\s+(?:at|morning|afternoon|evening)\b|\s*$)"#, s))?[1] {
            let index = names[name] ?? 1
            day = calendar.date(byAdding: .day, value: (index - calendar.component(.weekday, from: now) + 7) % 7, to: today)
            weekday = true
        }

        let time = time(in: s) ?? (day == nil ? nil : dayTime(in: s))
        guard day != nil || time != nil else { return nil }
        let t = time ?? (9, 0)
        guard let result = calendar.date(bySettingHour: t.h, minute: t.m, second: 0, of: day ?? today) else { return nil }
        if result > now { return result }
        if day == nil { return calendar.date(byAdding: .day, value: 1, to: result) }          // «в 9:00», а уже вечер
        if let dayOfMonth, let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),   // сегодня то же число, но время прошло
           let next = upcoming(dayOfMonth: dayOfMonth, from: tomorrow, calendar: calendar) { return calendar.date(bySettingHour: t.h, minute: t.m, second: 0, of: next) }
        if weekday { return calendar.date(byAdding: .day, value: 7, to: result) }
        return nil   // «сегодня в 8:00», а время прошло
    }

    private static func time(in s: String) -> (h: Int, m: Int)? {
        var time: (h: Int, m: Int)?
        if let m = match(#"(?<![а-я])вечером,?\s+в\s+(\d{1,2})(?:[:.](\d{2}))?(?![\d:.]*\d)"#, s) ?? match(#"\bevening\s+at\s+(\d{1,2})(?::(\d{2}))?(?![\d:])(?!\s*[ap]m)"#, s) {
            time = clock(m[1], m[2], "вечера")   // «завтра вечером в 8»
        } else if let m = match(#"(?<![\d:])(\d{1,2}):(\d{2})(?![\d:])\s*(утра|дня|вечера|ночи|am|pm)?"#, s) {
            time = clock(m[1], m[2], m[3])
        } else if let m = match(#"(?:(?<![а-я])[вк]|\bat)\s+(\d{1,2})\.(\d{2})(?!\.?\d)"#, s) {
            time = clock(m[1], m[2], nil)
        } else if let m = match(#"(?<![а-я])[вк]\s+(\d{1,2})\s+(?:час[а-я]*\s+)?(утра|дня|вечера|ночи)(?![а-я])"#, s) {
            time = clock(m[1], nil, m[2])
        } else if let m = match(#"(?<![а-я])[вк]\s+(\d{1,2})\s+час(?:а|ов)?(?![а-я])"#, s) {
            time = clock(m[1], nil, nil)
        } else if let m = match(#"(?<!\d)(\d{1,2})\s*(am|pm)\b"#, s) {
            time = clock(m[1], nil, m[2])
        } else if match(#"(?<![а-я])в\s+полдень(?![а-я])|\bat\s+noon\b"#, s) != nil { time = (12, 0) }
        else if match(#"(?<![а-я])в\s+полночь(?![а-я])|\bat\s+midnight\b"#, s) != nil { time = (0, 0) }

        return time
    }

    /// Когда день уже назван: «завтра в 18», «в пятницу вечером». Без дня «в 18» может быть чем угодно.
    private static func dayTime(in s: String) -> (h: Int, m: Int)? {
        // «завтра в 5 магазинов», «в 15 кабинете» — не время.
        let thing = #"(?!\s*(?:-?(?:го|ом|ой|ую|м|й)(?![а-я])|[%₽$€]|(?:магазин|кабинет|квартир|комнат|дом|школ|офис|корпус|подъезд|этаж|палат|аудитори|групп|класс|мест|раз|шт|руб|тыс|кг|км|человек|экземпляр|январ|феврал|март|апрел|ма[йя]|июн|июл|август|сентябр|октябр|ноябр|декабр|числ)))"#
        if let m = match(#"(?<![а-я])[вк]\s+(\d{1,2})(?![\d:]|[.,/-]\d)"# + thing, s) ?? match(#"\bat\s+(\d{1,2})(?![\d:]|[.,/-]\d)(?!\s*(?:st|nd|rd|th|[ap]m))"#, s), let h = m[1].flatMap({ Int($0) }) {
            return clock("\(h)", nil, (1...6).contains(h) ? "дня" : nil)   // «завтра в 3» — это день, а не ночь
        }
        if match(#"(?<![а-я])вечером(?![а-я])|\bevening\b"#, s) != nil { return (19, 0) }
        if match(#"(?<![а-я])днем(?![а-я])|\bafternoon\b"#, s) != nil { return (14, 0) }
        return nil
    }

    private static func clock(_ hour: String?, _ minute: String?, _ part: String?) -> (h: Int, m: Int)? {
        let m = minute.map { Int($0) ?? 99 } ?? 0
        guard var h = hour.flatMap({ Int($0) }), (0...23).contains(h), (0...59).contains(m) else { return nil }
        switch part {
        case "вечера", "pm": if h < 12 { h += 12 }
        case "дня": if h < 7 { h += 12 }
        case "утра", "ночи", "am": if h == 12 { h = 0 }
        default: break
        }
        return (h, m)
    }

    /// Ближайшее такое число: в этом месяце или в следующих (31-е есть не везде).
    private static func upcoming(dayOfMonth: Int, from: Date, calendar: Calendar) -> Date? {
        guard (1...31).contains(dayOfMonth) else { return nil }
        if calendar.component(.day, from: from) == dayOfMonth { return from }
        return calendar.nextDate(after: from, matching: DateComponents(day: dayOfMonth, hour: 0, minute: 0), matchingPolicy: .strict)
    }

    private static func upcoming(day: Int, month: Int, year: Int?, today: Date, calendar: Calendar) -> Date? {
        let first = year ?? calendar.component(.year, from: today)
        for y in year == nil ? [first, first + 1] : [first] {
            let parts = DateComponents(year: y, month: month, day: day)
            guard (1...12).contains(month), let date = calendar.date(from: parts), calendar.component(.day, from: date) == day,
                  calendar.component(.month, from: date) == month else { continue }
            if date >= today { return date }
        }
        return nil
    }

    private static func match(_ pattern: String, _ s: String) -> [String?]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    /// «сегодня в 15:00», «завтра в 9:00», «пт, 25 дек. в 9:00».
    static func label(_ date: Date, now: Date = Date()) -> String {
        let c = Lang.calendar, time = Fmt.time(date)
        if c.isDate(date, inSameDayAs: now) { return tr("сегодня в \(time)", "today at \(time)") }
        if let t = c.date(byAdding: .day, value: 1, to: now), c.isDate(date, inSameDayAs: t) { return tr("завтра в \(time)", "tomorrow at \(time)") }
        if let y = c.date(byAdding: .day, value: -1, to: now), c.isDate(date, inSameDayAs: y) { return tr("вчера в \(time)", "yesterday at \(time)") }
        let f = DateFormatter()
        f.locale = Lang.locale
        f.setLocalizedDateFormatFromTemplate(c.isDate(date, equalTo: now, toGranularity: .year) ? "EEEdMMM" : "dMMMy")
        return tr("\(f.string(from: date)) в \(time)", "\(f.string(from: date)) at \(time)")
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

    private let defaults: UserDefaults
    private let now: () -> Date
    private var timer: Timer?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        guard let data = defaults.data(forKey: Self.key) else { return }
        if let saved = try? JSONDecoder().decode([Note].self, from: data) { notes = saved }
        else {
            // Не прочиталось — не затираем: копия остаётся рядом.
            defaults.set(data, forKey: Self.key + ".broken")
            Log.write("Заметки не прочитаны, копия сохранена")
        }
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
        if let data = try? JSONEncoder().encode(notes) { defaults.set(data, forKey: Self.key) }
        schedule()
    }
}
