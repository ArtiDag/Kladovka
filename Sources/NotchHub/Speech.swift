import AppKit
import AVFoundation
import Speech

/// Речь в текст средствами macOS, без интернета. Русский и английский различаем сами: слушаем оба
/// языка сразу и берём тот, в котором система увереннее. Языки не скачиваем — берём установленные.
enum SpeechText {
    static var isSupported: Bool { if #available(macOS 26, *) { return true } else { return false } }

    static let missing = ConvertError(tr("Включи диктовку: Системные настройки → Клавиатура → Диктовка. macOS скачает распознавание речи.",
                                         "Turn on Dictation in System Settings → Keyboard so macOS downloads speech recognition."))

    /// Что распознал один язык.
    struct Track {
        var done = "", live = ""
        var sum = 0.0, count = 0, liveSum = 0.0, liveCount = 0
        var lastEnd: Double?
        var text: String { (done + live).trimmed }
        var confidence: Double { count + liveCount > 0 ? (sum + liveSum) / Double(count + liveCount) : 0 }

        /// Пауза длиннее секунды начинает новую строку: русский распознаётся без знаков препинания.
        mutating func add(_ words: [(text: String, start: Double?, end: Double?, confidence: Double?)], final: Bool, lines: Bool) {
            live = ""; liveSum = 0; liveCount = 0
            var piece = "", end = lastEnd
            for w in words {
                if lines, let start = w.start, let e = end, start - e > 1, !(done + piece).trimmed.isEmpty {
                    piece = piece.trimmingCharacters(in: .whitespaces) + "\n" + w.text.trimmingCharacters(in: .whitespaces).capitalizedFirst
                } else { piece += w.text }
                if let e = w.end { end = e }
                if let c = w.confidence { if final { sum += c; count += 1 } else { liveSum += c; liveCount += 1 } }
            }
            let glue = done.isEmpty || done.last?.isWhitespace == true || piece.first?.isWhitespace == true || piece.isEmpty ? "" : " "
            if final { done += glue + piece; lastEnd = end } else { live = glue + piece }
        }
    }

    static func best(_ tracks: [Track]) -> Track? { tracks.filter { !$0.text.isEmpty }.max { $0.confidence < $1.confidence } }

    // MARK: Файл

    @available(macOS 26, *)
    static func installedLocales() async -> [Locale] {
        let all = await DictationTranscriber.installedLocales
        return ["ru", "en"].compactMap { code in all.first { $0.language.languageCode?.identifier == code } }
    }

    @available(macOS 26, *)
    private static func transcriber(_ locale: Locale, live: Bool) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: live ? [.volatileResults] : [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    @available(macOS 26, *)
    private static func words(_ text: AttributedString) -> [(text: String, start: Double?, end: Double?, confidence: Double?)] {
        text.runs.map { (String(text[$0.range].characters), $0.audioTimeRange?.start.seconds, $0.audioTimeRange?.end.seconds, $0.transcriptionConfidence) }
    }

    /// Текст из аудио или видео. Язык выбираем по первым 40 секундам, дальше слушаем только его.
    @available(macOS 26, *)
    static func transcribe(_ src: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        var locales = await installedLocales()
        guard !locales.isEmpty else { throw missing }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-speech-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let audio = try await audioFile(src, work: work)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        guard duration > 0.1 else { throw ConvertError(tr("в файле нет звука", "the file has no sound")) }
        if locales.count > 1, duration > 60 {
            let sample = work.appendingPathComponent("sample.caf")
            let frames = AVAudioFrameCount(40 * audio.processingFormat.sampleRate)
            if let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: frames) {
                try audio.read(into: buffer, frameCount: frames)
                do { try AVAudioFile(forWriting: sample, settings: audio.processingFormat.settings).write(from: buffer) }
                let tracks = try await run(try AVAudioFile(forReading: sample), locales, duration: 40) { _ in }
                if let index = tracks.indices.filter({ !tracks[$0].text.isEmpty }).max(by: { tracks[$0].confidence < tracks[$1].confidence }) { locales = [locales[index]] }
            }
            audio.framePosition = 0
        }
        guard let text = best(try await run(audio, locales, duration: duration, progress: progress))?.text else {
            throw ConvertError(tr("речь не найдена", "no speech found"))
        }
        return text.capitalizedFirst
    }

    @available(macOS 26, *)
    private static func run(_ audio: AVAudioFile, _ locales: [Locale], duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws -> [Track] {
        try Task.checkCancellation()
        let modules = locales.map { transcriber($0, live: false) }
        let analyzer = SpeechAnalyzer(modules: modules)
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: (Int, Track)?.self) { group in
                for (i, m) in modules.enumerated() {
                    group.addTask {
                        var track = Track()
                        for try await r in m.results where r.isFinal {
                            track.add(words(r.text), final: true, lines: true)
                            progress(min(0.99, r.range.end.seconds / duration))
                        }
                        return (i, track)
                    }
                }
                group.addTask {
                    if let end = try await analyzer.analyzeSequence(from: audio) { try await analyzer.finalizeAndFinish(through: end) }
                    else { await analyzer.cancelAndFinishNow() }
                    return nil
                }
                var tracks = [Track](repeating: Track(), count: modules.count)
                for try await r in group { if let r { tracks[r.0] = r.1 } }
                try Task.checkCancellation()
                return tracks
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }

    /// Звук читаем напрямую; из остальных контейнеров достаём средствами macOS, затем ffmpeg, если он есть.
    private static func audioFile(_ src: URL, work: URL) async throws -> AVAudioFile {
        if let file = try? AVAudioFile(forReading: src), file.length > 0 { return file }
        let asset = AVURLAsset(url: src)
        if let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
           let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
            let out = work.appendingPathComponent("audio.m4a")
            session.outputURL = out; session.outputFileType = .m4a
            await session.export()
            if let file = try? AVAudioFile(forReading: out) { return file }
        }
        if let ffmpeg = Converter.ffmpeg {
            let out = work.appendingPathComponent("audio.wav")
            _ = Shell.run(ffmpeg, ["-nostdin", "-v", "error", "-i", src.path, "-vn", "-ac", "1", "-ar", "16000", out.path])
            if let file = try? AVAudioFile(forReading: out), file.length > 0 { return file }
        }
        throw ConvertError(tr("в файле нет звука или формат не поддерживается", "the file has no sound or its format isn't supported"))
    }

    // MARK: Живая речь

    /// Поток звука → текст, пока поток не закончится. `update` получает лучший вариант на сейчас.
    @available(macOS 26, *)
    static func listen(_ audio: AsyncStream<AVAudioPCMBuffer>, update: @escaping @MainActor @Sendable (String) -> Void) async throws {
        let locales = await installedLocales()
        guard !locales.isEmpty else { throw missing }
        let modules = locales.map { transcriber($0, live: true) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else { throw missing }
        let analyzer = SpeechAnalyzer(modules: modules)
        let board = Board(count: modules.count)
        let input = AsyncStream<AnalyzerInput> { out in
            let feed = Task {
                var converter: AVAudioConverter?
                for await buffer in audio {
                    if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
                    if let converted = convert(buffer, converter, format) { out.yield(AnalyzerInput(buffer: converted)) }
                }
                out.finish()
            }
            out.onTermination = { _ in feed.cancel() }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (i, m) in modules.enumerated() {
                group.addTask {
                    for try await r in m.results { await update(board.add(i, words(r.text), final: r.isFinal)) }
                }
            }
            group.addTask {
                if let end = try await analyzer.analyzeSequence(input) { try await analyzer.finalizeAndFinish(through: end) }
                else { await analyzer.cancelAndFinishNow() }
            }
            try await group.waitForAll()
        }
    }

    private actor Board {
        var tracks: [Track]
        init(count: Int) { tracks = .init(repeating: Track(), count: count) }
        func add(_ i: Int, _ words: [(text: String, start: Double?, end: Double?, confidence: Double?)], final: Bool) -> String {
            tracks[i].add(words, final: final, lines: false)
            return SpeechText.best(tracks)?.text ?? ""
        }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter?, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let converter, buffer.frameLength > 0,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64) else { return nil }
        var given = false, error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}

// MARK: - Пример, сказанный вслух

/// Система сама пишет «15% от 8400» и «1250 × 12», но часть слов оставляет словами.
enum SpokenMath {
    private static let units: [String: Double] = [
        "ноль": 0, "один": 1, "одна": 1, "одну": 1, "два": 2, "две": 2, "три": 3, "четыре": 4, "пять": 5, "шесть": 6, "семь": 7, "восемь": 8, "девять": 9,
        "десять": 10, "одиннадцать": 11, "двенадцать": 12, "тринадцать": 13, "четырнадцать": 14, "пятнадцать": 15, "шестнадцать": 16, "семнадцать": 17,
        "восемнадцать": 18, "девятнадцать": 19, "двадцать": 20, "тридцать": 30, "сорок": 40, "пятьдесят": 50, "шестьдесят": 60, "семьдесят": 70,
        "восемьдесят": 80, "девяносто": 90, "сто": 100, "двести": 200, "триста": 300, "четыреста": 400, "пятьсот": 500, "шестьсот": 600, "семьсот": 700,
        "восемьсот": 800, "девятьсот": 900,
        "двух": 2, "трех": 3, "четырех": 4, "пяти": 5, "шести": 6, "семи": 7, "восьми": 8, "девяти": 9, "десяти": 10, "двадцати": 20, "тридцати": 30,
        "сорока": 40, "пятидесяти": 50, "шестидесяти": 60, "семидесяти": 70, "восьмидесяти": 80, "девяноста": 90, "ста": 100, "двухсот": 200, "трехсот": 300,
        "четырехсот": 400, "пятисот": 500, "шестисот": 600, "семисот": 700, "восьмисот": 800, "девятисот": 900,
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30,
        "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    private static let ordinals = ["втор", "треть?", "четверт", "пят", "шест", "седьм", "восьм", "девят", "десят"]

    /// Продолжение уже набранного: «+ 5» дописывается, а повторённый знак не удваивается.
    static func join(_ before: String, _ said: String) -> String {
        var head = before.trimmed
        guard !head.isEmpty, !said.isEmpty else { return said.isEmpty ? before : said }
        let signs = "+-−×÷*/^"
        let starts = said.first.map { signs.contains($0) } == true
        guard starts || head.last.map({ signs.contains($0) }) == true else { return said }
        if starts, !(said.first == "-" && head.last.map { "×÷*/^".contains($0) } == true) {
            while let last = head.last, signs.contains(last) { head = String(head.dropLast()).trimmed }
        }
        return head.isEmpty ? said : head + " " + said
    }

    static func expression(_ spoken: String) -> String {
        var s = " " + spoken.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "\n", with: " ") + " "
        func swap(_ pattern: String, _ to: String) { s = s.replacingOccurrences(of: pattern, with: to, options: .regularExpression) }
        let l = "(?<![a-zа-я])", r = "(?![a-zа-я])"
        swap(#"[.?!…]+\s*$"#, " ")
        swap(l + "(?:сколько будет|посчитай|вычисли|how much is|what is|what's|calculate)" + r, " ")
        swap(l + "(?:равно|равняется|equals)" + r + #"\s*$"#, " ")
        swap(l + #"(?:открыва[а-я]*|открыть|открой)\s*\("#, "(")
        swap(#"\)\s*(?:закрыва[а-я]*|закрыть|закрой)"# + r, ")")
        swap(l + #"(?:скобк[а-я]+\s+откр[а-я]+|откр[а-я]+\s+скобк[а-я]+|open (?:parenthesis|bracket))"# + r, "(")
        swap(l + #"(?:скобк[а-я]+\s+закр[а-я]+|закр[а-я]+\s+скобк[а-я]+|close (?:parenthesis|bracket))"# + r, ")")
        // «Раздели 90 на 3», «умножь 5 на 4»: знак стоит между числами.
        swap(l + #"(?:раз|по)дел[а-я]*\s+(?!на\s)([^+×÷]{1,30}?)\s+на\s"#, "$1 ÷ ")
        swap(l + #"(?:у|по)множ[а-я]*\s+(?!на\s)([^+×÷]{1,30}?)\s+на\s"#, "$1 × ")
        swap(l + #"(?:(?:у|по)множ[а-я]*(?:\s+на)?|times|multiply by|multiplied by)"# + r, "×")
        swap(l + #"(?:(?:раз|по)дел[а-я]*(?:\s+на)?|дел[а-я]+\s+на|divide by|divided by)"# + r, "÷")
        swap(l + "(?:плюс|прибав[а-я]*|добав[а-я]*|plus)" + r, "+")
        swap(l + "(?:минус|отним[а-я]*|отнять|выч[ие]т[а-я]*|вычесть|minus)" + r, "-")
        // Степени: «в квадрат», «в третьей степени», «в 5-й степени», «в степени 5».
        let nth = #"(?:-?(?:й|ой|ей|ю|ую|ью|я|ая|th|rd|nd))?"#
        for (k, word) in ordinals.enumerated() { swap(l + word + #"(?:ой|ую|ая|ый|ей|ью|ья|ою)?"# + r + #"(?=\s+(?:степен|корен))"#, String(k + 2)) }
        func power(_ n: Substring) -> String { String(n.compactMap { $0.wholeNumberValue }.map { Array("⁰¹²³⁴⁵⁶⁷⁸⁹")[$0] }) }
        let root = #"(?:корень|корня|корнем)"#, of = #"(?:\s+(?:из|от))?(?:\s+числа)?"#
        swap(l + #"(?:кубическ[а-я]+\s+"# + root + "|" + root + #"\s+кубическ[а-я]+)"# + of + r, " ³√ ")
        swap(l + #"(?:the\s+)?cube root of"# + r, " ³√ ")
        while let m = s.range(of: l + root + #"\s+(\d{1,2})"# + nth + #"\s+степени"# + of + r, options: .regularExpression)
                ?? s.range(of: l + #"(\d{1,2})"# + nth + #"\s+"# + root + of + r, options: .regularExpression) {
            s.replaceSubrange(m, with: " " + power(s[m].filter(\.isNumber)[...]) + "√ ")
        }
        swap(l + #"(?:(?:квадратн[а-я]+|арифметическ[а-я]+)\s+)*"# + root + #"(?:\s+квадратн[а-я]+)?"# + of + r, " √ ")
        swap(l + #"(?:the\s+)?square root(?:\s+of)?"# + r, " √ ")
        swap(l + #"(?:в квадрате?|squared)"# + r, "^2")
        swap(l + #"(?:в кубе?(?!\s*[²³])|cubed)"# + r, "^3")
        swap(l + #"(?:во?|to the)\s+(\d{1,3})"# + nth + #"\s+(?:степен[а-я]*|power)"# + r, "^$1")
        swap(l + #"(?:в степен[ьи]|to the power of)"# + r, "^")
        // Функции
        for (word, name) in [("котангенс", "ctg"), ("тангенс", "tan"), ("косинус", "cos"), ("синус", "sin"), (#"натуральн[а-я]+\s+логарифм"#, "ln"), ("логарифм", "lg"), ("модул", "abs"),
                             ("факториал", "факториал")] { swap(l + word + "[а-я]*" + r, " " + name + " ") }
        for (word, name) in [("cotangent", "ctg"), ("tangent", "tan"), ("cosine", "cos"), ("sine", "sin"), ("natural log(?:arithm)?", "ln"), ("log(?:arithm)?", "lg"), ("factorial", "факториал")] {
            swap(l + word + r, " " + name + " ")
        }
        swap(l + #"(?:число\s+)?(?:пи|pi)"# + r, " π ")
        // Знаки отдельно от чисел: распознавание пишет и «5 +3», и «5+ 3».
        swap("([+×÷])", " $1 ")
        swap(#"(?<=\s)[-−–](?=[\d(√π])"#, "- ")
        swap(#"\s*"# + l + "(?:процент[а-я]*|percent)" + r, "%")
        swap(#"(?<=\d)\s*тысяч[а-я]*"# + r, " тыс")
        swap(#"(?<=\d)\s*миллион[а-я]*"# + r, " млн")
        // Оставшиеся числа словами: «два ^ 10», «сто двадцать».
        var out: [String] = [], total = 0.0, part = 0.0, open = false
        func close() { if open { out.append(String(Int(total + part))); total = 0; part = 0; open = false } }
        for word in s.split(separator: " ").map(String.init) {
            let bare = word.hasSuffix("%") ? String(word.dropLast()) : word
            if let n = units[bare] { part += n; open = true; if bare != word { close(); out[out.count - 1] += "%" } }
            else if bare == "hundred", open { part *= 100 }
            else if word.hasPrefix("тысяч") || word == "thousand", open || out.last.flatMap(Double.init) == nil { total += max(part, 1) * 1000; part = 0; open = true }
            else { close(); out.append(word) }
        }
        close()
        return onlyMath(out).joined(separator: " ").replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")").replacingOccurrences(of: "√ ", with: "√").trimmed
    }

    /// Остаются числа, знаки и скобки. «В общем, смотри, надо…» и недоговорённое в конце пропадают.
    private static func onlyMath(_ words: [String]) -> [String] {
        let words = words.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?…")) }.filter { !$0.isEmpty }
        // «20 кг в фунты»: единицы нужны, только если это действительно перевод единиц.
        if words.count <= 60, words.contains(where: { ["в", "to", "in", "into"].contains($0) }) {
            var best: ArraySlice<String> = []
            for from in words.indices where words[from].contains(where: \.isNumber) || words[from].hasPrefix("(") {
                for to in words.indices.reversed() where to > from + 1 && to - from >= best.count {
                    let part = words[from...to]
                    guard part.contains(where: { ["в", "to", "in", "into"].contains($0) }), part.last?.contains(where: \.isLetter) == true else { continue }
                    if case .answer? = Calculator.evaluate(part.joined(separator: " ")) { best = part }
                }
            }
            if !best.isEmpty { return Array(best) }
        }
        func isMath(_ w: String) -> Bool { w.contains(where: \.isNumber) || Calculator.isFunction(w) || w.allSatisfy { "+-−×÷*/^√()%π".contains($0) } }
        let signs: Set<String> = ["+", "-", "−", "×", "÷", "*", "/", "^"]
        var out: [String] = [], factorial = false
        for (i, word) in words.enumerated() {
            // «5кг», «covid19»: из слова с цифрами берём только число.
            var w = word
            if w.contains(where: \.isNumber), w.contains(where: \.isLetter), w.range(of: #"^[\d(].*\d\)*[xх][\d(]|(?:тыс|млн|млрд|к|k)$|(?:sin|cos|tan|ctg|ln|lg|log)[\d(]|π"#, options: .regularExpression) == nil {
                w = w.filter { !$0.isLetter }
                if !w.contains(where: \.isNumber) { continue }
            }
            if w == "факториал" {
                if let last = out.last?.last, last.isNumber || last == ")" { out[out.count - 1] += "!" } else { factorial = true }
            } else if isMath(w) {
                // Знак, слова, тот же знак ещё раз: остаётся один, последний. «× - 5» — это минус у числа.
                if signs.contains(w), let last = out.last, signs.contains(last) {
                    let negative = (w == "-" || w == "−") && !["+", "-", "−"].contains(last)
                    if !negative { while let last = out.last, signs.contains(last) { out.removeLast() } }
                }
                if factorial, w.last?.isNumber == true { w += "!"; factorial = false }
                out.append(w)
            } else if ["тыс", "млн", "млрд"].contains(w), out.last?.last?.isNumber == true { out.append(w) }
            else if ["от", "of"].contains(w), out.last?.hasSuffix("%") == true, i + 1 < words.count, words[(i + 1)...].contains(where: isMath) { out.append(w) }
        }
        while let last = out.last, last.allSatisfy({ "+-−×÷*/^√(⁰¹²³⁴⁵⁶⁷⁸⁹".contains($0) }) || last == "от" || last == "of" || Calculator.isFunction(last) { out.removeLast() }
        return out
    }
}

// MARK: - Микрофон

/// Голосовой ввод: включается только кнопкой, выключается сам после паузы.
@MainActor
final class VoiceInput: ObservableObject {
    enum Phase: Equatable { case idle, starting, listening, failed(String, settings: Bool) }
    @Published private(set) var phase = Phase.idle
    var isActive: Bool { phase == .starting || phase == .listening }

    /// Источник звука; в проверках вместо микрофона подставляется файл.
    typealias Source = @MainActor () throws -> (stream: AsyncStream<AVAudioPCMBuffer>, stop: () -> Void)
    private let source: Source
    private let permission: () async -> Bool
    private var stopSource: (() -> Void)?
    private var task: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var generation = 0

    init(source: @escaping Source = VoiceInput.microphone,
         permission: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }) {
        self.source = source; self.permission = permission
    }

    func toggle(pause: Double, update: @escaping @MainActor (String) -> Void) {
        if isActive { stop() } else { start(pause: pause, update: update) }
    }

    private func start(pause: Double, update: @escaping @MainActor (String) -> Void) {
        guard #available(macOS 26, *) else { return }
        generation += 1
        let mine = generation
        phase = .starting
        task = Task { [weak self] in
            guard let self else { return }
            guard await self.permission() else {
                if mine == self.generation { self.phase = .failed(tr("Нет доступа к микрофону", "No microphone access"), settings: true) }
                return
            }
            guard mine == self.generation else { return }
            do {
                let audio = try self.source()
                self.stopSource = audio.stop
                self.phase = .listening
                var heard = "", changed = Date(), started = Date()
                self.watch = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard let self, mine == self.generation, !Task.isCancelled else { return }
                        let quiet = Date().timeIntervalSince(changed)
                        if heard.isEmpty ? Date().timeIntervalSince(started) > 8 : quiet > pause { self.stop(); return }
                    }
                }
                try await SpeechText.listen(audio.stream) { [weak self] text in
                    guard let self, mine == self.generation, !text.isEmpty, text != heard else { return }
                    heard = text; changed = Date()
                    update(text)
                }
                guard mine == self.generation else { return }
                self.finish(heard.isEmpty ? .failed(tr("Ничего не слышно", "Didn't hear anything"), settings: false) : .idle)
            } catch {
                guard mine == self.generation else { return }
                self.finish(.failed(error.localizedDescription, settings: false))
            }
        }
    }

    private func finish(_ next: Phase) {
        watch?.cancel(); watch = nil
        stopSource?(); stopSource = nil
        phase = next
    }

    /// Договорили: микрофон выключаем сразу, последние слова ещё дораспознаются.
    func stop() {
        if phase == .starting { cancel(); return }
        watch?.cancel(); watch = nil
        stopSource?(); stopSource = nil
    }

    /// Закрыли чёлку или сменили раздел: дальше ничего не вписываем.
    func cancel() {
        generation += 1
        finish(.idle)
        task = nil
    }

    static func microphone() throws -> (stream: AsyncStream<AVAudioPCMBuffer>, stop: () -> Void) {
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw ConvertError(tr("Микрофон не найден", "No microphone found")) }
        let (stream, out) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        install(engine.inputNode, format, out)
        do { try engine.start() } catch { engine.inputNode.removeTap(onBus: 0); out.finish(); throw error }
        return (stream, { engine.inputNode.removeTap(onBus: 0); engine.stop(); out.finish() })
    }
    /// Вне главного потока: звук приходит на своём.
    private nonisolated static func install(_ node: AVAudioInputNode, _ format: AVAudioFormat, _ out: AsyncStream<AVAudioPCMBuffer>.Continuation) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in out.yield(buffer) }
    }
}
