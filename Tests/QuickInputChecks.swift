import AppKit
import AVFoundation
import SwiftUI

/// Проверки вкладки «Быстрый ввод». Режимы: logic — вычисления, даты, хранилище;
/// ui — снимки разделов, распознавание текста и поведение настоящего окна чёлки.
@main struct QuickInputChecks {
    static var passed = 0, failed = 0
    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failed += 1; print("FAIL: \(name) \(detail())") }
    }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        Lang.modeForTests = "ru"
        let suite = TestSettings.suite("Kladovka.QuickChecks." + UUID().uuidString)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        if CommandLine.arguments.contains("ui") { try await UIChecks.run(defaults) }
        else if CommandLine.arguments.contains("speech") { try await speech(defaults) }
        else { spoken(); calculator(); reminders(); ReminderPhrases.run { check($0, $1, $2) }; repeating(); waiting(); timeSteps(); dayTimes(); ringTones(); await updates(); try await stores(defaults); await translator() }
        print("RESULT: \(passed) passed, \(failed) failed")
        defaults.removePersistentDomain(forName: suite)
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: Калькулятор

    static func calculator() {
        func text(_ s: String) -> String? {
            switch Calculator.evaluate(s) { case .answer(let a)?: return a.text.replacingOccurrences(of: "\u{202F}", with: " "); case .divisionByZero?: return "÷0"; case .tooLarge?: return "∞"; case nil: return nil }
        }
        let cases: [(String, String?)] = [
            ("15% от 8400", "1 260"), ("1250 × 12 + 15%", "17 250"), ("20 кг в фунты", "44,09 фунт."), ("96 000 / 4", "24 000"),
            ("2+2", "4"), ("2+2=", "4"), ("0,1+0,2", "0,3"), ("0.1 + 0.2", "0,3"), ("2+2*2", "6"), ("(2+2)*2", "8"), ("2(3+4)", "14"),
            ("-5+3", "-2"), ("5--3", "8"), ("-2^2", "-4"), ("2^10", "1 024"), ("2^3^2", "512"), ("10/4", "2,5"), ("10:4", "2,5"), ("1/3", "0,3333333333"),
            ("200-15%", "170"), ("200*15%", "30"), ("50%", "0,5"), ("100 + 50 * 10%", "105"), ("√16", "4"), ("корень 81 + 1", "10"), ("2х3", "6"), ("2 x 3", "6"),
            ("8 400 + 1", "8 401"), ("1 250 000 / 2", "625 000"), ("1500₽ * 3", "4 500"), ("300 руб + 200 руб", "500"), ("5 тыс + 1", "5 001"), ("1,5 млн / 3", "500 000"),
            ("7", "7"), ("5/0", "÷0"), ("0/0", "÷0"), ("5/(3-3)", "÷0"), ("1250 *", nil), ("(2+3", nil), ("2+3)", nil), ("привет", nil), ("", nil), ("12 345 6", nil), ("1250 12", nil), ("√-4", nil), ("%", nil), ("3 яблока", nil),
            ("100 см в дюймы", "39,37 дюйм."), ("1 миля в км", "1,61 км"), ("5 фунтов в кг", "2,27 кг"), ("0 c в f", "32 °F"), ("212 f в c", "100 °C"), ("-40 c to f", "-40 °F"), ("36,6 °c в °f", "97,88 °F"),
            ("90 км/ч в м/с", "25 м/с"), ("1 гб в мб", "1 000 МБ"), ("6 соток в м2", "600 м²"), ("90 мин в часы", "1,5 ч"), ("2+3 км в м", "5 000 м"), ("1 мм в км", "0,000001 км"),
            ("√16", "4"), ("корень из 16", "4"), ("³√27", "3"), ("∛-8", "-2"), ("⁴√81 + 1", "4"), ("²√-4", nil), ("5²", "25"), ("2¹⁰", "1 024"), ("2³ + 1", "9"),
            ("5!", "120"), ("0!", "1"), ("3! × 2", "12"), ("171!", nil), ("2,5!", nil), ("sin 30", "0,5"), ("sin(30) + 1", "1,5"), ("cos 60", "0,5"), ("sin 180", "0"), ("sin(π/2)", "1"), ("sin 2π", "0"), ("sin -30", "-0,5"),
            ("tg 45", "1"), ("tan 90", nil), ("ctg 45", "1"), ("ln 1", "0"), ("lg 1000", "3"), ("log2(8)", "3"), ("log(100)", "2"), ("ln 0", nil), ("модуль -5", "5"), ("2sin 30", "1"), ("sin", nil), ("10 м² в сотки", "0,1 сот."),
            ("5 кг в метры", nil), ("20 кг в", nil), ("кг в фунты", nil), ("999999999999*10", "9 999 999 999 990"), ("1e5", nil), ("9^99", "2,95127e+94"), ("9^999", "∞"), ("0^-1", "÷0"), ("9^999/2", "∞"), ("(0-8)^0,5", nil), ("1e+24 + 1", "1e+24"), ("1,5e+16 / 3", "5e+15"), ("2e-3 * 2", "0,004"), ("1,5,5", nil), ("1.234.567 + 1", "1 234 568"), ("1.2.3", nil),
        ]
        for (input, want) in cases { let got = text(input); check("пример «\(input)»", got == want, "→ \(got ?? "nil"), ждали \(want ?? "nil")") }
        check("слишком большое число не падает", Calculator.evaluate("9^999") != nil)
        check("копируется без пробелов", { if case .answer(let a)? = Calculator.evaluate("1250*12") { return a.copy == "15000" }; return false }())
        for s in ["15% от 8400", "20 кг в фунты", "120*3"] { check("подсказка «\(s)»", Calculator.hint(s) != nil) }
        for s in ["+7 900 123-45-67", "8 900 123-45-67", "2026-12-23", "23/12", "23.12", "23/12/2026", "15:00", "Позвонить в 15:00", "Купить 2 яблока", "7"] { check("нет подсказки «\(s)»", Calculator.hint(s) == nil) }
        Lang.modeForTests = "en"
        for (i, w) in [("1,250 * 2", "2,500"), ("15% of 8,400", "1,260"), ("20 kg to lb", "44.09 lb"), ("1,250.50 + 1", "1,251.5"), ("10 in in cm", "25.4 cm"), ("0,5 + 1", "1.5")] { check("en «\(i)»", text(i) == w, "→ \(text(i) ?? "nil")") }
        Lang.modeForTests = "ru"
        // Случайный ввод: не падать и не зависать.
        var g = SystemRandomNumberGenerator(); let letters = Array("0123456789 +-*/^()%√,.xхвкг от=:")
        let start = Date()
        for _ in 0..<20_000 { _ = Calculator.evaluate(String((0..<Int.random(in: 0...24, using: &g)).map { _ in letters.randomElement(using: &g)! })) }
        for deep in ["(", "-", "√", "2^"] { _ = Calculator.evaluate(String(repeating: deep, count: 390 / deep.count) + "1") }
        check("случайный ввод разбирается быстро", Date().timeIntervalSince(start) < 20, "\(Date().timeIntervalSince(start)) с")
    }

    // MARK: Речь

    @MainActor static func spoken() {
        for (said, want) in [("15% от 8400", "15% от 8400"), ("1250 × 12 + 15%", "1250 × 12 + 15%"), ("2000 ÷ 4.", "2000 ÷ 4"), ("Открывается (3 + 4) × 2", "(3 + 4) × 2"),
                             ("Корень из 16", "√16"), ("корень 16", "√16"), ("квадратный корень из числа 16 плюс 2", "√16 + 2"), ("кубический корень из 27", "³√27"), ("корень третьей степени из двадцати семи", "³√27"), ("корень 4-й степени из 81", "⁴√81"),
                             ("пять в третьей степени", "5 ^3"), ("5 в 4 степени", "5 ^4"), ("возведи 5 в квадрат", "5 ^2"), ("2 в кубе", "2 ^3"), ("синус 30 градусов", "sin 30"), ("косинус шестидесяти", "cos 60"), ("котангенс 45", "ctg 45"), ("факториал пяти", "5!"), ("5 факториал плюс 1", "5! + 1"),
                             ("натуральный логарифм 10", "ln 10"), ("2 умножить на пи", "2 × π"), ("5 + ну вот это самое + 3", "5 + 3"), ("5 плюс так погоди плюс 3", "5 + 3"), ("5 + так нет минус 3", "5 - 3"), ("5 +так +3", "5 + 3"), ("5 умножить эээ умножить на 3", "5 × 3"),
                             ("5 умножить на минус 3", "5 × - 3"), ("10 минус эээ минус 3", "10 - 3"), ("посчитай корень", ""), ("5кг плюс 3", "5 + 3"), ("Два в степени 10", "2 ^ 10"), ("Сколько будет сто двадцать пять плюс пять", "125 + 5"), ("тысяча двести умножить на три", "1200 × 3"),
                             ("две тысячи разделить на четыре", "2000 ÷ 4"), ("двадцать процентов от пятисот", "20% от 500"), ("5 в квадрате", "5 ^2"),
                             ("20 кг в фунты", "20 кг в фунты"),
                             ("в общем смотри надо 6000 × 1 000 000 ÷ 2 300 и приба", "6000 × 1 000 000 ÷ 2 300"), ("Ну давай 5 + 3, а потом ещё умножь на 2", "5 + 3 × 2"),
                             ("мне нужно перевести 20 кг в фунты пожалуйста", "20 кг в фунты"), ("в общем 100 разделить на 4 и прибавить 7 рублей", "100 ÷ 4 + 7"), ("раздели 90 на 3", "90 ÷ 3"), ("умножь пять на четыре и прибавь 1", "5 × 4 + 1"), ("от 10 отними 3", "10 - 3"),
                             ("надо посчитать 15% от 8400 рублей", "15% от 8400"), ("привет как дела", ""), ("отними 5", "- 5"), ("6000 с копейками плюс 5", "6000 + 5"), ("скобка открывается 2 плюс 3 скобка закрывается умножить на 4", "(2 + 3) × 4"), ("7 минус 2 равно", "7 - 2"),
                             ("12×5+3", "12 × 5 + 3"), ("What is fifteen percent of 200?", "15% of 200"), ("two hundred plus three", "200 + 3")] {
            let got = SpokenMath.expression(said); check("сказано «\(said)»", got == want, "→ \(got)")
        }
        for (said, want) in [("Открывается (3 + 4) × 2", 14.0), ("Корень из 16", 4), ("Два в степени 10", 1024), ("5 в квадрате", 25), ("2000 ÷ 4", 500), ("5 тысяч + 1", 5001), ("1,5 миллиона разделить на 3", 500_000), ("скобка открывается 2 плюс 3 скобка закрывается умножить на 4", 20)] {
            if case .answer(let a)? = Calculator.evaluate(SpokenMath.expression(said)) { check("ответ на «\(said)»", a.value == want, a.text) } else { check("ответ на «\(said)»", false) }
        }
        for (before, said, want) in [("5 +", "+ 3", "5 + 3"), ("5 +", "3", "5 + 3"), ("5", "+ 3", "5 + 3"), ("5 +", "- 3", "5 - 3"), ("5 ×", "- 3", "5 × - 3"), ("5 + 3", "7 × 2", "7 × 2"), ("5 + 3", "", "5 + 3"), ("", "2 + 2", "2 + 2")] {
            let got = SpokenMath.join(before, said); check("«\(before)» и сказано «\(said)»", got == want, "→ \(got)")
        }
        let typed = QuickInputModel(defaults: UserDefaults(suiteName: TestSettings.suite("kladovka-typed-words"))!)
        for (text, want) in [("корень из 16 плюс 2", 6.0), ("5 в кубе", 125), ("кубический корень из 27", 3), ("раздели 90 на 3", 30), ("купить 5 роз", nil), ("5 + 3 +", nil), ("встреча 12 в 5", nil)] as [(String, Double?)] {
            typed.expression = text
            var got: Double?; if case .answer(let a)? = typed.outcome { got = a.value }
            check("набрано словами «\(text)»", got == want, "→ \(String(describing: got))")
        }
        UserDefaults().removePersistentDomain(forName: TestSettings.suite("kladovka-typed-words"))
        var t = SpeechText.Track()
        t.add([("Привет", 0, 1, 0.9), (" коллеги", 1, 2, 0.9), (" второе", 4, 5, 0.9)], final: true, lines: true)
        check("пауза начинает новую строку", t.text == "Привет коллеги\nВторое", t.text.debugDescription)
    }

    /// Чёрное видео: без звука (mute.mp4) и со звуком long.aiff.
    static func video(_ base: URL) async throws {
        let mute = base.appendingPathComponent("mute.mp4")
        let writer = try AVAssetWriter(outputURL: mute, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for i in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var pixels: CVPixelBuffer?; CVPixelBufferCreate(nil, 160, 120, kCVPixelFormatType_32BGRA, nil, &pixels); adaptor.append(pixels!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 1))
        }
        input.markAsFinished(); await writer.finishWriting()
        let sound = AVURLAsset(url: base.appendingPathComponent("long.aiff")), mix = AVMutableComposition()
        for (asset, type) in [(AVURLAsset(url: mute), AVMediaType.video), (sound, .audio)] {
            let track = try await asset.loadTracks(withMediaType: type)[0], length = try await asset.load(.duration)
            try mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: .zero)
        }
        for (name, type) in [("video.mp4", AVFileType.mp4), ("video.mov", .mov)] {
            let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetMediumQuality)!
            export.outputURL = base.appendingPathComponent(name); export.outputFileType = type; await export.export()
        }
    }

    /// Настоящее распознавание: записи голосами macOS из папки SPEECH_SAMPLES.
    @MainActor static func speech(_ defaults: UserDefaults) async throws {
        guard #available(macOS 26, *), let dir = ProcessInfo.processInfo.environment["SPEECH_SAMPLES"] else { print("Речь: пропущено"); return }
        let base = URL(fileURLWithPath: dir)
        func words(_ name: String) async -> String { do { return try await SpeechText.transcribe(base.appendingPathComponent(name)) { _ in } } catch { return "ОШИБКА: \(error.localizedDescription)" } }
        let long = await words("long.aiff"); check("русская запись", long.contains("договориться о встрече с подрядчиком") && long.contains("\n"), long)
        let en = await words("elong.aiff"); check("английская запись", en.contains("close the report by Friday"), en)
        let big = await words("big.m4a"); check("запись длиннее минуты целиком", big.components(separatedBy: "презентацию").count == 7, big)
        try await video(base)
        for v in ["video.mp4", "video.mov"] { let s = await words(v); check("видео \(v)", s.contains("презентацию"), s) }
        let quiet = await words("silence.wav"); check("тишина — понятная ошибка", quiet.contains("речь не найдена"), quiet)
        let mute = await words("mute.mp4"); check("видео без звука — понятная ошибка", mute.contains("нет звука") && FileManager.default.fileExists(atPath: base.appendingPathComponent("mute.mp4").path), mute)
        let out = try await Converter.perform("aud.text", base.appendingPathComponent("elong.aiff")) { _ in }
        check("текст лёг рядом с записью", out.pathExtension == "txt" && (try? String(contentsOf: out, encoding: .utf8))?.contains("Friday") == true); try? FileManager.default.removeItem(at: out)
        let slow = Task { try await SpeechText.transcribe(base.appendingPathComponent("big.m4a")) { _ in } }; try await Task.sleep(nanoseconds: 300_000_000); slow.cancel(); let t0 = Date()
        let r = await slow.result; if case .success = r { check("расшифровку можно остановить", false) } else { check("расшифровку можно остановить", Date().timeIntervalSince(t0) < 3) }

        // Диктовка: файл вместо микрофона, в реальном темпе; потом тишина.
        final class Flag: @unchecked Sendable { var stopped = false }
        func voice(_ file: String, _ flag: Flag, allowed: Bool = true) -> VoiceInput {
            VoiceInput(source: {
                let (stream, out) = AsyncStream<AVAudioPCMBuffer>.makeStream()
                let f = try AVAudioFile(forReading: base.appendingPathComponent(file))
                let feed = Task.detached {
                    let n = AVAudioFrameCount(f.processingFormat.sampleRate / 10)
                    while !Task.isCancelled {
                        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!
                        if f.framePosition < f.length { try? f.read(into: b, frameCount: n) } else { b.frameLength = n; memset(b.floatChannelData![0], 0, Int(n) * 4) }
                        out.yield(b); try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
                return (stream, { feed.cancel(); out.finish(); flag.stopped = true })
            }, permission: { allowed })
        }
        func dictate(_ file: String, _ prepare: (QuickInputModel) -> Void) async -> (QuickInputModel, Bool, Double) {
            let flag = Flag(), q = QuickInputModel(defaults: defaults, translator: TranslatorModel(delay: 0, readiness: { _ in .ready }), voice: voice(file, flag), copy: { _ in })
            prepare(q); let t0 = Date(); q.dictate()
            for _ in 0..<200 where q.voice.phase != .idle || Date().timeIntervalSince(t0) < 0.3 { if case .failed = q.voice.phase { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
            return (q, flag.stopped, Date().timeIntervalSince(t0))
        }
        let a = await dictate("r2.aiff") { $0.section = .calculator }
        check("пример голосом: сам остановился и посчитал", a.0.voice.phase == .idle && a.1 && { if case .answer(let x)? = a.0.outcome { return x.value == 17250 }; return false }(), "\(a.0.expression) \(a.0.voice.phase) \(a.2) с")
        let b = await dictate("e1.aiff") { $0.section = .calculator }
        check("пример по-английски", { if case .answer(let x)? = b.0.outcome { return x.value == 1260 }; return false }(), b.0.expression)
        let n = await dictate("r10.aiff") { $0.section = .notes; $0.noteText = "" }
        check("заметка голосом сразу с напоминанием", n.0.noteText.contains("завтра в 3 часа дня") && n.0.reminder.map { Calendar.current.component(.hour, from: $0) } == 15, n.0.noteText)
        let s = await dictate("silence.wav") { $0.section = .calculator; $0.expression = "2+2" }
        check("молчание: выключился, строка цела", s.1 && s.0.expression == "2+2" && s.0.voice.phase == .failed("Ничего не слышно", settings: false), "\(s.0.voice.phase)")
        let denied = QuickInputModel(defaults: defaults, translator: TranslatorModel(delay: 0, readiness: { _ in .ready }), voice: voice("r2.aiff", Flag(), allowed: false), copy: { _ in })
        denied.section = .calculator; denied.dictate(); try await Task.sleep(nanoseconds: 200_000_000); check("нет доступа к микрофону", denied.voice.phase == .failed("Нет доступа к микрофону", settings: true))
        let flag = Flag(), c = QuickInputModel(defaults: defaults, translator: TranslatorModel(delay: 0, readiness: { _ in .ready }), voice: voice("r2.aiff", flag), copy: { _ in })
        c.section = .calculator; c.expression = ""; c.dictate(); try await Task.sleep(nanoseconds: 1_500_000_000); c.section = .notes; let frozen = c.expression
        try await Task.sleep(nanoseconds: 1_500_000_000); check("смена раздела выключает микрофон", flag.stopped && c.voice.phase == .idle && c.expression == frozen && c.noteText.isEmpty)
    }

    // MARK: Даты в заметках

    static func reminders() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Moscow")!
        func d(_ s: String) -> Date { let f = DateFormatter(); f.calendar = c; f.timeZone = c.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)! }
        let now = d("2026-12-23 12:00")   // среда
        let cases: [(String, String?)] = [
            ("Позвонить в 15:00", "2026-12-23 15:00"), ("Позвонить в 9:30", "2026-12-24 09:30"), ("15:00 созвон", "2026-12-23 15:00"), ("в 15.30 встреча", "2026-12-23 15:30"),
            ("завтра в 9 утра зарядка", "2026-12-24 09:00"), ("в 7 вечера ужин", "2026-12-23 19:00"), ("в 10 часов вечера", "2026-12-23 22:00"), ("в 3 часа дня", "2026-12-23 15:00"), ("в 18 часов", "2026-12-23 18:00"),
            ("через 20 минут", "2026-12-23 12:20"), ("Через час позвонить", "2026-12-23 13:00"), ("через полчаса чай", "2026-12-23 12:30"), ("через полтора часа", "2026-12-23 13:30"), ("через 2 часа", "2026-12-23 14:00"),
            ("через 3 дня в 15:00", "2026-12-26 15:00"), ("через неделю оплатить", "2026-12-30 09:00"), ("завтра купить хлеб", "2026-12-24 09:00"), ("послезавтра в 12:15", "2026-12-25 12:15"),
            ("в пятницу отчёт", "2026-12-25 09:00"), ("во вторник в 10:00", "2026-12-29 10:00"), ("в среду в 18:00", "2026-12-23 18:00"), ("в среду в 10:00", "2026-12-30 10:00"),
            ("25 декабря подарки", "2026-12-25 09:00"), ("1 января в 0:30", "2027-01-01 00:30"), ("5 марта в 14:00", "2027-03-05 14:00"), ("3 мая", "2027-05-03 09:00"), ("оплатить 31.12", "2026-12-31 09:00"), ("15.01.2027 в 11:00", "2027-01-15 11:00"), ("в полдень", "2026-12-24 12:00"),
            ("27-го числа поставь напоминание в 12:00 кататься на коньках", "2026-12-27 12:00"), ("поставь на 27 число", "2026-12-27 09:00"), ("27 числа в 18:30", "2026-12-27 18:30"),
            ("на 27-е", "2026-12-27 09:00"), ("27-го в 3 часа дня", "2026-12-27 15:00"), ("Прием стоматолога в пятницу 25", "2026-12-25 09:00"), ("в пятницу 25 в 14:00", "2026-12-25 14:00"),
            ("5-го числа оплатить", "2027-01-05 09:00"), ("23-го в 18:00", "2026-12-23 18:00"), ("23-го в 10:00", "2027-01-23 10:00"), ("27-го декабря в 11:00", "2026-12-27 11:00"),
            ("31 числа", "2026-12-31 09:00"), ("в пятницу 25 декабря в 10:00", "2026-12-25 10:00"), ("перенеси на пятницу", "2026-12-25 09:00"), ("в пятницу 15:00", "2026-12-25 15:00"), ("on the 27th at 3 pm", "2026-12-27 15:00"),
            ("45-го числа", nil), ("купить 27 роз", nil), ("5-е место", nil),
            ("Call at 3 pm", "2026-12-23 15:00"), ("Call at 3pm", "2026-12-23 15:00"), ("tomorrow at 10:00", "2026-12-24 10:00"), ("in 10 minutes", "2026-12-23 12:10"), ("in an hour", "2026-12-23 13:00"), ("on friday at 9 am", "2026-12-25 09:00"),
            ("сегодня в 8:00", nil), ("31 февраля", nil), ("Купить кабель USB-C", nil), ("Версия 1.0.1", nil), ("в 5 комнате", nil), ("через дорогу", nil), ("Кабинет 15", nil), ("25:70", nil), ("Марта звонила", nil), ("5 маек купить", nil), ("+7 900 123-45-67", nil), ("Курс 97.45", nil),
        ]
        for (s, w) in cases {
            let got = ReminderParser.date(in: s, now: now, calendar: c)
            check("напоминание «\(s)»", got == w.map(d), "→ \(got.map { "\($0)" } ?? "nil"), ждали \(w ?? "nil")")
        }
    }

    /// Повторы: текст → первый раз, подпись и следующие разы.
    @MainActor static func repeating() {
        let c = Calendar.current
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        func d(_ s: String) -> Date { f.date(from: s)! }
        let now = d("2026-12-23 12:00")   // среда
        for (s, first, label, next) in [
            ("планёрка каждый понедельник в 10:00", "2026-12-28 10:00", "каждый понедельник в 10:00", "2027-01-04 10:00"),
            ("Каждую среду в 18:30 бассейн", "2026-12-23 18:30", "каждую среду в 18:30", "2026-12-30 18:30"), ("каждую среду в 9:00", "2026-12-30 09:00", "каждую среду в 09:00", "2027-01-06 09:00"),
            ("пить воду каждый день в 11:00", "2026-12-24 11:00", "каждый день в 11:00", "2026-12-25 11:00"), ("ежедневно в 21:00", "2026-12-23 21:00", "каждый день в 21:00", "2026-12-24 21:00"),
            ("по будням в 9:00 отчёт", "2026-12-24 09:00", "по будням в 09:00", "2026-12-25 09:00"), ("по выходным", "2026-12-26 09:00", "по выходным в 09:00", "2026-12-27 09:00"),
            ("каждый вторник и четверг в 19:00", "2026-12-24 19:00", "вт, чт в 19:00", "2026-12-29 19:00"), ("по средам и пятницам в 8:00", "2026-12-25 08:00", "ср, пт в 08:00", "2026-12-30 08:00"),
            ("каждый вечер", "2026-12-23 19:00", "каждый день в 19:00", "2026-12-24 19:00"), ("каждые 2 дня в 10:00", "2026-12-24 10:00", "каждые 2 дня в 10:00", "2026-12-26 10:00"),
            ("5-го числа каждого месяца платить", "2027-01-05 09:00", "каждый месяц, 5-го в 09:00", "2027-02-05 09:00"), ("каждое 31 число в 10:00", "2026-12-31 10:00", "каждый месяц, 31-го в 10:00", "2027-01-31 10:00"),
            ("каждый год 25 декабря", "2026-12-25 09:00", nil, "2027-12-25 09:00"), ("каждый час размяться", "2026-12-23 13:00", "каждый час", "2026-12-23 14:00"), ("каждые 30 минут", "2026-12-23 12:30", "каждые 30 минут", "2026-12-23 13:00"),
            ("каждые две недели в пятницу в 12:00", "2026-12-25 12:00", "каждые 2 недели в 12:00", "2027-01-08 12:00"), ("standup every weekday at 10:00", "2026-12-24 10:00", nil, "2026-12-25 10:00"), ("every monday at 3 pm", "2026-12-28 15:00", nil, "2027-01-04 15:00"),
        ] as [(String, String, String?, String)] {
            let got = ReminderParser.schedule(in: s, now: now, calendar: c)
            check("повтор «\(s)»", got?.date == d(first) && got?.repeats != nil, "→ \(got.map { f.string(from: $0.date) } ?? "nil")")
            guard let got, let r = got.repeats else { continue }
            if let label { check("подпись «\(s)»", r.label(got.date) == label, "→ \(r.label(got.date))") }
            let n = r.next(after: got.date, from: got.date, calendar: c); check("следующий раз «\(s)»", n == d(next), "→ \(n.map(f.string) ?? "nil")")
        }
        for s in ["Позвонить в 15:00", "по средней цене", "каждому по подарку", "каждый раз", "каждую минуту", "работа с понедельника по пятницу"] { check("не повтор «\(s)»", ReminderParser.schedule(in: s, now: now, calendar: c)?.repeats == nil) }
        // Месяц без 31-го не сдвигает число насовсем, долгий сон не копит напоминания.
        let monthly = ReminderRepeat(unit: .month, day: 31), jan = d("2027-01-31 10:00"), feb = monthly.next(after: jan, from: jan)!
        check("31-е: февраль и обратно", f.string(from: feb) == "2027-02-28 10:00" && f.string(from: monthly.next(after: feb, from: feb)!) == "2027-03-31 10:00")
        check("после года сна", f.string(from: ReminderRepeat(unit: .day).next(after: d("2027-12-23 12:00"), from: d("2026-12-23 09:00"))!) == "2027-12-24 09:00" && f.string(from: ReminderRepeat(unit: .month, day: 5).next(after: d("2027-12-23 12:00"), from: d("2026-12-05 09:00"))!) == "2028-01-05 09:00")

        // Старые заметки читаются, повтор сам встаёт на следующий раз, «отложить» график не сдвигает.
        let defaults = UserDefaults(suiteName: TestSettings.suite("kladovka-repeat"))!; defaults.removePersistentDomain(forName: TestSettings.suite("kladovka-repeat"))
        defaults.set(Data(#"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","text":"Старая","created":800000000,"fired":false,"seen":true}]"#.utf8), forKey: NotesStore.key)
        var clock = now; let store = NotesStore(defaults: defaults, now: { clock }); var shown = 0
        check("заметки прежней версии на месте", store.notes.map(\.text) == ["Старая"])
        store.onDue = { _ in shown += 1; return true }
        store.add("Вода", remindAt: d("2026-12-23 13:00"), repeats: .init(unit: .day)); let id = store.notes[0].id
        clock = d("2026-12-23 13:00"); store.check(); check("повтор: напомнил и ждёт завтра", shown == 1 && store.unseen == 1 && store.notes[0].remindAt == d("2026-12-24 13:00") && !store.notes[0].fired)
        store.snooze([id], until: d("2026-12-23 14:00")); check("отложен только этот раз", store.notes[0].due == d("2026-12-23 14:00") && store.notes[0].remindAt == d("2026-12-24 13:00") && store.unseen == 0)
        clock = d("2026-12-23 14:00"); store.check(); check("отложенный сработал один раз", shown == 2 && store.notes[0].snoozedUntil == nil && store.notes[0].due == d("2026-12-24 13:00"))
        store.togglePin(store.notes[1].id); check("закреплённая сверху и после перезапуска", store.listed[0].text == "Старая" && NotesStore(defaults: defaults).listed[0].text == "Старая")
        check("завтра утром", NotesStore.tomorrowMorning(now) == d("2026-12-24 09:00")); store.stop()

        let q = QuickInputModel(defaults: defaults, translator: TranslatorModel(delay: 0, defaults: defaults, readiness: { _ in .ready }), copy: { _ in }); q.section = .notes; q.notes.removeAll()
        q.noteText = "Отчёт каждую пятницу в 10:00"; q.submitNote(); check("повтор из текста сохранён", q.notes.notes[0].repeats?.weekdays == [6])
        q.edit(q.notes.notes[0]); check("правка видит тот же повтор", q.chosenDate == nil && q.schedule?.repeats?.weekdays == [6]); q.chooseRepeat(nil); q.submitNote(); check("повтор выключен руками", q.notes.notes[0].repeats == nil && q.notes.notes[0].remindAt != nil)
        q.edit(q.notes.notes[0]); check("и не возвращается из текста", q.schedule?.repeats == nil); q.cancelEditing()
        q.noteText = "Зарядка"; q.chooseRepeat(.init(unit: .week, weekdays: ReminderRepeat.workdays)); check("повтор без даты ставит ближайшую", q.reminder.map { $0 > Date() && ReminderRepeat.workdays.contains(c.component(.weekday, from: $0)) } == true)
        let day = c.date(byAdding: .day, value: 20, to: Date())!; q.chooseRepeat(.init(unit: .week, weekdays: [1])); q.choose(day); check("новый день меняет день недели повтора", q.schedule?.repeats?.weekdays == [c.component(.weekday, from: day)])
        q.submitNote(); q.edit(q.notes.notes[0]); check("ручной повтор переживает правку", q.schedule?.repeats?.unit == .week && q.schedule?.date == q.notes.notes[0].remindAt); q.cancelEditing()
        let long = String(repeating: "длинная заметка ", count: 20); q.notes.removeAll(); q.notes.add(long); let low = q.contentHeight; q.expandedNote = q.notes.notes[0].id
        check("раскрытая заметка увеличивает панель", QuickInputModel.isLong(long) && !QuickInputModel.isLong("Коротко") && q.contentHeight > low + 30)

        // Калькулятор: продолжение ответа и пример из истории
        q.section = .calculator; q.expression = "2 + 3"; q.submitCalculation()
        check("знак продолжает ответ", q.continued("×") == "5 × " && q.continued("+") == "5 + " && q.continued("7") == nil)
        q.expression = "2 + 4"; check("после правки — уже нет", q.continued("+") == nil); q.submitCalculation(); q.expression = "3 - 10"; q.submitCalculation(); check("отрицательный ответ в скобках", q.continued("^") == "(-7) ^ ")
        let count = q.calculations.count; q.expression = "1250 × 12 + 15%"; q.keepAnswer(); check("⇧Enter оставляет ответ, пример в истории", q.expression == "17250" && q.calculations.count == count + 1 && q.calculations[0].expression == "1250 × 12 + 15%")
        q.keepAnswer(); q.expression = "5 +"; q.keepAnswer(); check("⇧Enter без примера ничего не меняет", q.expression == "5 +" && q.calculations.count == count + 1); q.expression = "0,1 + 0,2"; q.keepAnswer(); check("дробный ответ считается дальше", Calculator.evaluate(q.expression + " × 2") != nil && q.expression == "0,3")
        q.calculations.isEmpty ? () : q.clear(); q.expression = "2 + 4"; q.submitCalculation(); q.expression = "1 + 1"; q.submitCalculation()
        q.reuse(q.calculations[1]); check("пример вернулся в строку", q.expression == "2 + 4")
        defaults.removePersistentDomain(forName: TestSettings.suite("kladovka-repeat"))
    }

    @MainActor static func dayTimes() {
        let c = Calendar.current, now = c.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 10, minute: 20))!   // четверг
        let f = DateFormatter(); f.dateFormat = "dd.MM.yy HH:mm"
        for (s, want) in [("завтра в 18", "25.12.26 18:00"), ("завтра в 18 забрать сына", "25.12.26 18:00"), ("каждый день в 18", "24.12.26 18:00"), ("по будням в 8", "25.12.26 08:00"), ("в пятницу в 15", "25.12.26 15:00"), ("25 декабря в 18", "25.12.26 18:00"),
                          ("завтра в 3", "25.12.26 15:00"), ("завтра в 7", "25.12.26 07:00"), ("завтра вечером", "25.12.26 19:00"), ("завтра вечером в 8", "25.12.26 20:00"), ("завтра вечером в 8:30", "25.12.26 20:30"), ("завтра утром", "25.12.26 09:00"), ("завтра днём", "25.12.26 14:00"),
                          ("завтра в 9:00 созвон, вечером кино", "25.12.26 09:00"), ("завтра в 15 кабинет", "25.12.26 09:00"), ("завтра зайти в 5 магазинов", "25.12.26 09:00"), ("завтра в 15-й школе", "25.12.26 09:00"),
                          ("через месяц", "24.01.27 09:00"), ("через месяц в 9:00", "24.01.27 09:00"), ("через 2 месяца в 18:00", "24.02.27 18:00"), ("через год", "24.12.27 09:00"), ("через 3 года", "24.12.29 09:00"),
                          ("30.02 в 10:00", nil), ("32.12 в 10:00", nil), ("вчера в 9:00", nil), ("позвонить в 15", nil), ("в 5 комнате", nil), ("в полночь", "25.12.26 00:00"),
                          ("в следующую пятницу в 15", "01.01.27 15:00"), ("в следующий понедельник", "28.12.26 09:00"), ("в эту пятницу в 12:00", "25.12.26 12:00"), ("next monday at 8", "28.12.26 08:00"), ("monday at 8:00", "28.12.26 08:00"),
                          ("tomorrow at 5", "25.12.26 17:00"), ("tomorrow evening", "25.12.26 19:00"), ("in 2 months", "24.02.27 09:00"), ("каждую вторую пятницу в 10", "25.12.26 10:00"), ("every other monday at 10:00", "28.12.26 10:00")] as [(String, String?)] {
            let got = ReminderParser.schedule(in: s, now: now).map { f.string(from: $0.date) }
            check("день и час «\(s)»", got == want, "→ \(got ?? "nil"), ждали \(want ?? "nil")")
        }
        if let r = ReminderParser.schedule(in: "каждую вторую пятницу в 10", now: now) { check("через неделю на вторую", r.repeats?.next(after: r.date, from: r.date).map { f.string(from: $0) } == "08.01.27 10:00") }
        let q = QuickInputModel(defaults: UserDefaults(suiteName: TestSettings.suite("kladovka-large"))!, copy: { _ in }); q.section = .calculator
        for e in ["2^60", "1/3000000000000", "1000000000000*1000000000000"] {
            q.expression = e; q.submitCalculation(); let next = q.continued("+") != nil; q.keepAnswer(); q.expression += "*2"
            if case .answer? = q.outcome { check("от большого ответа считаем дальше «\(e)»", next) } else { check("от большого ответа считаем дальше «\(e)»", false, q.expression) }
        }
        UserDefaults.standard.removePersistentDomain(forName: TestSettings.suite("kladovka-large"))
    }

    @MainActor static func ringTones() {
        func luma(_ c: Color) -> Double { let n = NSColor(ActivityRing.tone(c)).usingColorSpace(.sRGB)!; return (0.299 * n.redComponent + 0.587 * n.greenComponent + 0.114 * n.blueComponent) * n.alphaComponent }
        for (name, c) in [("белое", Color.white), ("оранжевое", Theme.orange), ("серебряное", Theme.silver), ("зелёное", Theme.green), ("красное", Theme.red)] { check("кольцо \(name): яркость как у всех", abs(luma(c) - ActivityRing.brightness) < 0.01, "\(luma(c))") }
    }

    @MainActor static func updates() async {
        check("номера версий сравниваются по частям", UpdateChecker.isNewer("1.10.0", than: "1.9.9") && UpdateChecker.isNewer("1.1.1", than: "1.1") && !UpdateChecker.isNewer("1.1.0", than: "1.1") && !UpdateChecker.isNewer("1.0.1", than: "1.1.0"))
        check("метка релиза", UpdateChecker.version("v1.2.0") == "1.2.0" && UpdateChecker.version("1.0.1") == "1.0.1" && UpdateChecker.version("latest") == nil && UpdateChecker.version("1.2/../x") == nil)
        let name = TestSettings.suite("kladovka-updates"), d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name); d.set(true, forKey: Prefs.checkUpdates)
        final class Server: @unchecked Sendable { var tag: String? = "1.2.0"; var calls = 0 }
        let server = Server(); var clock = Date(timeIntervalSince1970: 1_800_000_000), shown: [String] = [], canShow = false
        let u = UpdateChecker(current: "1.1.0", defaults: d, now: { clock }, fetch: { server.calls += 1; return server.tag }); u.onNew = { if canShow { shown.append($0) }; return canShow }
        await u.tick(); check("новая версия найдена", u.available == "1.2.0" && server.calls == 1); check("показать нельзя — не считаем показанной", shown.isEmpty)
        canShow = true; await u.tick(); await u.tick(); check("показано один раз, без лишних запросов", shown == ["1.2.0"] && server.calls == 1)
        clock += 90_000; server.tag = nil; await u.tick(); check("нет сети: версия помнится", u.status == .failed && u.available == "1.2.0" && server.calls == 2)
        server.tag = "1.3.0"; await u.tick(); check("после сбоя пробуем снова", shown == ["1.2.0", "1.3.0"])
        let after = UpdateChecker(current: "1.3.0", defaults: d, now: { clock }, fetch: { server.tag }); check("после установки не напоминает", after.available == nil)
        d.set(false, forKey: Prefs.checkUpdates); clock += 90_000; let calls = server.calls; await u.tick(); check("выключено — запросов нет", server.calls == calls)
        d.removePersistentDomain(forName: name)
    }

    @MainActor static func timeSteps() {
        let c = Calendar.current, day = c.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)); func t(_ h: Int, _ m: Int, _ d: Int = 0) -> Date { c.date(byAdding: .day, value: d, to: c.date(bySettingHour: h, minute: m, second: 0, of: day)!)! }
        check("шаг 30 минут ложится на :00 и :30", ReminderPicker.shifted(t(10, 10), 1) == t(10, 30) && ReminderPicker.shifted(t(10, 30), 1) == t(11, 0) && ReminderPicker.shifted(t(10, 10), -1) == t(10, 0) && ReminderPicker.shifted(t(10, 0), -1) == t(9, 30))
        check("через полночь — следующий день", ReminderPicker.shifted(t(23, 45), 1) == t(0, 0, 1))
        check("прошедший час — завтра", ReminderPicker.at(9, on: day, now: t(14, 0)) == t(9, 0, 1) && ReminderPicker.at(18, on: day, now: t(14, 0)) == t(18, 0) && ReminderPicker.at(9, on: t(0, 0, 3), now: t(14, 0)) == t(9, 0, 3))
    }

    // MARK: Ждут ответа
    @MainActor static func waiting() {
        let name = TestSettings.suite("kladovka-waiting"), defaults = UserDefaults(suiteName: name)!; defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000); let start = clock
        let store = NotesStore(defaults: defaults, now: { clock }); let c = AlertCenter(notes: store, defaults: defaults, now: { clock }); var rang = 0
        store.onDue = { _ in true }; store.onFired = { c.arrived(notes: $0) }; c.onArrive = { rang += 1 }
        store.add("Вода", remindAt: start.addingTimeInterval(60)); store.add("Звонок", remindAt: start.addingTimeInterval(120)); store.check()
        check("до срока никто не ждёт", c.pending.isEmpty && rang == 0)
        clock += 130; store.check(); check("оба ждут, новое сверху, звук один", c.pending.map(\.title) == ["Звонок", "Вода"] && rang == 1 && c.hasUnshown)
        c.shown(); clock += 7200; store.check(); c.check(); check("через два часа всё ещё ждут, без повтора звука", c.pending.count == 2 && rang == 1 && !c.hasUnshown)
        check("опоздавшее показывает время", c.pending[0].subtitle(at: clock).contains(", "), c.pending[0].subtitle(at: clock))
        let again = AlertCenter(notes: NotesStore(defaults: defaults, now: { clock }), defaults: defaults, now: { clock }); check("ждут и после перезапуска", again.pending.count == 2 && again.hasUnshown)
        c.answer(c.pending[0].id); check("«Готово» убирает одно", c.pending.map(\.title) == ["Вода"] && store.unseen == 1)
        c.snooze(c.pending[0], until: clock.addingTimeInterval(600)); check("отложенное не ждёт", c.pending.isEmpty && store.unseen == 0)
        clock += 601; store.check(); check("и возвращается", c.pending.map(\.title) == ["Вода"] && rang == 2)
        c.expire(c.pending[0].id); check("«не держать»: карточка ушла, число на значке осталось", c.pending.isEmpty && store.unseen == 1)
        store.add("Удалю", remindAt: clock); store.check(); store.remove(store.notes[0].id); check("удалённая заметка не ждёт", c.pending.isEmpty)
        store.add("Размяться", remindAt: clock, repeats: .init(unit: .minute, step: 30)); store.check(); clock += 1801; store.check()
        check("повтор не копится", c.pending.count == 1 && c.pending[0].date > clock.addingTimeInterval(-60)); c.answer(c.pending[0].id)

        let meet = Meeting(id: "m", title: "Созвон", start: clock.addingTimeInterval(300), end: clock.addingTimeInterval(3900), link: URL(string: "https://meet.google.com/a")); rang = 0
        c.arrived(.meeting(meet)); c.shown(); check("встреча ждёт", c.pending.first?.source == .meeting && rang == 1)
        clock += 300 + 599; c.check(); check("9:59 после начала — ещё ждёт", c.pending.count == 1); clock += 1; c.check(); check("10 минут — ушла сама", c.pending.isEmpty)
        let more = Meeting(id: "m2", title: "Ещё", start: clock.addingTimeInterval(60), end: clock.addingTimeInterval(3600)); c.arrived(.meeting(more)); c.keep(.meeting, ids: []); check("отменённая встреча не ждёт", c.pending.isEmpty && !c.hasUnshown)
        check("вовремя не замеченная встреча: до 10 минут", CalendarService.dueNotifications(in: [meet], at: meet.start.addingTimeInterval(540), notified: []).count == 1 && CalendarService.dueNotifications(in: [meet], at: meet.start.addingTimeInterval(601), notified: []).isEmpty)

        let apple = PendingAlert.reminder("x|1", title: "Хлеб", date: clock, allDay: false); rang = 0; c.arrived(apple); c.shown(); c.snooze(apple, until: clock.addingTimeInterval(600)); check("напоминание Apple отложено", c.pending.isEmpty)
        let kept = AlertCenter(notes: store, defaults: defaults, now: { clock }); clock += 601; kept.check(); check("отложенное переживает перезапуск", kept.pending.map(\.title) == ["Хлеб"] && kept.hasUnshown)
        c.check(); check("и возвращается со звуком", c.pending.count == 1 && rang == 2 && c.hasUnshown); c.keep(.reminder, ids: []); check("выполнено на телефоне — не ждёт", c.pending.isEmpty)
        let n = clock; func due(_ ago: Double, _ checked: Double?) -> Bool { RemindersService.isDue(n.addingTimeInterval(-ago), now: n, checked: checked.map { n.addingTimeInterval(-$0) }) }
        check("срок Apple: сон Mac не теряет, старое не поднимает", due(10, 30) && due(7200, 28_800) && !due(7200, 30) && !due(7200, nil) && due(600, nil) && !due(100_000, 200_000) && !due(-5, 30))

        // Экран блокировки
        for screen in [CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 0, y: 0, width: 1710, height: 1107)] {
            let l = LockScreenLayout(screen: screen)
            for busy in [false, true] {
                let rows = l.alertRows(9, player: busy, timer: busy, awake: busy), f = l.frame(size: l.size(player: busy, timer: busy, awake: busy, alerts: rows))
                check("экран \(Int(screen.height)): карточки не задевают вход и часы", rows > 0 && f.minY >= 150 && f.maxY <= screen.maxY - 100, "\(rows) строк, \(f)")
            }
        }
        let list = (0..<4).map { PendingAlert.reminder("\($0)", title: "Секрет \($0)", date: clock, allDay: false) }
        let open = LockScreenSnapshot.alerts(list, rows: 2, showsText: true, now: clock), closed = LockScreenSnapshot.alerts(list, rows: 2, showsText: false, now: clock)
        check("на блокировке: две строки и «ещё 2»", open.count == 2 && open[0].title == "Секрет 0" && open[1].subtitle.hasSuffix("ещё 2") || !Lang.isRussian)
        check("текст скрыт по настройке", !closed.contains { $0.title.contains("Секрет") || $0.subtitle.contains("Секрет") })
        check("колокольчик слева, таймер справа", ActivitySlots.select(timer: true, download: true, awake: true, alert: true) == ActivitySlots(left: .alert, right: .timer))
        store.stop()
    }

    // MARK: Хранилище, история, очистка

    @MainActor static func stores(_ defaults: UserDefaults) async throws {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let store = NotesStore(defaults: defaults, now: { clock })
        var shown: [[String]] = [], allow = false
        store.onDue = { shown.append($0.map(\.text)); return allow }
        store.add("  Первая  "); store.add("Вторая", remindAt: clock.addingTimeInterval(60)); store.add("Третья", remindAt: clock.addingTimeInterval(60)); store.add("   ")
        check("пустая заметка не создаётся", store.notes.map(\.text) == ["Третья", "Вторая", "Первая"])
        store.check(); check("раньше срока молчит", shown.isEmpty)
        clock += 61; store.check()
        check("нельзя показать — остаётся ждать", shown.count == 1 && store.unseen == 0 && store.notes.allSatisfy { !$0.fired })
        allow = true; store.check()
        check("два напоминания приходят вместе", shown.last?.count == 2 && store.unseen == 2)
        store.check(); check("второй раз не напоминает", shown.count == 2)
        let again = NotesStore(defaults: defaults, now: { clock })
        check("после перезапуска всё на месте", again.notes == store.notes && again.unseen == 2)
        again.markSeen(); check("просмотрено", again.unseen == 0)
        again.snooze([again.notes[0].id], until: clock.addingTimeInterval(600)); check("отложено на 10 минут", again.notes[0].remindAt == clock.addingTimeInterval(600) && !again.notes[0].fired)
        again.update(again.notes[1].id, text: "Вторая!", remindAt: again.notes[1].remindAt); check("правка текста не будит старое напоминание", again.notes[1].fired && again.notes[1].text == "Вторая!")
        defaults.set(Data("мусор".utf8), forKey: NotesStore.key)
        check("повреждённые заметки откладываются в копию", NotesStore(defaults: defaults).notes.isEmpty && defaults.data(forKey: NotesStore.key + ".broken") != nil)
        defaults.removeObject(forKey: NotesStore.key)

        // Настоящий таймер
        let live = NotesStore(defaults: defaults); var fired = Date.distantPast
        let due = Date().addingTimeInterval(1); live.onDue = { _ in fired = Date(); return true }; live.add("Скоро", remindAt: due)
        for _ in 0..<40 where fired == .distantPast { try await Task.sleep(nanoseconds: 100_000_000) }
        check("таймер срабатывает вовремя", abs(fired.timeIntervalSince(due)) < 0.5, "\(fired.timeIntervalSince(due))")
        live.removeAll(); live.stop()

        var copied: [String] = []
        let q = QuickInputModel(defaults: defaults, translator: TranslatorModel(delay: 0, readiness: { _ in .ready }), copy: { copied.append($0) })
        q.expression = "1250*12"; q.submitCalculation(); q.submitCalculation(); q.expression = "2+"; q.submitCalculation()
        check("Enter не копирует, в истории одна запись", copied.isEmpty && q.calculations.count == 1)
        check("нечего копировать у недописанного", q.copyAction(allSelected: false) == nil); q.expression = "1250*12"; q.copyAction(allSelected: false)?(); check("⌘C копирует ответ", copied == ["15000"])
        q.expression = "7*7"; check("выделенный целиком пример копируется как текст", q.copyAction(allSelected: true) == nil); q.submitCalculation(); q.copyAction(allSelected: true)?(); check("а после Enter — ответ", copied.last == "49"); q.expression = "2+"
        for i in 0..<40 { q.expression = "\(i)+1"; q.submitCalculation() }
        check("история ограничена", q.calculations.count == QuickInputModel.historyLimit && q.calculations[0].expression == "39+1")
        q.clear(); check("история очищена", q.calculations.isEmpty && q.canUndo)
        q.undoClear(); check("и возвращена", q.calculations.count == 30 && !q.canUndo)
        check("история переживает перезапуск", QuickInputModel(defaults: defaults).calculations == q.calculations)
        check("последний инструмент запомнен", { q.section = .translator; q.section = .notes; return q.tool == .translator && QuickInputModel(defaults: defaults).section == .translator }()); q.section = .calculator
        q.clear(); q.section = .notes; check("смена раздела снимает «Вернуть»", !q.canUndo)
        q.noteText = "Позвонить завтра в 15:00"; check("время найдено", q.reminder != nil)
        q.dropReminder(); q.submitNote(); check("напоминание отключено крестиком", q.notes.notes[0].remindAt == nil && q.noteText.isEmpty)
        q.noteText = "Позвонить завтра в 15:00"; check("новый текст снова ищет время", q.reminder != nil); q.submitNote()
        q.edit(q.notes.notes[0]); q.noteText = "Без времени"; q.submitNote(); check("правка меняет ту же заметку", q.notes.notes.count == 2 && q.notes.notes[0].text == "Без времени" && q.notes.notes[0].remindAt == nil)
        q.clear(); q.notes.add("Новая"); q.undoClear(); check("возврат заметок не теряет новую", q.notes.notes.map(\.text) == ["Новая", "Без времени", "Позвонить завтра в 15:00"])
        q.removeNote(q.notes.notes[0].id); check("удаление одной", q.notes.notes.count == 2 && q.canUndo)

        // Дата, выбранная руками
        q.section = .notes; let day = Date().addingTimeInterval(86400 * 40)
        q.noteText = "Оплатить налог"; q.chosenDate = day; q.submitNote()
        check("выбранная дата сохранена", q.notes.notes[0].remindAt == day && q.chosenDate == nil && !q.pickingDate)
        q.noteText = "Позвонить в 15:00"; q.chosenDate = day; check("ручной выбор важнее текста", q.reminder == day)
        q.dropReminder(); check("крестик убирает и выбор, и время из текста", q.reminder == nil)
        q.chosenDate = day; check("новый выбор включает напоминание", q.reminder == day); q.cancelEditing()
        q.edit(q.notes.notes[0]); q.noteText = "Оплатить налог и пени"; q.submitNote(); check("правка текста не теряет дату", q.notes.notes[0].remindAt == day)
        q.noteText = "Позвонить завтра в 15:00"; q.submitNote(); q.edit(q.notes.notes[0]); q.noteText = "Позвонить завтра в 16:00"
        check("время из текста следует за текстом", q.reminder.map { Calendar.current.component(.hour, from: $0) } == 16)
        q.chosenDate = day; q.submitNote(); check("дату у готовой заметки можно сменить", q.notes.notes[0].remindAt == day)
        // Высота
        q.section = .translator; q.translator.input = "Привет"; let short = q.contentHeight
        q.translator.input = String(repeating: "Длинный текст для перевода. ", count: 14); let tall = q.contentHeight
        q.translator.input = String(repeating: "Длинный текст для перевода. ", count: 400); let limit = q.contentHeight
        check("окно переводчика растёт с текстом до предела", tall > short + 60 && limit > tall && limit <= QuickInputModel.maxHeight, "\(short) \(tall) \(limit)"); q.translator.input = ""
        q.section = .notes; q.noteText = "а"; let one = q.contentHeight; q.noteText = String(repeating: "длинная заметка ", count: 20); check("поле заметки растёт", q.contentHeight > one + 30); q.noteText = ""
        q.notes.removeAll(); q.section = .calculator; q.clear(); let low = q.contentHeight
        for i in 0..<3 { q.expression = "\(i)+7"; q.submitCalculation() }; let mid = q.contentHeight
        for i in 0..<20 { q.expression = "\(i)+9"; q.submitCalculation() }
        check("высота по содержимому", low < 145 && mid == low + 63 && q.contentHeight == PanelLayout.dataContentHeight, "\(low) \(mid) \(q.contentHeight)")

        let old = ["quickColors.v1", "colorFormat", "colorHotkeyEnabled", "colorHotkeyMods", "colorHotkeyCode", "colorHotkeyName"]
        old.forEach { defaults.set("x", forKey: $0) }; defaults.set("color", forKey: "quickSection")
        let fresh = QuickInputModel(defaults: defaults)
        check("от выбора цвета ничего не осталось", old.allSatisfy { defaults.object(forKey: $0) == nil } && fresh.section == .calculator && fresh.calculations == q.calculations)
        check("клавиши Carbon", Shortcut(code: 0, mods: 655_360).carbonMods == 0x0200 | 0x0800)
    }

    // MARK: Переводчик (без системы: очередь и состояния)

    @MainActor static func translator() async {
        check("направление", TranslationDirection.detect("Привет, world") == .ruEn && TranslationDirection.detect("See you") == .enRu && TranslationDirection.detect("123") == .enRu)
        let german = "Guten Tag, wir möchten Ihnen mitteilen, dass die Lieferung am Freitag ankommt."
        check("третий язык узнаётся", TranslationDirection.detect(german) == .init(source: "de", target: "ru"))
        check("пара с другим языком", TranslationDirection.detect("Привет", other: "de") == .init(source: "ru", target: "de") && TranslationDirection.detect("你好", other: "zh") == .init(source: "zh", target: "ru") && TranslationDirection.detect("Good morning, how are you today?", home: "en", other: "fr").source == "en")
        check("пара по языку системы", [["ru-RU", "en-US"], ["en-US", "ru-RU"], ["en-GB"], ["de-DE"], ["zh-Hans-CN", "en"], ["xx"], []].map(TranslatorModel.defaultPair) == [["ru", "en"], ["en", "ru"], ["en", "es"], ["de", "en"], ["zh", "en"], ["en", "es"], ["en", "es"]])
        let store = UserDefaults(suiteName: TestSettings.suite("kladovka-languages"))!; store.removePersistentDomain(forName: TestSettings.suite("kladovka-languages"))
        let l = TranslatorModel(delay: 0, defaults: store, readiness: { _ in .ready })
        check("пустое поле: русский → английский", l.direction == .ruEn && l.detects)
        l.choose(target: "de"); check("выбран немецкий", l.direction == .init(source: "ru", target: "de")); l.input = "Привет"; check("и остаётся", l.direction.target == "de")
        l.input = "Guten Morgen"; check("обратно на русский", l.direction == .init(source: "de", target: "ru"))
        l.input = ""; l.choose(source: "fr"); l.input = "Bonjour"; check("язык выбран руками", l.direction == .init(source: "fr", target: "ru") && !l.detects); l.choose(source: nil); check("снова сам", l.detects)
        check("выбор переживает перезапуск", TranslatorModel(delay: 0, defaults: store, readiness: { _ in .ready }).other == "fr"); store.removePersistentDomain(forName: TestSettings.suite("kladovka-languages"))
        check("склейка строк снимка", TranslatorModel.joinLines("Hello my\nfriend.\nNew line\n\nBig para-\ngraph") == "Hello my friend.\nNew line\n\nBig paragraph", TranslatorModel.joinLines("Hello my\nfriend.\nNew line\n\nBig para-\ngraph"))
        var state = TranslatorModel.Readiness.ready
        let t = TranslatorModel(delay: 20_000_000, readiness: { _ in state })
        func wait(_ ok: () -> Bool) async { for _ in 0..<100 where !ok() { try? await Task.sleep(nanoseconds: 10_000_000) } }
        t.input = "Hel"; t.input = "Hello"; await wait { t.job != nil }
        check("печать не плодит переводы", t.job?.text == "Hello" && t.job?.direction == .enRu)
        let old = t.job!.id; t.input = "Hello you"; t.finish(old, .success("Привет")); check("устаревший ответ отброшен", t.output.isEmpty)
        await wait { t.job?.text == "Hello you" }; t.finish(t.job!.id, .success("Привет тебе")); check("готово", t.phase == .done && t.output == "Привет тебе")
        let done = t.job!.id; t.swap(); await wait { t.job!.id != done }
        check("обратный перевод", t.input == "Привет тебе" && t.job?.direction == .ruEn && t.direction == .ruEn)
        t.input = ""; check("стёрли — чисто", t.output.isEmpty && t.phase == .idle && t.job == nil)
        state = .needsDownload; t.input = "Hi"; await wait { t.phase == .needsDownload }; check("нужны языки: сама не качает", t.phase == .needsDownload && t.job == nil)
        t.download(); await wait { t.job != nil }; check("скачивание только по кнопке", t.job?.download == true && t.phase == .downloading)
        t.finish(t.job!.id, .failure(CancellationError())); check("окно закрыли — кнопка вернулась", t.phase == .needsDownload)
        state = .unsupported; t.input = "Hi there"; await wait { if case .failed = t.phase { return true }; return false }; if case .failed = t.phase { check("неподдерживаемый язык", true) } else { check("неподдерживаемый язык", false) }
    }
}
