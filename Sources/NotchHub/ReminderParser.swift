import Foundation

/// Время из текста заметки: «Позвонить в 15:00», «завтра в 9 утра», «через 1 час 20 минут», «в пт в полшестого»,
/// «5 янв в 10», «March 5 at 10am», «12/31 at 11pm». Непонятное не угадываем: лучше без напоминания, чем не в тот день.
enum ReminderParser {
    static func date(in text: String, now: Date = Date(), calendar: Calendar = .current, monthFirst: Bool? = nil) -> Date? {
        schedule(in: text, now: now, calendar: calendar, monthFirst: monthFirst)?.date
    }

    /// `monthFirst` — как читать «1/5»: по-американски (5 января) или день впереди (1 мая). nil — по языку и региону.
    static func schedule(in text: String, now: Date = Date(), calendar: Calendar = .current, monthFirst: Bool? = nil) -> (date: Date, repeats: ReminderRepeat?)? {
        let s = " " + text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: #"[\n\t\u{00A0}\u{202F}]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "’", with: "'") + " "
        let american = monthFirst ?? usesMonthFirst
        guard case (var rule, let hour)? = repeats(in: s) else { return single(s, now: now, calendar: calendar, monthFirst: american).map { ($0, nil) } }
        if rule.unit == .minute || rule.unit == .hour { return rule.next(after: now, from: now, calendar: calendar).map { ($0, rule) } }
        let t = time(in: s) ?? dayTime(in: s) ?? Clock(h: hour, m: 0)
        let today = calendar.startOfDay(for: now)
        func at(_ d: Date?) -> Date? { d.flatMap { calendar.date(bySettingHour: t.h, minute: t.m, second: 0, of: $0) } }
        let first: Date?
        if rule.unit == .day || !rule.weekdays.isEmpty {
            first = (0...7).lazy.compactMap { k in at(calendar.date(byAdding: .day, value: k, to: today)) }
                .first { $0 > now && (rule.weekdays.isEmpty || rule.weekdays.contains(calendar.component(.weekday, from: $0))) }
        } else {
            let unit: Calendar.Component = rule.unit == .week ? .weekOfYear : rule.unit == .month ? .month : .year
            first = single(s, now: now, calendar: calendar, monthFirst: american) ?? at(calendar.date(byAdding: unit, value: 1, to: today))
        }
        guard let first else { return nil }
        if rule.unit == .week, rule.step > 1 { rule.weekdays = [] }   // «каждую вторую пятницу»: день задан первой датой
        if rule.unit == .week, rule.weekdays.isEmpty, rule.step == 1 { rule.weekdays = [calendar.component(.weekday, from: first)] }
        if rule.unit == .month { rule.day = calendar.component(.day, from: first) }
        return (first, rule)
    }

