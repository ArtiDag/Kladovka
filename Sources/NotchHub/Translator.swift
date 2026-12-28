import Foundation
import NaturalLanguage
import SwiftUI
import Translation

struct TranslationDirection: Equatable {
    var source: String
    var target: String
    static let ruEn = Self(source: "ru", target: "en"), enRu = Self(source: "en", target: "ru")
    var flipped: Self { Self(source: target, target: source) }

    static func name(_ code: String) -> String { (Lang.locale.localizedString(forLanguageCode: code) ?? code).capitalizedFirst }

    /// Язык понимаем по тексту. Свой (home) переводим на выбранный (other), всё остальное — на свой.
    static func detect(_ text: String, home: String = "ru", other: String = "en", among known: [String] = TranslatorModel.common) -> Self {
        func from(_ code: String) -> Self { Self(source: code, target: code == home ? other : home) }
        var count: [Script: Int] = [:]
        for u in text.unicodeScalars { if let s = Script(u) { count[s, default: 0] += 1 } }
        let letters = count.values.reduce(0, +)
        guard letters > 0 else { return from(other) }
        let sample = String(text.prefix(1500))
        let guess = NLLanguageRecognizer(); guess.processString(sample)
        let likely = guess.languageHypotheses(withMaximum: 4).map { (code: String($0.key.rawValue.prefix(2)), sure: $0.value) }.sorted { $0.sure > $1.sure }
        // Явно третий язык: вставили немецкое письмо, хотя обычно переводим с английского.
        if letters >= 20, let top = likely.first, top.sure > 0.8, top.code != home, top.code != other, known.contains(top.code) { return from(top.code) }
        let a = Script.of(home), b = Script.of(other)
        let mine = a.reduce(0) { $0 + (count[$1] ?? 0) }, theirs = b.reduce(0) { $0 + (count[$1] ?? 0) }
        if mine + theirs == 0 { return from(likely.first { known.contains($0.code) }?.code ?? other) }
        if a.isDisjoint(with: b) { return from(mine > 0 && mine >= theirs ? home : other) }
        let pair = NLLanguageRecognizer()
        pair.languageConstraints = [home, other].map { NLLanguage($0 == "zh" ? "zh-Hans" : $0) }
        pair.processString(sample)
        return from(pair.dominantLanguage?.rawValue.hasPrefix(other) == true ? other : home)
    }

    private enum Script {
        case cyrillic, latin, arabic, hebrew, devanagari, thai, kana, han, hangul
        init?(_ u: Unicode.Scalar) {
            switch u.value {
            case 0x0400...0x04FF: self = .cyrillic
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: self = .latin
            case 0x0590...0x05FF: self = .hebrew
            case 0x0600...0x06FF: self = .arabic
            case 0x0900...0x097F: self = .devanagari
            case 0x0E00...0x0E7F: self = .thai
            case 0x3040...0x30FF: self = .kana
            case 0x4E00...0x9FFF: self = .han
            case 0xAC00...0xD7AF: self = .hangul
            default: return nil
            }
        }
        static func of(_ code: String) -> Set<Script> {
            switch code {
            case "ru", "uk": return [.cyrillic]
            case "ar": return [.arabic]
            case "he": return [.hebrew]
            case "hi": return [.devanagari]
            case "th": return [.thai]
            case "ja": return [.kana, .han]
            case "zh": return [.han]
            case "ko": return [.hangul]
            default: return [.latin]
            }
        }
    }
}

/// Перевод средствами macOS на самом Mac. Сессию выдаёт только SwiftUI, поэтому здесь —
/// состояние и очередь, а сам перевод запускает TranslationRunner.
@MainActor
final class TranslatorModel: ObservableObject {
    enum Phase: Equatable { case idle, working, done, needsDownload, downloading, failed(String) }
    enum Readiness { case ready, needsDownload, unsupported }
    struct Job: Equatable {
        let id: Int
        let text: String
        let direction: TranslationDirection
        let download: Bool
    }

