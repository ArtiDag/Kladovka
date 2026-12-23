import Foundation

/// Калькулятор «по-человечески»: `15% от 8400`, `1250 × 12 + 15%`, `20 кг в фунты`.
enum Calculator {
    struct Answer: Equatable {
        let value: Double
        let text: String    // для показа: с разделителями тысяч и единицей
        let copy: String    // для буфера обмена: только число
    }
    enum Outcome: Equatable { case answer(Answer), divisionByZero, tooLarge }

    /// nil — это не пример или он ещё не дописан.
    static func evaluate(_ input: String) -> Outcome? {
        let s = normalize(input)
        guard !s.isEmpty, s.count <= 400, s.contains(where: \.isNumber) || s.contains("π") else { return nil }
        if let converted = convert(s) { return converted }
        guard let (value, _) = compute(s) else { return nil }
        return value.isFinite ? .answer(answer(value)) : value.isNaN ? .divisionByZero : .tooLarge
    }

    /// Ответ под строкой в заметках и переводчике: только явные примеры, чтобы даты
    /// и телефоны не превращались в вычисления.
    static func hint(_ input: String) -> Answer? {
        let s = normalize(input)
        guard s.count <= 60, s.first?.isNumber == true || s.first == "(" || s.first == "√",
              s.range(of: #"[%*/^√]|\d\s*\+\s*\d|\d\s+-\s+\d"#, options: .regularExpression) != nil || convert(s) != nil,
              s.range(of: #"^\d{1,4}[/.]\d{1,2}([/.]\d{2,4})?$"#, options: .regularExpression) == nil,
              !s.contains(":"), case .answer(let a)? = evaluate(input) else { return nil }
        return a
    }

    // MARK: Запись числа

    static func answer(_ value: Double, unit: String? = nil, conversion: Bool = false) -> Answer {
        var v = Double(String(format: "%.12g", value)) ?? value   // 0.1 + 0.2 = 0.3
        if v == 0 { v = 0 }
        let size = abs(v)
        if size >= 1e15 || (size > 0 && size < 1e-9) {
            let s = String(format: "%.6g", v).replacingOccurrences(of: ".", with: Lang.isRussian ? "," : ".")
            // В копии больше знаков: от неё можно считать дальше.
            let exact = String(format: "%.12g", v).replacingOccurrences(of: ".", with: Lang.isRussian ? "," : ".")
            return Answer(value: v, text: s + (unit.map { " " + $0 } ?? ""), copy: exact)
        }
        // У перевода единиц лишние знаки только мешают: два после запятой или четыре значащих.
        let digits = conversion ? max(2, size > 0 && size < 1 ? 3 - Int(log10(size).rounded(.down)) : 2) : 10
        func string(_ grouped: Bool) -> String {
            let f = NumberFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.numberStyle = .decimal
            f.usesGroupingSeparator = grouped
            f.groupingSeparator = Lang.isRussian ? "\u{202F}" : ","
            f.decimalSeparator = Lang.isRussian ? "," : "."
            f.minimumIntegerDigits = 1
            f.maximumFractionDigits = digits
            f.roundingMode = .halfUp
            let s = f.string(from: NSNumber(value: v)) ?? "\(v)"
            return s == "-0" ? "0" : s
        }
        return Answer(value: v, text: string(true) + (unit.map { " " + $0 } ?? ""), copy: string(false))
    }

    // MARK: Подготовка строки

    private static func normalize(_ input: String) -> String {
        var s = input.lowercased().replacingOccurrences(of: "ё", with: "е")
        for (from, to) in [("\u{00A0}", " "), ("\u{202F}", " "), ("\u{2009}", " "), ("\n", " "), ("\t", " "),
                           ("×", "*"), ("·", "*"), ("•", "*"), ("÷", "/"), ("−", "-"), ("–", "-"), ("—", "-"), ("**", "^"), ("∛", "³√"), ("∜", "⁴√")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        s = s.replacingOccurrences(of: #"[₽$€£₸]|\bруб(\.|лей|ля|ль)?(?![а-я])"#, with: " ", options: .regularExpression)
        s = s.trimmed
        while s.hasSuffix("=") { s = String(s.dropLast()).trimmed }
        return s
    }

    // MARK: Разбор

    private enum Token: Equatable { case number(Double), op(Character), of, root(Double), function(String) }
    private static let functions: [String: String] = {
        var all: [String: String] = [:]
        for (name, words) in ["sin": "sin|син|синус|синуса", "cos": "cos|кос|косинус|косинуса", "tan": "tan|tg|тг|тангенс|тангенса", "ctg": "ctg|cot|ктг|котангенс|котангенса",
                              "ln": "ln|лн", "lg": "lg|log|лог|логарифм|логарифма", "abs": "abs|модуль|модуля"] { for w in words.split(separator: "|") { all[String(w)] = name } }
        return all
    }()
    static func isFunction(_ word: String) -> Bool { functions[word] != nil }

    private static func number(_ raw: String) -> Double? {
        let commas = raw.filter { $0 == "," }.count, dots = raw.filter { $0 == "." }.count
        var s = raw
        if commas > 0, dots > 0 {
            // Последний знак — десятичный, другой делит тысячи.
            let decimal: Character = raw.lastIndex(of: ",")! > raw.lastIndex(of: ".")! ? "," : "."
            guard raw.filter({ $0 == decimal }).count == 1 else { return nil }
            s = String(raw.filter { $0 == decimal || $0.isNumber }.map { $0 == decimal ? "." : $0 })
        } else if max(commas, dots) > 1, raw.range(of: #"^\d{1,3}([.,]\d{3})+$"#, options: .regularExpression) == nil {
            return nil   // «1,5,5» — не число
        } else if commas > 1 || (commas == 1 && !Lang.isRussian && raw.range(of: #"^[1-9]\d{0,2},\d{3}$"#, options: .regularExpression) != nil) {
            s = raw.replacingOccurrences(of: ",", with: "")
        } else if dots > 1 {
            s = raw.replacingOccurrences(of: ".", with: "")
        } else {
            s = raw.replacingOccurrences(of: ",", with: ".")
        }
        if s.hasPrefix(".") { s = "0" + s }
        return Double(s)
    }

    private static func superscript(_ c: Character) -> Double? {
        "⁰¹²³⁴⁵⁶⁷⁸⁹".firstIndex(of: c).map { Double("⁰¹²³⁴⁵⁶⁷⁸⁹".distance(from: "⁰¹²³⁴⁵⁶⁷⁸⁹".startIndex, to: $0)) }
    }

    private static func tokens(_ s: String) -> [Token]? {
        let c = Array(s)
        var out: [Token] = [], i = 0
        func digit(_ k: Int) -> Bool { k < c.count && c[k].isASCII && c[k].isNumber }
        while i < c.count {
            let ch = c[i]
            if ch == " " { i += 1; continue }
            if digit(i) || ((ch == "." || ch == ",") && digit(i + 1)) {
                var raw = "", group = 0, start = true
                while i < c.count {
                    if digit(i) { raw.append(c[i]); group += 1; i += 1 }
                    else if (c[i] == "." || c[i] == ","), digit(i + 1) { raw.append(c[i]); group = 0; start = false; i += 1 }
                    // «8 400»: пробел внутри числа, если дальше ровно три цифры.
                    else if c[i] == " ", start ? (1...3).contains(group) : group == 3, !raw.contains("."), !raw.contains(","),
                            digit(i + 1), digit(i + 2), digit(i + 3), !digit(i + 4) { start = false; group = 0; i += 1 }
                    else { break }
                }
                guard var n = number(raw) else { return nil }
                // «1,5e+24» — так калькулятор сам записывает очень большие и маленькие ответы.
                if i + 2 < c.count, c[i] == "e", c[i + 1] == "+" || c[i + 1] == "-", digit(i + 2) {
                    var k = i + 2, power = ""
                    while digit(k) { power.append(c[k]); k += 1 }
                    guard power.count <= 3, let exact = Double("\(n)e\(c[i + 1])\(power)") ?? Double(power).map({ n * pow(10, c[i + 1] == "-" ? -$0 : $0) }) else { return nil }
                    n = exact; i = k
                }
                out.append(.number(n)); continue
            }
            if let first = superscript(ch) {   // 5² и ³√27
                var n = first; i += 1
                while i < c.count, let d = superscript(c[i]), n < 1000 { n = n * 10 + d; i += 1 }
                if i < c.count, c[i] == "√" { out.append(.root(n)); i += 1 } else { out.append(.op("^")); out.append(.number(n)) }
                continue
            }
            if "+-*/^()%√!".contains(ch) { out.append(.op(ch)); i += 1; continue }
            if ch == ":" { out.append(.op("/")); i += 1; continue }
            if ch == "π" { out.append(.number(.pi)); i += 1; continue }
            guard ch.isLetter else { return nil }
            var word = ""
            while i < c.count, c[i].isLetter { word.append(c[i]); i += 1 }
            switch word {
            case "x", "х": out.append(.op("*"))          // латинская и русская
            case "от", "of": out.append(.of)
            case "пи", "pi": out.append(.number(.pi))
            case "корень", "sqrt": out.append(.op("√"))
            case "из": guard let last = out.last, last == .op("√") else { return nil }   // «корень из 16»
            case "тыс", "k", "к": out.append(.op("k")); if i < c.count, c[i] == "." { i += 1 }
            case "млн": out.append(.op("m")); if i < c.count, c[i] == "." { i += 1 }
            case "млрд": out.append(.op("b")); if i < c.count, c[i] == "." { i += 1 }
            default:
                guard let name = functions[word] else { return nil }
                // log2(8): число вплотную перед скобкой — основание.
                var k = i
                while digit(k) { k += 1 }
                if word == "log", k > i, k < c.count, c[k] == "(", let base = Double(String(c[i..<k])) { out.append(.function("log\(base)")); i = k }
                else { out.append(.function(name)) }
            }
        }
        return out
    }

    private struct Parser {
        let t: [Token]
        var i = 0
        var zero = false   // делили на ноль
        var steps = 0   // сколько действий выполнено: просто число — не пример
        var peek: Token? { i < t.count ? t[i] : nil }
        mutating func take(_ ch: Character) -> Bool { if peek == .op(ch) { i += 1; return true }; return false }

        mutating func sum() -> Double? {
            guard let first = product() else { return nil }
            var left = first.percent ? first.value / 100 : first.value
            while true {
                let minus: Bool
                if take("+") { minus = false } else if take("-") { minus = true } else { return left }
                guard let r = product() else { return nil }
                steps += 1
                let right = r.percent ? left * r.value / 100 : r.value   // 200 + 15% = 230
                left += minus ? -right : right
            }
        }
        mutating func product() -> (value: Double, percent: Bool)? {
            guard var left = unary() else { return nil }
            while true {
                if take("/") {
                    guard let r = unary() else { return nil }
                    steps += 1
                    if r.value == 0 { zero = true }
                    left = ((left.percent ? left.value / 100 : left.value) / (r.percent ? r.value / 100 : r.value), false)
                    continue
                }
                var times = take("*")
                if !times, peek == .of { i += 1; times = true }
                if !times {   // 2(3 + 4)
                    if let p = peek, p == .op("(") || p == .op("√") || p == .number(.pi) { times = true }
                    switch peek { case .root?, .function?: times = true; default: break }
                }
                guard times else { return left }
                guard let r = unary() else { return nil }
                steps += 1
                left = ((left.percent ? left.value / 100 : left.value) * (r.percent ? r.value / 100 : r.value), false)
            }
        }
        mutating func unary() -> (value: Double, percent: Bool)? {
            if take("-") { guard let v = unary() else { return nil }; return (-v.value, v.percent) }
            if take("+") { return unary() }
            return power()
        }
        mutating func power() -> (value: Double, percent: Bool)? {
            guard let base = postfix() else { return nil }
            guard take("^") else { return base }
            guard let e = unary() else { return nil }
            steps += 1
            if base.value == 0, e.value < 0 { zero = true }
            return (pow(base.value, e.value), false)
        }
        mutating func postfix() -> (value: Double, percent: Bool)? {
            guard var v = atom() else { return nil }
            var percent = false
            while true {
                if take("k") { v *= 1e3; steps += 1 } else if take("m") { v *= 1e6; steps += 1 } else if take("b") { v *= 1e9; steps += 1 }
                else if take("!") {
                    guard v >= 0, v <= 170, v == v.rounded() else { return nil }
                    v = v < 2 ? 1 : (2...Int(v)).reduce(1.0) { $0 * Double($1) }; steps += 1
                }
                else if !percent, take("%") { percent = true; steps += 1 }
                else { return (v, percent) }
            }
        }
        /// Углы в градусах, а если в скобках есть π — в радианах.
        mutating func function(_ name: String) -> Double? {
            let from = i, minus = take("-")
            guard let arg = postfix() else { return nil }
            var v = arg.value
            while peek == .number(.pi) { v *= .pi; i += 1 }   // sin 2π
            if minus { v = -v }
            steps += 1
            let angle = t[from..<i].contains(.number(.pi)) ? v : v * .pi / 180
            func clean(_ x: Double) -> Double { abs(x) < 1e-12 ? 0 : x }
            let s = clean(sin(angle)), c = clean(cos(angle))
            switch name {
            case "sin": return s
            case "cos": return c
            case "tan": return c == 0 ? nil : s / c
            case "ctg": return s == 0 ? nil : c / s
            case "abs": return abs(v)
            case "ln": return v > 0 ? log(v) : nil
            case "lg": return v > 0 ? log10(v) : nil
            default:
                guard let base = Double(name.dropFirst(3)), base > 0, base != 1, v > 0 else { return nil }
                return log(v) / log(base)
            }
        }
        mutating func atom() -> Double? {
            if take("√") { guard let v = postfix(), v.value >= 0 else { return nil }; steps += 1; return v.value.squareRoot() }
            if case .root(let n)? = peek {
                i += 1
                let minus = take("-")
                guard var v = postfix(), n > 0 else { return nil }
                if minus { v.value = -v.value }
                guard v.value >= 0 || n.truncatingRemainder(dividingBy: 2) == 1 else { return nil }
                steps += 1
                let r = pow(abs(v.value), 1 / n), whole = r.rounded()
                return (v.value < 0 ? -1 : 1) * (pow(whole, n) == abs(v.value) ? whole : r)   // ³√27 = 3 ровно
            }
            if case .function(let name)? = peek { i += 1; return function(name) }
            if take("(") { guard let v = sum(), take(")") else { return nil }; return v }
            if case .number(let n)? = peek { i += 1; return n }
            return nil
        }
    }

    private static func compute(_ s: String) -> (Double, Int)? {
        guard let t = tokens(s), !t.isEmpty else { return nil }
        var p = Parser(t: t)
        guard let v = p.sum(), p.i == t.count else { return nil }
        if p.zero { return (.nan, p.steps) }   // деление на ноль
        return v.isNaN ? nil : (v, p.steps)
    }

    // MARK: Единицы

    private struct Unit { let kind: String; let factor: Double; let offset: Double; let ru: String; let en: String }

    private static let units: [String: Unit] = {
        var all: [String: Unit] = [:]
        func add(_ kind: String, _ factor: Double, _ ru: String, _ en: String, _ names: String, offset: Double = 0) {
            for n in names.split(separator: "|") { all[String(n)] = Unit(kind: kind, factor: factor, offset: offset, ru: ru, en: en) }
        }
        add("length", 0.001, "мм", "mm", "мм|миллиметр|миллиметры|миллиметров|миллиметра|mm")
        add("length", 0.01, "см", "cm", "см|сантиметр|сантиметры|сантиметров|сантиметра|cm")
        add("length", 1, "м", "m", "м|метр|метры|метров|метра|m|meter|meters|metre|metres")
        add("length", 1000, "км", "km", "км|километр|километры|километров|километра|km|kilometers|kilometres")
        add("length", 0.0254, "дюйм.", "in", "дюйм|дюймы|дюймов|дюйма|in|inch|inches|\"")
        add("length", 0.3048, "фт", "ft", "фут|футы|футов|фута|ft|foot|feet")
        add("length", 0.9144, "ярд.", "yd", "ярд|ярды|ярдов|ярда|yd|yard|yards")
        add("length", 1609.344, "миль", "mi", "миля|мили|миль|милю|mi|mile|miles")
        add("mass", 0.000001, "мг", "mg", "мг|миллиграмм|миллиграммы|миллиграммов|mg")
        add("mass", 0.001, "г", "g", "г|гр|грамм|граммы|граммов|грамма|g|gram|grams")
        add("mass", 1, "кг", "kg", "кг|кило|килограмм|килограммы|килограммов|килограмма|kg|kilo|kilos|kilograms")
        add("mass", 1000, "т", "t", "т|тонна|тонны|тонн|тонну|t|tonne|tonnes")
        add("mass", 0.45359237, "фунт.", "lb", "фунт|фунты|фунтов|фунта|lb|lbs|pound|pounds")
        add("mass", 0.028349523125, "унц.", "oz", "унция|унции|унций|унцию|oz|ounce|ounces")
        add("temperature", 1, "°C", "°C", "°c|°с|c|с|цельсий|цельсия|celsius|градусов цельсия|градусы цельсия", offset: 273.15)
        add("temperature", 5.0 / 9, "°F", "°F", "°f|f|фаренгейт|фаренгейта|фаренгейты|fahrenheit|градусов фаренгейта|градусы фаренгейта", offset: 273.15 - 32 * 5.0 / 9)
        add("volume", 0.001, "мл", "ml", "мл|миллилитр|миллилитры|миллилитров|ml")
        add("volume", 1, "л", "l", "л|литр|литры|литров|литра|l|liter|liters|litre|litres")
        add("volume", 1000, "м³", "m³", "м3|м³|куб|кубов|кубометров|m3|m³")
        add("volume", 3.785411784, "гал.", "gal", "галлон|галлоны|галлонов|галлона|gal|gallon|gallons")
        add("area", 1, "м²", "m²", "м2|м²|кв м|кв. м|m2|m²|sqm")
        add("area", 100, "сот.", "a", "сотка|сотки|соток|сотку")
        add("area", 10_000, "га", "ha", "га|гектар|гектары|гектаров|гектара|ha|hectare|hectares")
        add("area", 1_000_000, "км²", "km²", "км2|км²|km2|km²")
        add("area", 0.09290304, "фт²", "ft²", "фут2|фт2|фт²|ft2|ft²|sqft")
        add("speed", 1 / 3.6, "км/ч", "km/h", "км/ч|kmh|km/h|kph")
        add("speed", 1, "м/с", "m/s", "м/с|m/s")
        add("speed", 0.44704, "миль/ч", "mph", "миль/ч|mph")
        add("data", 1e3, "КБ", "KB", "кб|kb|килобайт|килобайты")
        add("data", 1e6, "МБ", "MB", "мб|mb|мегабайт|мегабайты")
        add("data", 1e9, "ГБ", "GB", "гб|gb|гигабайт|гигабайты")
        add("data", 1e12, "ТБ", "TB", "тб|tb|терабайт|терабайты")
        add("time", 1, "с", "s", "сек|секунда|секунды|секунд|sec|second|seconds")
        add("time", 60, "мин", "min", "мин|минута|минуты|минут|min|minute|minutes")
        add("time", 3600, "ч", "h", "ч|час|часы|часов|часа|h|hour|hours")
        add("time", 86_400, "дн.", "d", "день|дни|дней|дня|сутки|суток|day|days")
        return all
    }()

    private static func convert(_ s: String) -> Outcome? {
        for separator in [" в ", " to ", " into ", " in ", "->", "→", "="] {
            guard let cut = s.range(of: separator, options: .backwards),
                  let target = units[String(s[cut.upperBound...]).trimmed] else { continue }
            let left = String(s[..<cut.lowerBound]).trimmed
            // Самая длинная единица в конце левой части: «2 + 3 км/ч» → «км/ч», а не «ч».
            guard let name = units.keys.filter({ key in
                guard left.hasSuffix(key), left.count > key.count else { return false }
                let before = left[left.index(left.endIndex, offsetBy: -key.count - 1)]
                return !before.isLetter && before != "/" && before != "°"
            }).max(by: { $0.count < $1.count }), let source = units[name], source.kind == target.kind,
                  let (value, _) = compute(String(left.dropLast(name.count)).trimmed), value.isFinite else { continue }
            let base = value * source.factor + source.offset
            return .answer(answer((base - target.offset) / target.factor, unit: Lang.isRussian ? target.ru : target.en, conversion: true))
        }
        return nil
    }
}
