import AppKit
import UniformTypeIdentifiers

/// Чтение и запись текстовых форматов: кодировки, Markdown, таблицы, субтитры.
enum TextFormats {
    /// UTF-8, UTF-16 с меткой или Windows-1251 — в таких кодировках приходят файлы из Блокнота и старых программ.
    static func decode(_ data: Data) -> String? {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let text = utf16 ? String(data: data, encoding: .utf16)
            : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251)
        guard let text else { return nil }
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    /// Текст внутри XML: спецсимволы экранируются, недопустимые управляющие символы убираются.
    static func xml(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 || [0x09, 0x0A, 0x0D].contains($0.value) }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Markdown

    /// Заголовки, списки, код, жирный, курсив и ссылки. Строки исходника сохраняются.
    static func attributed(markdown source: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var code = false
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.toggle(); continue }
            var line = raw
            var size: CGFloat = 13
            var bold = false
            if !code {
                if let mark = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                    let level = line[mark].filter { $0 == "#" }.count
                    size = level == 1 ? 26 : level == 2 ? 20 : level == 3 ? 16 : 14
                    bold = true
                    line.removeSubrange(mark)
                } else if let mark = line.range(of: #"^\s*[-*+]\s+"#, options: .regularExpression) {
                    line.replaceSubrange(mark, with: line[mark].prefix { $0 == " " || $0 == "\t" } + "• ")
                }
            }
            result.append(code ? NSAttributedString(string: line, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)])
                               : inline(line, size: size, bold: bold))
            if index < lines.count - 1 {
                result.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
            }
        }
        return result
    }

    private static func inline(_ line: String, size: CGFloat, bold: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let parsed = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line)
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular) : NSFont.systemFont(ofSize: size)
            if bold || intent.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return result
    }

    /// Заголовок — абзац заметно крупнее основного текста; выделение ставится вокруг слов, а не переносов.
    static func markdown(from document: NSAttributedString) -> String {
        var weights: [CGFloat: Int] = [:]
        document.enumerateAttribute(.font, in: NSRange(location: 0, length: document.length)) { font, range, _ in
            weights[(font as? NSFont)?.pointSize ?? 13, default: 0] += range.length
        }
        let base = weights.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? 13
        let full = document.string as NSString
        var paragraphs: [String] = []
        full.enumerateSubstrings(in: NSRange(location: 0, length: full.length), options: .byParagraphs) { text, range, _, _ in
            guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let first = document.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            let ratio = (first?.pointSize ?? base) / base
            let strong = first?.fontDescriptor.symbolicTraits.contains(.bold) == true
            let heading = ratio >= 1.7 ? "# " : ratio >= 1.3 ? "## " : ratio >= 1.15 && strong ? "### " : ""
            var line = ""
            document.enumerateAttributes(in: range) { attributes, part, _ in
                line += styled(full.substring(with: part), attributes, plain: !heading.isEmpty)
            }
            line = line.trimmingCharacters(in: .newlines)
            if let bullet = line.range(of: #"^\s*[•◦▪‣⁃]\s*"#, options: .regularExpression) { line.replaceSubrange(bullet, with: "- ") }
            else if let number = line.range(of: #"^\s*\d+\.\t"#, options: .regularExpression) {
                line.replaceSubrange(number, with: line[number].trimmingCharacters(in: .whitespaces) + " ")
            }
            paragraphs.append(heading + (heading.isEmpty ? line : line.trimmingCharacters(in: .whitespaces)))
        }
        return paragraphs.joined(separator: "\n\n") + "\n"
    }

    private static func styled(_ text: String, _ attributes: [NSAttributedString.Key: Any], plain: Bool) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let start = text.range(of: body) else { return text }
        let lead = text[..<start.lowerBound], tail = text[start.upperBound...]
        if let link = attributes[.link] { return "\(lead)[\(body)](\((link as? URL)?.absoluteString ?? "\(link)"))\(tail)" }
        let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        let mark = plain ? "" : (traits.contains(.bold) ? "**" : "") + (traits.contains(.italic) ? "*" : "")
        return "\(lead)\(mark)\(body)\(String(mark.reversed()))\(tail)"
    }

    // MARK: Таблицы

    /// Русский Excel сохраняет CSV через «;», а запятая там — десятичный знак.
    static func delimiter(of text: String) -> Character {
        func columns(_ delimiter: Character) -> Int {
            let rows = Converter.parseTable(String(text.prefix(20_000)), delimiter: delimiter).prefix(20).filter { $0 != [""] }
            // Последняя строка отрывка могла оборваться посередине.
            let whole = text.count > 20_000 && rows.count > 1 && rows.count < 20 ? rows.dropLast() : rows[...]
            guard let first = whole.first?.count, first > 1, whole.allSatisfy({ $0.count == first }) else { return 0 }
            return first
        }
        let semicolon = columns(";"), comma = columns(","), tab = columns("\t")
        if semicolon > 0, semicolon >= comma, semicolon >= tab { return ";" }
        return tab > comma ? "\t" : ","
    }

    // MARK: Субтитры

    /// «00:01.5 --> 00:02.000 align:start» → (начало, конец) в миллисекундах; часы в VTT необязательны.
    static func timing(_ line: String) -> (Int, Int)? {
        let halves = line.components(separatedBy: "-->")
        guard halves.count == 2, let start = milliseconds(halves[0]), let end = milliseconds(halves[1]) else { return nil }
        return (start, end)
    }

    private static func milliseconds(_ text: String) -> Int? {
        guard let token = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let halves = token.replacingOccurrences(of: ",", with: ".").components(separatedBy: ".")
        let clock = halves[0].components(separatedBy: ":").map { Int($0) }
        guard (2...3).contains(clock.count), !clock.contains(nil) else { return nil }
        let fraction = halves.count > 1 ? Int((halves[1] + "000").prefix(3)) : 0
        guard let fraction else { return nil }
        return clock.compactMap { $0 }.reduce(0) { $0 * 60 + $1 } * 1000 + fraction
    }

    static func stamp(_ value: Int, separator: String) -> String {
        String(format: "%02d:%02d:%02d", value / 3_600_000, value / 60_000 % 60, value / 1000 % 60)
            + separator + String(format: "%03d", value % 1000)
    }
}