    nonisolated static var isSupported: Bool { if #available(macOS 15.0, *) { return true }; return false }

    @Published var input = "" { didSet { if input != oldValue { inputChanged() } } }
    @Published private(set) var output = ""
    @Published private(set) var phase = Phase.idle
    @Published private(set) var job: Job?
    @Published private var forced: TranslationDirection?
    /// Пока поле пустое, показываем обычное направление: со своего на выбранный.
    var direction: TranslationDirection {
        forced ?? (input.trimmed.isEmpty ? TranslationDirection(source: home, target: other) : .detect(input, home: home, other: other, among: languages))
    }
    var detects: Bool { forced == nil }

    nonisolated static let common = ["ru", "en", "ar", "de", "es", "fr", "hi", "id", "it", "ja", "ko", "nl", "pl", "pt", "th", "tr", "uk", "vi", "zh"]
    @Published private(set) var languages = TranslatorModel.common
    @Published private(set) var home: String { didSet { defaults.set(home, forKey: "translatorHome") } }
    @Published private(set) var other: String { didSet { defaults.set(other, forKey: "translatorOther") } }
    private let defaults: UserDefaults
    /// Языки человека: в меню стоят первыми.
    let own: [String]

    /// Пока человек не выбрал сам: язык системы и английский. Если система на английском — второй язык из её списка.
    nonisolated static func defaultPair(_ preferred: [String] = Locale.preferredLanguages) -> [String] {
        let codes = preferred.compactMap { Locale(identifier: $0).language.languageCode?.identifier }.filter(common.contains)
        let home = codes.first ?? "en"
        return [home, home == "en" ? codes.first { $0 != home } ?? "es" : "en"]
    }

    /// nil — снова определять самим.
    func choose(source: String?) {
        guard let source else { forced = nil; retry(); return }
        if source != home { other = source }
        forced = TranslationDirection(source: source, target: source == home ? other : home)
        retry()
    }
    func choose(target: String) {
        let now = direction
        guard target != now.target else { return }
        if target == now.source { forced = now.flipped; retry(); return }
        if now.source == home { other = target } else { home = target; if other == target { other = now.source } }
        if forced != nil { forced = TranslationDirection(source: now.source, target: target) }
        retry()
    }

    private var counter = 0
    private var pending: Task<Void, Never>?
    private let delay: UInt64
    private let readiness: (TranslationDirection) async -> Readiness

    init(delay: UInt64 = 350_000_000, defaults: UserDefaults = .standard, preferred: [String] = Locale.preferredLanguages, readiness: ((TranslationDirection) async -> Readiness)? = nil) {
        self.delay = delay
        self.defaults = defaults
        let pair = Self.defaultPair(preferred)
        own = pair
        let a = defaults.string(forKey: "translatorHome") ?? pair[0], b = defaults.string(forKey: "translatorOther") ?? pair[1]
        home = a; other = a == b ? pair.first { $0 != a } ?? "en" : b
        self.readiness = readiness ?? { direction in
            guard #available(macOS 15.0, *) else { return .unsupported }
            switch await LanguageAvailability().status(from: Locale.Language(identifier: direction.source),
                                                       to: Locale.Language(identifier: direction.target)) {
            case .installed: return .ready
            case .supported: return .needsDownload
            default: return .unsupported
            }
        }
        guard readiness == nil, #available(macOS 15.0, *) else { return }
        Task { [weak self] in
            let codes = Set(await LanguageAvailability().supportedLanguages.compactMap { $0.languageCode?.identifier })
            if let self, codes.count > 1 { self.languages = pair.filter(codes.contains) + codes.subtracting(pair) }
        }
    }

    private func inputChanged() {
        pending?.cancel()
        counter += 1   // ответ на прежний текст больше не нужен
        guard !input.trimmed.isEmpty else { output = ""; phase = .idle; job = nil; forced = nil; return }
        start(after: delay)
    }

    private func start(after wait: UInt64, download: Bool = false) {
        let id = counter
        phase = download ? .downloading : .working
        pending = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: wait) }
            guard !Task.isCancelled, let self else { return }
            let direction = self.direction
            if !download {
                let state = await self.readiness(direction)
                guard !Task.isCancelled, id == self.counter else { return }
                switch state {
                case .ready: break
                case .needsDownload: self.output = ""; self.phase = .needsDownload; return
                case .unsupported: self.output = ""; self.phase = .failed(tr("macOS не переводит между этими языками", "macOS can't translate between these languages")); return
                }
            }
            self.job = Job(id: id, text: self.input.trimmed, direction: direction, download: download)
        }
    }

    /// Показывает системное окно загрузки языков.
    func download() { pending?.cancel(); counter += 1; start(after: 0, download: true) }
    func retry() { guard !input.trimmed.isEmpty else { return }; pending?.cancel(); counter += 1; start(after: 0) }

    func swap() {
        let flipped = direction.flipped
        let text = phase == .done ? output : input
        guard !text.trimmed.isEmpty else { return }
        input = text
        forced = flipped
        retry()
    }

    func set(_ text: String) { forced = nil; input = Self.joinLines(text) }

    func finish(_ id: Int, _ result: Result<String, Error>) {
        guard id == counter else { return }
        switch result {
        case .success(let text): output = text; phase = .done
        case .failure(let error):
            if error is CancellationError || (error as NSError).code == NSUserCancelledError {
                // Окно загрузки закрыли — снова предлагаем скачать.
                output = ""
                phase = phase == .downloading ? .needsDownload : .idle
                return
            }
            output = ""
            let wasDownloading = phase == .downloading
            Log.write("Перевод: \(error.localizedDescription)")
            phase = wasDownloading ? .needsDownload : .failed(tr("Не получилось перевести", "Translation failed"))
        }
    }

    /// На снимке строка обрывается по ширине, а не по смыслу: склеиваем, иначе перевод идёт кусками.
    static func joinLines(_ text: String) -> String {
        var out = ""
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmed
            if line.isEmpty { if !out.isEmpty, !out.hasSuffix("\n\n") { out += "\n\n" }; continue }
            if out.isEmpty || out.hasSuffix("\n") { out += line; continue }
            let ended = ".!?:;…".contains(out.last ?? ".")
            if out.hasSuffix("-"), line.first?.isLowercase == true { out = String(out.dropLast()) + line }
            else if !ended, line.first?.isLowercase == true { out += " " + line }
            else { out += "\n" + line }
        }
        return out.trimmed
    }
}