    private static var usesMonthFirst: Bool {
        guard !Lang.isRussian else { return false }
        return DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: .current)?.first == "M"
    }

    // MARK: Повторы

    /// Повтор и час по умолчанию.
    private static func repeats(in s: String) -> (ReminderRepeat, Int)? {
        let l = "(?<![а-яa-z])", r = "(?![а-яa-z])"
        if match(l + #"(?:по\s+будн[а-я]+|кажд[а-я]+\s+(?:будн[а-я]+|рабоч[а-я]+)(?:\s+день)?|every\s+weekday|on\s+weekdays)"# + r, s) != nil { return (.init(unit: .week, weekdays: ReminderRepeat.workdays), 9) }
        if match(l + #"(?:по\s+выходным|кажд[а-я]+\s+выходн[а-я]+|every\s+weekend|on\s+weekends)"# + r, s) != nil { return (.init(unit: .week, weekdays: ReminderRepeat.weekend), 9) }
        // «каждый вторник и четверг», «по средам, пятницам», «по пн и ср»
        func list(_ day: String) -> String { "(" + day + #"(?:(?:\s*,\s*(?:и\s+|and\s+)?|\s+и\s+|\s+and\s+)(?:кажд[а-я]+\s+|every\s+)?"# + day + ")*)" }
        let short = "пн|вт|ср|чт|пт|сб|вс"
        let one = "(?:понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье|" + short + ")"
        let many = "(?:(?:понедельник|вторник|сред|четверг|пятниц|суббот|воскресень)[ая]м|" + short + ")"
        let en = "(?:(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?|mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)"
        let stems = [["воскресен", "вс", "sun"], ["понедельник", "пн", "mon"], ["вторник", "вт", "tue"], ["сред", "ср", "wed"],
                     ["четверг", "чт", "thu"], ["пятниц", "пт", "fri"], ["суббот", "сб", "sat"]]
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
        let step = m[1].flatMap(number).map(Int.init) ?? 1
        guard step > 0 else { return nil }
        func has(_ p: String...) -> Bool { p.contains { word.hasPrefix($0) } }
        if has("минут", "minute") { return step >= 5 ? (.init(unit: .minute, step: step), 9) : nil }   // чаще — уже помеха
        if has("час", "hour") { return (.init(unit: .hour, step: step), 9) }
        if has("недел", "week") { return (.init(unit: .week, step: step), 9) }
        if has("месяц", "month") { return (.init(unit: .month, step: step), 9) }
        if has("год", "лет", "year") { return (.init(unit: .year, step: step), 9) }
        return (.init(unit: .day, step: step), has("вечер", "evening") ? 19 : 9)
    }

    // MARK: Один раз

    /// Как понимать найденный день, если его время сегодня уже прошло.
    private enum Kind { case date, ofMonth(Int), weekday, weekend, today }

    private static func single(_ s: String, now: Date, calendar: Calendar, monthFirst: Bool) -> Date? {
        if let seconds = duration(in: s) { return seconds > 0 ? now.addingTimeInterval(seconds) : nil }

        let today = calendar.startOfDay(for: now)
        var day: Date?, kind = Kind.date
        switch self.day(in: s, today: today, now: now, calendar: calendar, monthFirst: monthFirst) {
        case .invalid: return nil          // «30.02», «вчера»: такого дня нет, а не «завтра»
        case .found(let d, let k): day = d; kind = k
        case .none: break
        }

        let time = time(in: s) ?? (day == nil ? nil : dayTime(in: s))
        guard day != nil || time != nil else { return nil }
        let t = time ?? Clock(h: 9, m: 0)
        func at(_ d: Date) -> Date? { calendar.date(bySettingHour: t.h, minute: t.m, second: 0, of: d) }
        guard let day else {
            guard let result = at(today) else { return nil }
            return result > now ? result : calendar.date(byAdding: .day, value: 1, to: today).flatMap(at)   // «в 9:00», а уже вечер
        }
        if case .weekend = kind {
            return (0...7).lazy.compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
                .filter { ReminderRepeat.weekend.contains(calendar.component(.weekday, from: $0)) }.compactMap(at).first { $0 > now }
        }
        guard let result = at(day) else { return nil }
        if result > now { return result }
        switch kind {
        case .ofMonth(let number):   // сегодня то же число, но время прошло
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
            return upcoming(dayOfMonth: number, from: tomorrow, calendar: calendar).flatMap(at)
        case .weekday: return calendar.date(byAdding: .day, value: 7, to: day).flatMap(at)
        case .today where t.night: return calendar.date(byAdding: .day, value: 1, to: day).flatMap(at)   // «сегодня ночью в 2» — это уже завтра
        default: return nil   // «сегодня в 8:00», а время прошло
        }
    }

    // MARK: Через сколько

    /// «через 20 минут», «через 1 час 20 минут», «через полтора часа», «in 2 hours and 30 minutes». Дни и месяцы — в `day`.
    private static func duration(in s: String) -> TimeInterval? {
        let ru = #"(?<![а-я])через\s+"#
        if match(ru + #"полчас(?:а|ика)(?![а-я])|\bin\s+half\s+an\s+hour\b"#, s) != nil { return 1800 }
        if match(#"\bin\s+an?\s+hour\s+and\s+a\s+half\b"#, s) != nil { return 5400 }
        // «через два с половиной часа», «in two and a half hours»
        if let m = match(ru + "(" + numberPattern + #")\s+с\s+половиной\s+час"#, s) ?? match(#"\bin\s+("# + numberPattern + #")\s+and\s+a\s+half\s+hours?\b"#, s),
           let n = m[1].flatMap(number) { return (n + 0.5) * 3600 }
        // Часы и, если есть, минуты: «час двадцать», «2 часа и 15 минут».
        if let m = match(ru + "(?:(" + numberPattern + #")\s+)?час(?:а|ов|ик|ика)?(?![а-я])(?:\s+и)?(?:\s+("# + numberPattern + #")\s*мин[а-я]*|\s+((?:двадцать|тридцать|сорок|пятьдесят)(?:\s+пять)?|десять|пятнадцать)(?![а-я]))?"#, s) {
            let hours = m[1].flatMap(number) ?? 1, minutes = (m[2] ?? m[3]).flatMap(number) ?? 0
            return hours * 3600 + minutes * 60
        }
        if let m = match(#"\bin\s+("# + numberPattern + #")\s*(?:hours?|hrs?|h)\b(?:\s+and)?(?:\s*("# + numberPattern + #")\s*(?:minutes?|mins?|m)\b)?"#, s), let hours = m[1].flatMap(number) {
            return hours * 3600 + (m[2].flatMap(number) ?? 0) * 60
        }
        if let m = match(ru + "(?:(" + numberPattern + #")\s+)?мин(?:ут[а-я]*)?(?![а-я])(?:\s+("# + numberPattern + #")(?![\d:]))?"#, s) {
            return (m[1].flatMap(number) ?? m[2].flatMap(number) ?? 1) * 60   // «через минут двадцать» — тоже двадцать
        }
        if let m = match(#"\bin\s+("# + numberPattern + #")\s*(?:minutes?|mins?)\b"#, s), let n = m[1].flatMap(number) { return n * 60 }
        return nil
    }

    // MARK: День

    private enum Found { case none, invalid, found(Date, Kind) }

    private static let monthsRu = "(янв(?:ар[а-я]{1,2})?|фев(?:р(?:ал[а-я]{1,2})?)?|мар(?:т[а-я]{0,2})?|апр(?:ел[а-я]{1,2})?|ма[йя]|июн[а-я]{0,2}|июл[а-я]{0,2}|авг(?:уст[а-я]{0,2})?|сент?(?:ябр[а-я]{1,2})?|окт(?:ябр[а-я]{1,2})?|ноя(?:б(?:р[а-я]{1,2})?)?|дек(?:абр[а-я]{1,2})?)(?![а-я])"
    private static let monthsEn = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b"#
    private static let monthStems = [["янв", "jan"], ["фев", "feb"], ["мар", "mar"], ["апр", "apr"], ["ма", "may"], ["июн", "jun"],
                                     ["июл", "jul"], ["авг", "aug"], ["сен", "sep"], ["окт", "oct"], ["ноя", "nov"], ["дек", "dec"]]
    private static func month(_ name: String) -> Int? { monthStems.firstIndex { $0.contains { name.hasPrefix($0) } }.map { $0 + 1 } }

    private static let weekdayStems = [["воскресен", "вс", "sun"], ["понедельник", "пн", "mon"], ["вторник", "вт", "tue"], ["сред", "ср", "wed"],
                                       ["четверг", "чт", "thu"], ["пятниц", "пт", "fri"], ["суббот", "сб", "sat"]]
    /// 1 — воскресенье, как в Calendar.
    private static func weekday(_ name: String) -> Int? { weekdayStems.firstIndex { $0.contains { name.hasPrefix($0) } }.map { $0 + 1 } }

    private static func day(in s: String, today: Date, now: Date, calendar: Calendar, monthFirst: Bool) -> Found {
        func add(_ unit: Calendar.Component, _ n: Int, to date: Date? = nil) -> Date? { calendar.date(byAdding: unit, value: n, to: date ?? today) }
        func found(_ d: Date?, _ kind: Kind = .date) -> Found { d.map { .found($0, kind) } ?? .invalid }
        func date(_ d: Int, _ m: Int, _ y: Int?) -> Found { found(upcoming(day: d, month: m, year: y, today: today, calendar: calendar)) }
        func year(_ text: String?) -> Int? { text.flatMap { Int($0) }.map { $0 < 100 ? 2000 + $0 : $0 } }

        // Через сколько дней, недель, месяцев
        if match(#"(?<![а-я])через\s+полгода(?![а-я])|\bin\s+half\s+a\s+year\b"#, s) != nil { return found(add(.month, 6)) }
        if let m = match(#"(?<![а-я])через\s+(?:("# + numberPattern + #")\s+)?(день|дня|дней|денек|недел[а-я]*|месяц[а-я]*|год[а-я]*|лет)(?![а-я])"#, s)
            ?? match(#"\bin\s+("# + numberPattern + #")\s+(days?|weeks?|months?|years?)\b"#, s) {
            let n = m[1].flatMap(number).map(Int.init) ?? 1, unit = m[2] ?? ""
            guard n > 0 else { return .invalid }
            if unit.hasPrefix("недел") || unit.hasPrefix("week") { return found(add(.day, n * 7)) }
            if unit.hasPrefix("месяц") || unit.hasPrefix("month") { return found(add(.month, n)) }
            if ["год", "лет", "year"].contains(where: { unit.hasPrefix($0) }) { return found(add(.year, n)) }
            return found(add(.day, n))
        }

        // Точная дата важнее дня недели: «в пятницу 25 декабря».
        if let m = match(#"(?<!\d)(20\d{2})-(\d{1,2})-(\d{1,2})(?!\d)"#, s), let y = year(m[1]), let mo = m[2].flatMap({ Int($0) }), let d = m[3].flatMap({ Int($0) }) { return date(d, mo, y) }
        let yearTail = #"\.?(?:,?\s+(20\d{2})(?!\d))?"#
        if let m = match(#"(?<![\d.,:])(\d{1,2})(?:\s*-?\s*(?:го|ое|е|ого))?\s+"# + monthsRu + yearTail, s), let d = m[1].flatMap({ Int($0) }), let mo = m[2].flatMap(month) { return date(d, mo, year(m[3])) }
        if let m = match("(?<![а-я])" + ordinalsRu + #"\s+"# + monthsRu + yearTail, s), let d = m[1].flatMap(ordinal), let mo = m[2].flatMap(month) { return date(d, mo, year(m[3])) }
        if let m = match(#"\b"# + monthsEn + #"\.?\s+(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?(?!\d|[.:]\d|\s*[ap]\.?m\b)(?:,?\s+(20\d{2})(?!\d))?"#, s), let mo = m[1].flatMap(month), let d = m[2].flatMap({ Int($0) }) { return date(d, mo, year(m[3])) }
        // «room 5 may be free»: после «5 may» ждём конец, время или год.
        if let m = match(#"(?<![\d.,:/])(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?"# + monthsEn + #"(?!\s+(?:be|have|need|not|want|get|also|i|we|you|he|she|they|it)\b)"# + yearTail, s), let d = m[1].flatMap({ Int($0) }), let mo = m[2].flatMap(month) { return date(d, mo, year(m[3])) }

        let hasTime = time(in: s) != nil || dayTime(in: s) != nil
        // «31.12», «05.01.27», «5.01 в 10». А «в 15.30» — время, «версия 2.10» — не дата.
        for (m, before) in all(#"(?<![\d.,])(\d{1,2})\.(\d{2})(?:\.(20\d{2}|\d{2}))?(?![\d.]*\d)"#, s) {
            guard let d = m[1].flatMap({ Int($0) }), let mo = m[2].flatMap({ Int($0) }), (1...12).contains(mo) else { continue }
            if m[3] == nil {
                if d < 24, before.hasSuffix(" в ") || before.hasSuffix(" at ") { continue }
                if before.range(of: #"(?:верси[а-я]*\s|version\s|\bv)$"#, options: .regularExpression) != nil { continue }
                guard m[1]?.count == 2 || hasTime else { continue }
            }
            return date(d, mo, year(m[3]))
        }
        for (m, before) in all(#"(?<![\d/])(\d{1,2})/(\d{1,2})(?:/(20\d{2}|\d{2}))?(?![\d/])"#, s) {
            guard let a = m[1].flatMap({ Int($0) }), let b = m[2].flatMap({ Int($0) }), (1...31).contains(a), (1...31).contains(b), min(a, b) <= 12 else { continue }
            if m[3] == nil {
                let named = before.range(of: #"(?:(?<![а-я])(?:до|на|к)|\b(?:on|by|before))\s$"#, options: .regularExpression) != nil
                let padded = max(a, b) > 12 || m[1]?.hasPrefix("0") == true || m[2]?.hasPrefix("0") == true   // «10/10» — это оценка
                if ["1/2", "1/3", "2/3", "1/4", "3/4", "24/7"].contains("\(a)/\(b)"), !named { continue }
                guard named || hasTime || padded && m[1]?.count == 2 && m[2]?.count == 2 else { continue }
            }
            let american = a > 12 ? false : b > 12 ? true : monthFirst
            return american ? date(b, a, year(m[3])) : date(a, b, year(m[3]))
        }

        // Число без месяца: ближайшее такое.
        let nextMonth = match(#"(?<![а-я])следующ(?:ем|его)\s+месяц[еа](?![а-я])|\bnext\s+month\b"#, s) == nil ? nil : calendar.dateInterval(of: .month, for: now)?.end
        if let d = (match(#"(?<![\d.:])(\d{1,2})(?:\s*-?\s*(?:го|ое|е|ого))?\s+числ[а-я]*"#, s)          // «27 число», «27-го числа»
                    ?? match(#"(?<![\d.:])(\d{1,2})\s*-?\s*(?:го|ого)(?![а-я])"#, s)                       // «27-го»
                    ?? match(#"(?<![а-я])на\s+(\d{1,2})\s*-?\s*(?:е|ое)(?![а-я])"#, s)                     // «на 27-е»
                    ?? match(#"\b(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)\b"#, s))?[1].flatMap({ Int($0) })
            ?? match("(?<![а-я])" + ordinalsRu + #"\s+числ[а-я]*"#, s)?[1].flatMap(ordinal) {
            return found(upcoming(dayOfMonth: d, from: nextMonth ?? today, calendar: calendar), nextMonth == nil ? .ofMonth(d) : .date)
        }
        // «в пятницу 25» — если 25-е и правда пятница; «в пятницу 10 человек» — просто пятница.
        let full = "(понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье|пн|вт|ср|чт|пт|сб|вс)(?![а-я])"
        if let m = match(#"(?<![а-я])(?:во?\s+|на\s+)?"# + full + #",?\s+(\d{1,2})(?![\d:.%]|\s*(?:час|мин|утра|дня|вечера|ночи|шт|руб|₽|-))"#, s), let index = m[1].flatMap(weekday), let d = m[2].flatMap({ Int($0) }),
           let day = upcoming(dayOfMonth: d, from: today, calendar: calendar), calendar.component(.weekday, from: day) == index { return .found(day, .ofMonth(d)) }

        if match(#"(?<![а-я])послезавтра(?![а-я])|\bday\s+after\s+tomorrow\b"#, s) != nil { return found(add(.day, 2)) }
        if match(#"(?<![а-я])завтра(?![а-я])|\b(?:tomorrow|tmrw)\b"#, s) != nil { return found(add(.day, 1)) }
        if match(#"(?<![а-я])сегодня(?![а-я])|\b(?:today|tonight|this\s+(?:morning|afternoon|evening))\b"#, s) != nil { return found(today, .today) }
        if match(#"(?<![а-я])(?:поза)?вчера(?![а-я])|\byesterday\b"#, s) != nil { return .invalid }

        // Следующая неделя начинается с понедельника, следующий месяц — с первого числа.
        let toMonday = (9 - calendar.component(.weekday, from: now)) % 7, monday = toMonday == 0 ? 7 : toMonday
        let en = #"((?:mon|tues|wednes|thurs|fri|satur|sun)day|mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)\b"#
        if let index = (match(#"(?<![а-я])(?:во?|на)\s+следующ[а-я]+\s+"# + full, s) ?? match(#"\bnext\s+"# + en, s))?[1].flatMap(weekday) {
            return found(add(.day, monday + (index + 5) % 7))
        }
        if match(#"(?<![а-я])на\s+следующей\s+неделе(?![а-я])|\bnext\s+week\b"#, s) != nil {   // «на следующей неделе в среду»
            let index = (match(#"(?<![а-я])во?\s+"# + full, s) ?? match(#"\bon\s+"# + en, s))?[1].flatMap(weekday) ?? 2
            return found(add(.day, monday + (index + 5) % 7))
        }
        if let nextMonth { return found(nextMonth) }
        if match(#"(?<![а-я])в\s+следующем\s+году(?![а-я])|\bnext\s+year\b"#, s) != nil { return found(calendar.dateInterval(of: .year, for: now)?.end) }
        if match(#"(?<![а-я])(?:в|на)\s+(?:эти\s+|этих\s+)?выходны[ех](?![а-я])|\b(?:this|on\s+the|at\s+the)\s+weekend\b"#, s) != nil { return .found(today, .weekend) }

        // «в пятницу», «в пт», «до пятницы», «пн 15:00», «on friday», «mon at 3pm»
        let cases = "((?:понедельник|вторник|четверг)[ау]|сред[ыеу]|пятниц[ыеу]|суббот[ыеу]|воскресень[яюе]|пн|вт|ср|чт|пт|сб|вс)(?![а-я])"
        if let index = (match(#"(?<![а-я])(?:во?|на)\s+(?:эт[а-я]+\s+|ближайш[а-я]+\s+)?"# + full, s)
                        ?? match(#"(?<![а-я])(?:до|ко?)\s+"# + cases, s)
                        ?? match(#"(?<![а-я])(пн|вт|ср|чт|пт|сб|вс)(?=\.?,?\s+(?:в\s+\d|\d{1,2}[.:]\d{2}))"#, s)
                        ?? match(#"\b(?:on|this|by|before|until|till)\s+"# + en, s)
                        ?? match(#"\b"# + en + #"(?=\s+(?:at|morning|afternoon|evening|night)\b|\s+\d{1,2}(?::\d{2})?\s*[ap]\.?m\b|\s+\d{1,2}:\d{2})"#, s)
                        ?? match(#"\b((?:mon|tues|wednes|thurs|fri|satur|sun)day)(?=\s*$)"#, s))?[1].flatMap(weekday) {
            return found(add(.day, (index - calendar.component(.weekday, from: now) + 7) % 7), .weekday)
        }
        return .none
    }

    // MARK: Время

    struct Clock: Equatable { var h: Int, m: Int; var night = false }

    /// Час дня словами: «в два часа ночи», «к пяти». «Час» — это один.
    private static let hourWords = "(часу|час|два|двум|три|трем|четыре|четырем|пять|пяти|шесть|шести|семь|семи|восемь|восьми|девять|девяти|десять|десяти|одиннадцать|одиннадцати|двенадцать|двенадцати)"
    private static let dayParts = "(утра|дня|вечера|ночи)(?![а-я])"

    private static func time(in s: String) -> Clock? {
        let v = "(?<![а-я])[вк]о?\\s+"
        if let m = match(#"(?<![а-я])вечером,?\s+в\s+(\d{1,2})(?:[.:](\d{2}))?(?![\d:]*\d)"#, s)
            ?? match(#"\b(?:evening|tonight)\s+at\s+(\d{1,2})(?::(\d{2}))?(?![\d:])(?!\s*[ap]\.?m)"#, s)
            ?? match(#"\bat\s+(\d{1,2})(?::(\d{2}))?\s+(?:tonight|this\s+evening|in\s+the\s+evening)\b"#, s) { return clock(m[1], m[2], "вечера") }   // «завтра вечером в 8»
        if let m = match(#"(?<![а-я])ночью,?\s+в\s+(\d{1,2})(?:[.:](\d{2}))?(?![\d:]*\d)"#, s) { return clock(m[1], m[2], "ночи") }
        // «в полшестого», «в половине шестого», «half past five»
        if let m = match(v + #"(?:пол[\s-]?|половин[еу]\s+)"# + hourOrdinals + #"(?:\s+"# + dayParts + ")?", s), let hour = m[1].flatMap(ordinal), (1...12).contains(hour) {
            return clock(hour == 1 ? 12 : hour - 1, 30, m[2])
        }
        if let m = match(#"\bhalf\s+past\s+("# + numberPattern + #")\b"#, s), let h = m[1].flatMap(number) { return clock(Int(h), 30, nil) }
        // «без пятнадцати пять», «без четверти 6», «quarter to six»
        if let m = match(#"(?<![а-я])без\s+(четверти|пяти|десяти|пятнадцати|двадцати(?:\s+пяти)?|\d{1,2})\s+(?:минут[а-я]*\s+)?(?:"# + hourWords + #"|(\d{1,2}))(?![\d:а-я])(?:\s+час[а-я]*)?(?:\s+"# + dayParts + ")?", s),
           let minutes = m[1] == "четверти" ? 15 : m[1].flatMap(number), (1...30).contains(minutes), let hour = m[2].flatMap(hourNumber) ?? m[3].flatMap({ Int($0) }), (1...24).contains(hour) {
            return clock(before: hour, minutes: Int(minutes), m[4])
        }
        if let m = match(#"\bquarter\s+(to|past)\s+("# + numberPattern + #")\b"#, s), let h = m[2].flatMap(number).map(Int.init) { return m[1] == "to" ? clock(before: h, minutes: 15, nil) : clock(h, 15, nil) }
        if let m = match(#"(?<![\d:])(\d{1,2}):(\d{2})(?![\d:])\s*(?:(утра|дня|вечера|ночи)(?![а-я])|([ap])\.?m\b)?"#, s) { return clock(m[1], m[2], m[3] ?? m[4]) }
        if let m = match(#"(?:(?<![а-я])в|\bat)\s+(\d{1,2})\.(\d{2})(?!\.?\d)"#, s) ?? match(#"(?<![а-я])к\s+(\d{1,2})\.(00|1[3-9]|[2-5]\d)(?!\.?\d)"#, s),   // «к 10.12» — срок, а «к 18.30» — время
           let t = clock(m[1], m[2], nil) { return t }
        if let m = match(v + #"(\d{1,2})-(\d{2})(?![\d-])"# + notThing, s) { return clock(m[1], m[2], nil) }                              // «в 17-30»
        if let m = match(v + #"(\d{1,2})\s+(?:час[а-я]*\s+)?"# + dayParts, s) { return clock(m[1], nil, m[2]) }
        if let m = match(v + hourWords + #"\s+(?:час[а-я]*\s+)?"# + dayParts, s) { return clock(m[1].flatMap(hourNumber), 0, m[2]) }       // «в час ночи», «в два часа дня»
        if let m = match(v + #"(\d{1,2})\s+час(?:а|ов)?(?:\s+(\d{1,2})\s+мин[а-я]*)?(?![а-я])"#, s), let h = m[1].flatMap({ Int($0) }) { return clock(h, m[2].flatMap { Int($0) } ?? 0, nil) }
        if let m = match(v + hourWords + #"\s+час(?:а|ов)(?![а-я])"#, s) { return clock(m[1].flatMap(hourNumber), 0, nil) }
        if let m = match(#"(?<![\d:.])(\d{1,2})\s*([ap])\.?m\b"#, s) { return clock(m[1], nil, m[2]) }
        if let m = match(#"\bat\s+(\d{1,2})\s+o'?clock\b"#, s), let h = m[1].flatMap({ Int($0) }) { return clock(h, 0, nil) }
        if match(#"(?<![а-я])в\s+полдень(?![а-я])|\bnoon\b"#, s) != nil { return Clock(h: 12, m: 0) }
        if match(#"(?<![а-я])в\s+полночь(?![а-я])|\bmidnight\b"#, s) != nil { return Clock(h: 0, m: 0) }
        return nil
    }

    /// «завтра в 5 магазинов», «в 15 кабинете», «в 15-й школе» — не время.
    private static let notThing = #"(?!\s*(?:-?(?:го|ом|ой|ую|м|й)(?![а-я])|[%₽$€]|(?:магазин|кабинет|квартир|комнат|дом|школ|офис|корпус|подъезд|этаж|палат|аудитори|групп|класс|мест|раз|шт|руб|тыс|кг|км|человек|экземпляр|январ|феврал|март|апрел|ма[йя]|июн|июл|август|сентябр|октябр|ноябр|декабр|числ|пик)))"#

    /// Когда день уже назван: «завтра в 18», «в пятницу вечером». Без дня «в 18» может быть чем угодно.
    private static func dayTime(in s: String) -> Clock? {
        if let m = match(#"(?<![а-я])[вк]\s+(\d{1,2})(?![\d:]|[.,/-]\d)"# + notThing, s) ?? match(#"\bat\s+(\d{1,2})(?![\d:]|[.,/-]\d)(?!\s*(?:st|nd|rd|th|[ap]\.?m))"#, s), let h = m[1].flatMap({ Int($0) }) {
            return clock(h, 0, nil)   // «завтра в 3» — это день, а не ночь
        }
        if let m = match(#"(?<![а-я])[вк]о?\s+"# + hourWords + "(?![а-я])" + notThing, s) { return clock(m[1].flatMap(hourNumber), 0, nil) }
        if match(#"(?<![а-я])вечером(?![а-я])|\b(?:evening|tonight)\b"#, s) != nil { return Clock(h: 19, m: 0) }
        if match(#"(?<![а-я])в\s+обед(?![а-я])|\bat\s+lunch\b"#, s) != nil { return Clock(h: 13, m: 0) }
        if match(#"(?<![а-я])днем(?![а-я])|\bafternoon\b"#, s) != nil { return Clock(h: 14, m: 0) }
        if match(#"(?<![а-я])ночью(?![а-я])|\bat\s+night\b"#, s) != nil { return Clock(h: 23, m: 0) }
        return nil
    }

    private static func clock(_ hour: String?, _ minute: String?, _ part: String?) -> Clock? {
        guard let h = hour.flatMap({ Int($0) }) else { return nil }
        // «9:30» и «в 3.15» — как написано; угадываем день только у часа без минут.
        guard part == nil else { return clock(h, minute.map { Int($0) ?? 99 } ?? 0, part) }
        let m = minute.map { Int($0) ?? 99 } ?? 0
        return (0...23).contains(h) && (0...59).contains(m) ? Clock(h: h, m: m) : nil
    }

    /// Без «утра» и «вечера» с часу до шести — это день: в 3 ночи напоминания просят редко.
    private static func clock(_ hour: Int?, _ minute: Int, _ part: String?) -> Clock? {
        guard var h = hour, (0...24).contains(h), (0...59).contains(minute) else { return nil }
        if h == 24 { h = 0 }
        switch part {
        case "вечера", "p": if h < 12 { h += 12 }
        case "дня": if h < 7 { h += 12 }
        case "утра", "a": if h == 12 { h = 0 }
        case "ночи": if h == 12 { h = 0 } else if (9...11).contains(h) { h += 12 }   // «в 11 ночи» — 23:00
        case nil: if (1...6).contains(h) { h += 12 }
        default: break
        }
        return Clock(h: h, m: minute, night: part == "ночи" && h < 6)
    }

    /// «без пятнадцати пять» — 16:45: день или ночь решает названный час.
    private static func clock(before hour: Int, minutes: Int, _ part: String?) -> Clock? {
        guard let t = clock(hour, 0, part) else { return nil }
        let total = (t.h * 60 - minutes + 1440) % 1440
        return Clock(h: total / 60, m: total % 60, night: t.night)
    }

    // MARK: Числа словами

    private static let numberPattern = #"(?:\d{1,3}(?:[.,]\d)?|полтор[аы]|(?:двадцат[ьи]|тридцат[ьи]|сорока?|пятьдесят|пятидесяти)(?:\s+(?:один|одну|два|две|три|четыре|пят[ьи]|шесть|семь|восемь|девять))?|один|одну|два|две|три|четыре|пят[ьи]|шесть|семь|восемь|девять|десят[ьи]|двенадцать|пятнадцат[ьи]|пару|an?|a\s+couple\s+of|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty(?:[\s-]five)?)"#

    private static let numbers: [String: Double] = [
        "один": 1, "одну": 1, "два": 2, "две": 2, "пару": 2, "три": 3, "четыре": 4, "пять": 5, "пяти": 5, "шесть": 6, "семь": 7, "восемь": 8, "девять": 9,
        "десять": 10, "десяти": 10, "двенадцать": 12, "пятнадцать": 15, "пятнадцати": 15, "двадцать": 20, "двадцати": 20, "тридцать": 30, "тридцати": 30, "сорок": 40, "сорока": 40,
        "пятьдесят": 50, "пятидесяти": 50, "полтора": 1.5, "полторы": 1.5,
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40]

    private static func number(_ text: String) -> Double? {
        if let n = Double(text.replacingOccurrences(of: ",", with: ".")) { return n }
        if text.hasPrefix("a couple") { return 2 }
        let parts = text.split { $0 == " " || $0 == "-" }.map { numbers[String($0)] }
        return parts.isEmpty || parts.contains(where: { $0 == nil }) ? nil : parts.compactMap { $0 }.reduce(0, +)
    }

    private static func hourNumber(_ word: String) -> Int? {
        let stems = [("час", 1), ("дв", 2), ("тр", 3), ("четыр", 4), ("пят", 5), ("шест", 6), ("сем", 7), ("вос", 8), ("девят", 9), ("десят", 10), ("одиннадцат", 11)]
        return word.hasPrefix("двенадцат") ? 12 : stems.first { word.hasPrefix($0.0) }?.1
    }

    private static let ordinalStems = ["перв", "втор", "трет", "четверт", "пят", "шест", "седьм", "восьм", "девят", "десят", "одиннадцат", "двенадцат", "тринадцат",
                                       "четырнадцат", "пятнадцат", "шестнадцат", "семнадцат", "восемнадцат", "девятнадцат", "двадцат"]
    private static let hourOrdinals = "((?:" + ordinalStems.prefix(12).joined(separator: "|") + ")(?:ого|ьего))"
    private static let ordinalsRu = #"((?:(?:двадцать|тридцать)\s+)?(?:"# + ordinalStems.joined(separator: "|") + "|тридцат)(?:ого|ое|ьего|ье))"

    /// «пятого» — 5, «двадцать третьего» — 23, «тридцатого» — 30.
    private static func ordinal(_ text: String) -> Int? {
        let words = text.split(separator: " ").map(String.init)
        guard let last = words.last else { return nil }
        let stem = last.replacingOccurrences(of: #"(?:ого|ое|ьего|ье)$"#, with: "", options: .regularExpression)
        guard let unit = stem == "тридцат" ? 30 : ordinalStems.firstIndex(of: stem).map({ $0 + 1 }) else { return nil }
        guard words.count > 1 else { return unit }
        return unit < 10 ? (words[0] == "двадцать" ? 20 : 30) + unit : nil
    }

    // MARK: Ближайшие даты

    /// Ближайшее такое число: в этом месяце или в следующих (31-е есть не везде).
    private static func upcoming(dayOfMonth: Int, from: Date, calendar: Calendar) -> Date? {
        guard (1...31).contains(dayOfMonth) else { return nil }
        if calendar.component(.day, from: from) == dayOfMonth { return from }
        return calendar.nextDate(after: from, matching: DateComponents(day: dayOfMonth, hour: 0, minute: 0), matchingPolicy: .strict)
    }

    private static func upcoming(day: Int, month: Int, year: Int?, today: Date, calendar: Calendar) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let first = year ?? calendar.component(.year, from: today)
        // 29 февраля бывает раз в четыре года, на рубеже веков — раз в восемь.
        for y in year == nil ? first...(first + (day == 29 && month == 2 ? 8 : 1)) : first...first {
            guard let date = calendar.date(from: DateComponents(year: y, month: month, day: day)), calendar.component(.day, from: date) == day,
                  calendar.component(.month, from: date) == month else { continue }
            if date >= today { return date }
        }
        return nil
    }

    private static func match(_ pattern: String, _ s: String) -> [String?]? {
        guard let re = regex(pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    /// Все совпадения и то, что стоит перед каждым.
    private static func all(_ pattern: String, _ s: String) -> [([String?], String)] {
        (regex(pattern)?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? []).compactMap { m in
            guard let whole = Range(m.range, in: s) else { return nil }
            return ((0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }, String(s[..<whole.lowerBound]))
        }
    }

    /// Разбор идёт на каждой букве — выражения собираем один раз.
    private static let cache = NSCache<NSString, NSRegularExpression>()
    private static func regex(_ pattern: String) -> NSRegularExpression? {
        if let ready = cache.object(forKey: pattern as NSString) { return ready }
        guard let re = try? NSRegularExpression(pattern: pattern) else { assertionFailure("Неверное выражение: \(pattern)"); return nil }
        cache.setObject(re, forKey: pattern as NSString)
        return re
    }

    // MARK: Подпись

    /// «сегодня в 15:00», «завтра в 9:00», «пт, 25 дек. в 9:00».
    static func label(_ date: Date, now: Date = Date()) -> String {
        let c = Lang.calendar, time = Fmt.time(date)
        if c.isDate(date, inSameDayAs: now) { return tr("сегодня в \(time)", "today at \(time)") }
        if let t = c.date(byAdding: .day, value: 1, to: now), c.isDate(date, inSameDayAs: t) { return tr("завтра в \(time)", "tomorrow at \(time)") }
        if let y = c.date(byAdding: .day, value: -1, to: now), c.isDate(date, inSameDayAs: y) { return tr("вчера в \(time)", "yesterday at \(time)") }
        let f = DateFormatter()
        f.locale = Lang.locale
        f.setLocalizedDateFormatFromTemplate(c.isDate(date, equalTo: now, toGranularity: .year) ? "EEEdMMM" : "dMMMy")
        // Подпись стоит в середине строки, а дни недели по-русски пишутся со строчной.
        let day = Lang.isRussian ? f.string(from: date).lowercased() : f.string(from: date)
        return tr("\(day) в \(time)", "\(day) at \(time)")
    }
}