@available(macOS 15.0, *)
private struct TranslationTaskRunner: ViewModifier {
    @ObservedObject var model: TranslatorModel
    @StateObject private var configuration = Box<TranslationSession.Configuration?>(nil)

    func body(content: Content) -> some View {
        content
            .onAppear { if [.working, .downloading].contains(model.phase) { apply(model.job) } }
            .onChange(of: model.job) { _, job in apply(job) }
            .translationTask(configuration.value) { session in
                guard let job = await MainActor.run(body: { model.job }) else { return }
                do {
                    if job.download { try await session.prepareTranslation() }
                    let text = try await session.translate(job.text).targetText
                    await MainActor.run { model.finish(job.id, .success(text)) }
                } catch {
                    await MainActor.run { model.finish(job.id, .failure(error)) }
                }
            }
    }

    private func apply(_ job: TranslatorModel.Job?) {
        guard let job else { return }
        let source = Locale.Language(identifier: job.direction.source), target = Locale.Language(identifier: job.direction.target)
        if var current = configuration.value, current.source == source, current.target == target {
            current.invalidate()
            configuration.value = current
        } else {
            configuration.value = TranslationSession.Configuration(source: source, target: target)
        }
    }
}

extension View {
    @ViewBuilder func runsTranslations(_ model: TranslatorModel) -> some View {
        if #available(macOS 15.0, *) { modifier(TranslationTaskRunner(model: model)) } else { self }
    }
}
