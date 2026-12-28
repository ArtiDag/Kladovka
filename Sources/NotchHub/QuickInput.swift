import AppKit
import SwiftUI

enum QuickSection: String, CaseIterable, Identifiable {
    case calculator, translator, notes
    var id: Self { self }
    var title: String {
        switch self {
        case .calculator: return tr("Калькулятор", "Calculator")
        case .translator: return tr("Переводчик", "Translator")
        case .notes: return tr("Заметки", "Notes")
        }
    }
    static var available: [QuickSection] { allCases.filter { $0 != .translator || TranslatorModel.isSupported } }
    /// Разделы вкладки «Инструменты»; у заметок свой значок.
    static var tools: [QuickSection] { available.filter { $0 != .notes } }
}

struct CalculationRecord: Codable, Identifiable, Equatable { var id = UUID(); let expression: String; let result: String; let copy: String }
struct TranslationRecord: Codable, Identifiable, Equatable { var id = UUID(); let source: String; let result: String }

// MARK: - Состояние вкладки «Быстрый ввод»

@MainActor
final class QuickInputModel: ObservableObject {
    private enum Key {
        static let section = "quickSection", calculations = "quickCalculations.v1", translations = "quickTranslations.v1"
    }
    static let historyLimit = 30

    let notes: NotesStore
    let translator: TranslatorModel
    let voice: VoiceInput
    private let defaults: UserDefaults
    private let copy: (String) -> Void

    @Published var section: QuickSection { didSet { if section != oldValue { if section != .notes { tool = section; defaults.set(section.rawValue, forKey: Key.section) }; focusToken += 1; dropUndo(); voice.cancel(); pickingDate = false } } }
    /// Последний открытый инструмент — к нему возвращаемся из заметок.
    private(set) var tool: QuickSection
    /// Читаем текст с перетащенного или вставленного снимка.
    @Published private(set) var isReading = false
    @Published private(set) var readingError: String?
    private var reading = 0
    /// Увеличивается, когда курсор надо поставить в строку ввода.
    @Published private(set) var focusToken = 0
    @Published var expression = ""
    @Published var noteText = "" { didSet { if noteText != oldValue { reminderOff = false } } }
    @Published var reminderOff = false
    /// Время, выбранное руками: важнее найденного в тексте.
    @Published var chosenDate: Date? { didSet { if chosenDate != nil { reminderOff = false } } }
    @Published var pickingDate = false
    /// Повтор, выбранный руками; nil — как сказано в тексте.
    enum RepeatChoice: Equatable { case never, rule(ReminderRepeat) }
    @Published var chosenRepeat: RepeatChoice? { didSet { if chosenRepeat != nil { reminderOff = false } } }
    /// Длинная заметка, раскрытая целиком.
    @Published var expandedNote: UUID?
    private var answered: (expression: String, copy: String)?
    @Published private(set) var editing: UUID?
    @Published private(set) var calculations: [CalculationRecord]
    @Published private(set) var translations: [TranslationRecord]
    /// Что только что скопировано — для короткой отметки.
    @Published private(set) var copied: String?
    @Published private(set) var canUndo = false
    private var undo: (() -> Void)?
    private var undoWork: DispatchWorkItem?
    private var copiedWork: DispatchWorkItem?

    init(defaults: UserDefaults = .standard, translator: TranslatorModel? = nil, voice: VoiceInput? = nil, copy: @escaping (String) -> Void = QuickInputModel.toPasteboard) {
        self.defaults = defaults
        self.copy = copy
        notes = NotesStore(defaults: defaults)
        self.translator = translator ?? TranslatorModel(defaults: defaults)
        self.voice = voice ?? VoiceInput()
        let saved = defaults.string(forKey: Key.section).flatMap(QuickSection.init(rawValue:)) ?? .calculator
        tool = QuickSection.tools.contains(saved) ? saved : .calculator
        section = tool
        func load<T: Decodable>(_ key: String) -> [T] { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? [] }
        calculations = load(Key.calculations)
        translations = load(Key.translations)
        // Раздела выбора цвета больше нет: стираем всё, что он сохранял.
        for key in ["quickColors.v1", "colorFormat", "colorHotkeyEnabled", "colorHotkeyMods", "colorHotkeyCode", "colorHotkeyName"] { defaults.removeObject(forKey: key) }
        if defaults.string(forKey: Key.section) == "color" { defaults.removeObject(forKey: Key.section) }
    }

    nonisolated static func toPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func save<T: Encodable>(_ list: [T], _ key: String) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }

    func focus() { focusToken += 1 }

    func copyText(_ text: String, mark: String) {
        copy(text)
        copied = mark
        copiedWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.copied = nil }
        copiedWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
    }

    // MARK: Калькулятор

    var outcome: Calculator.Outcome? {
        if let done = Calculator.evaluate(expression) { return done }
        // Набрано словами: «корень из 16 плюс 2», «5 в кубе».
        guard expression.count <= 200, expression.range(of: "[а-яёa-z]{2,}", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let math = SpokenMath.expression(expression)
        guard math.range(of: #"[+×÷*/^√!%πa-z]|\d\s*-\s*\d"#, options: .regularExpression) != nil else { return nil }
        return Calculator.evaluate(math)
    }

    /// Enter: пример — в историю. Буфер обмена не трогаем: копирует только ⌘C.
    func submitCalculation() {
        guard case .answer(let a)? = outcome else { return }
        let text = expression.trimmed
        answered = (text, a.copy)
        remember(text, a)
    }

    /// ⌘C без выделения: ответ или перевод. Выделенный текст копируется как обычно;
    /// сразу после Enter пример выделен весь, и тогда нужен тоже ответ.
    func copyAction(allSelected: Bool) -> (() -> Void)? {
        switch section {
        case .calculator:
            guard case .answer(let a)? = outcome, !allSelected || answered?.expression == expression.trimmed else { return nil }
            return { [weak self] in guard let self else { return }; self.remember(self.expression.trimmed, a); self.copyText(a.copy, mark: "result") }
        case .translator:
            guard !allSelected, translator.phase == .done, !translator.output.isEmpty else { return nil }
            return { [weak self] in guard let self else { return }; self.submitTranslation(); self.copyText(self.translator.output, mark: "translation") }
        case .notes: return nil
        }
    }

    /// ⇧Enter: пример уходит в историю, в строке остаётся ответ — дальше считаем от него.
    func keepAnswer() {
        guard case .answer(let a)? = outcome else { return }
        let text = expression.trimmed
        guard text != a.copy else { return }   // уже просто число
        voice.cancel()
        remember(text, a)
        expression = a.copy
    }

    private func remember(_ text: String, _ a: Calculator.Answer) {
        guard calculations.first?.expression != text else { return }
        calculations.insert(CalculationRecord(expression: text, result: a.text, copy: a.copy), at: 0)
        calculations = Array(calculations.prefix(Self.historyLimit))
        save(calculations, Key.calculations)
    }

    /// После Enter: набрали знак — считаем дальше от ответа.
    func continued(_ sign: String) -> String? {
        guard let answered, expression.trimmed == answered.expression, sign.count == 1, "+-−*/×÷^".contains(sign), Calculator.evaluate(answered.copy) != nil else { return nil }
        return (answered.copy.hasPrefix("-") ? "(\(answered.copy))" : answered.copy) + " \(sign) "
    }
    /// Пример из истории — обратно в строку: поправить и пересчитать.
    func reuse(_ record: CalculationRecord) { voice.cancel(); expression = record.expression; focus() }

    // MARK: Переводчик

    /// Enter: перевод — в историю.
    func submitTranslation() {
        guard translator.phase == .done, !translator.output.isEmpty else { return }
        let record = TranslationRecord(source: translator.input.trimmed, result: translator.output)
        guard translations.first?.source != record.source || translations.first?.result != record.result else { return }
        translations.removeAll { $0.source == record.source && $0.result == record.result }
        translations.insert(record, at: 0)
        translations = Array(translations.prefix(Self.historyLimit))
        save(translations, Key.translations)
    }

    /// Снимки, брошенные или вставленные в окно переводчика.
    func translate(images: [URL], temporary: Bool = false) {
        guard !images.isEmpty else { return }
        reading += 1
        let mine = reading
        voice.cancel()
        isReading = true; readingError = nil
        let languages = [translator.other, translator.home]
        Task { [weak self] in
            let texts = await Shell.background { images.compactMap { try? Converter.recognizedText(in: $0, languages: languages) } }
            if temporary { images.forEach { try? FileManager.default.removeItem(at: $0) } }
            guard let self, mine == self.reading else { return }
            self.isReading = false
            guard !texts.isEmpty else { self.readingError = tr("На снимке не нашлось текста", "No text found in the image"); return }
            self.translator.set(texts.joined(separator: "\n\n"))
        }
    }

    func translate(imageData data: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-image-" + UUID().uuidString + ".png")
        guard let image = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]), (try? image.write(to: url)) != nil else {
            readingError = tr("Не вышло прочитать картинку", "Couldn't read the image"); return
        }
        translate(images: [url], temporary: true)
    }
    func rejectDrop() { readingError = tr("Сюда можно бросить картинку или текст", "Drop an image or text here") }
    func forgetReadingError() { if readingError != nil { readingError = nil } }

    // MARK: Заметки

    var schedule: (date: Date, repeats: ReminderRepeat?)? {
        guard !reminderOff else { return nil }
        let parsed = ReminderParser.schedule(in: noteText)
        guard var date = chosenDate ?? parsed?.date else { return nil }
        var rule: ReminderRepeat?
        switch chosenRepeat {
        case .never?: rule = nil
        case .rule(let r)?: rule = r
        case nil: rule = chosenDate == nil ? parsed?.repeats : nil
        }
        let c = Calendar.current
        if let r = rule {
            // Первый раз — в подходящий день и не в прошлом.
            if date <= Date() || !r.weekdays.isEmpty && !r.weekdays.contains(c.component(.weekday, from: date)) { date = r.next(after: max(Date(), date), from: date) ?? date }
            if r.unit == .month, chosenDate != nil || r.day == nil { rule?.day = c.component(.day, from: date) }
        }
        return (date, rule)
    }
    var reminder: Date? { schedule?.date }
    func dropReminder() { chosenDate = nil; chosenRepeat = nil; reminderOff = true }

    /// Дата из календаря. Повтор из текста сохраняется и переезжает на выбранный день недели.
    func choose(_ date: Date) {
        var rule: ReminderRepeat?
        if case .rule(let r)? = chosenRepeat { rule = r } else if chosenRepeat == nil { rule = schedule?.repeats }
        chosenDate = date
        guard var r = rule else { return }
        let weekday = Calendar.current.component(.weekday, from: date)
        if r.unit == .week, !r.weekdays.isEmpty, !r.weekdays.contains(weekday) { r.weekdays = [weekday] }
        chosenRepeat = .rule(r)
    }
    func chooseRepeat(_ rule: ReminderRepeat?) {
        if reminder == nil { chosenDate = Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) }
        chosenRepeat = rule.map { .rule($0) } ?? .never
    }

    func submitNote() {
        let text = noteText.trimmed
        guard !text.isEmpty else { return }
        if let id = editing {
            // Текст прежний и время уже прошло — старое напоминание не трогаем.
            let old = notes.notes.first { $0.id == id }
            let same = old?.text == text && !reminderOff && chosenDate == nil && chosenRepeat == nil, plan = schedule
            notes.update(id, text: text, remindAt: same ? old?.remindAt : plan?.date, repeats: same ? old?.repeats : plan?.repeats)
        } else { let plan = schedule; notes.add(text, remindAt: plan?.date, repeats: plan?.repeats) }
        voice.cancel()
        cancelEditing()
    }

    func edit(_ note: Note, pickDate: Bool = false) {
        editing = note.id; noteText = note.text
        // Время выбирали руками — показываем его; если оно взято из текста, пусть и дальше следует за текстом.
        let parsed = ReminderParser.schedule(in: note.text)
        chosenDate = note.remindAt.flatMap { $0 > Date() && parsed?.date != $0 ? $0 : nil }
        if let r = note.repeats { chosenRepeat = chosenDate != nil || parsed?.repeats != r ? .rule(r) : nil }
        else { chosenRepeat = parsed?.repeats != nil && chosenDate == nil ? .never : nil }
        reminderOff = note.remindAt == nil && parsed != nil
        pickingDate = pickDate
        focus()
    }
    func cancelEditing() { editing = nil; noteText = ""; chosenDate = nil; chosenRepeat = nil; reminderOff = false; pickingDate = false }

    // MARK: Голос

    /// Калькулятор: пример заменяется, а «плюс 5» продолжает начатый. Заметка и текст — дописываются.
    func dictate() {
        let section = section, before = section == .calculator ? expression : section == .notes ? noteText : translator.input
        let finished = section == .calculator ? answered : nil
        func answer(_ sign: String) -> String? {
            guard let finished, before.trimmed == finished.expression, "+-×÷^".contains(sign), Calculator.evaluate(finished.copy) != nil else { return nil }
            return (finished.copy.hasPrefix("-") ? "(\(finished.copy))" : finished.copy) + " \(sign) "
        }
        voice.toggle(pause: section == .calculator ? 1.8 : 3) { [weak self] text in
            guard let self, self.section == section else { return }
            switch section {
            case .calculator:
                let said = SpokenMath.expression(text)
                // Только что посчитали и говорят «умножить на 2» — множим ответ, а не последнее число.
                if let sign = said.first, let next = answer(String(sign)) { self.expression = next + String(said.dropFirst()).trimmed } else { self.expression = SpokenMath.join(before, said) }
            case .notes: self.noteText = Self.append(before, text)
            case .translator: self.translator.input = Self.append(before, text)
            }
        }
    }
    private static func append(_ before: String, _ text: String) -> String {
        before.trimmed.isEmpty ? text.capitalizedFirst : before.trimmed + " " + text
    }

    // MARK: Высота вкладки — по содержимому, без пустого места снизу

    static let maxHeight: CGFloat = 480
    static func textHeight(_ text: String, width: CGFloat, size: CGFloat = TextSize.regular) -> CGFloat {
        // Очень длинный текст всё равно упрётся в предел: мерить его целиком незачем.
        let part = text.isEmpty ? " " : String(text.prefix(4000)) + (text.hasSuffix("\n") ? " " : "")
        return ceil((part as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                    attributes: [.font: NSFont.systemFont(ofSize: size)]).height)
    }
    /// Оба окна переводчика одной высоты — по более длинному тексту.
    var translatorBoxHeight: CGFloat {
        let text = max(Self.textHeight(translator.input, width: 252), Self.textHeight(translator.output, width: 252))
        return min(300, max(translator.phase == .needsDownload || translator.phase == .downloading ? 118 : 96, text + 46))
    }
    var expressionHeight: CGFloat { min(60, max(24, Self.textHeight(expression, width: 330, size: TextSize.large) + 4)) }
    static let pickerRow: CGFloat = 20
    func pickerHeight(month: Date) -> CGFloat { 46 + CGFloat(Self.weeks(month).count) * Self.pickerRow }
    static func weeks(_ month: Date) -> [[Date]] {
        let m = CalendarMonth(containing: month), days = m.days
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
            .filter { $0.contains { m.calendar.isDate($0, equalTo: m.start, toGranularity: .month) } }
    }
    var noteFieldHeight: CGFloat { min(140, max(22, Self.textHeight(noteText, width: 490) + 4)) }

    static let noteTextWidth: CGFloat = 400
    static func noteHeight(_ text: String) -> CGFloat { max(29, textHeight(text, width: noteTextWidth, size: TextSize.regular) + 14) }
    /// Не помещается в строку списка — у заметки есть стрелка «раскрыть».
    static func isLong(_ text: String) -> Bool { text.contains("\n") || textHeight(text, width: noteTextWidth, size: TextSize.regular) > 22 }

    var contentHeight: CGFloat {
        let frame = PanelLayout.topInset + PanelLayout.bottomInset + 24 + 10
        func list(_ count: Int, row: CGFloat, empty: CGFloat) -> CGFloat { count == 0 ? empty : 8 + CGFloat(count) * row }
        let body: CGFloat
        var grown: CGFloat = 0   // длинный текст не отнимает место у списка под ним
        switch section {
        case .calculator: grown = expressionHeight - 24
            body = 44 + grown + list(calculations.count, row: 27, empty: 8 + 18)
        case .translator: grown = max(0, translatorBoxHeight - 112)
            body = translatorBoxHeight + list(translations.count, row: 27, empty: 0)
        case .notes:
            let field = max(40, noteFieldHeight + 8) + 8 + 20
            grown = max(0, noteFieldHeight - 32)
            if pickingDate { return min(Self.maxHeight, frame + field + 8 + 46 + 6 * Self.pickerRow) }
            let opened = notes.notes.first { $0.id == expandedNote }.map { max(0, Self.noteHeight($0.text) - 29) } ?? 0
            grown += min(180, opened)
            body = field + list(notes.notes.count, row: 29, empty: 8 + 18) + opened
        }
        return min(Self.maxHeight, PanelLayout.dataContentHeight + grown, frame + body)
    }

    // MARK: Очистка — с возможностью вернуть

    var canClear: Bool {
        switch section {
        case .calculator: return !calculations.isEmpty
        case .translator: return !translations.isEmpty
        case .notes: return !notes.notes.isEmpty
        }
    }

    /// «Стереть»: пустая строка и курсор в ней. Диктовку прерываем, иначе она впишет текст обратно.
    func clearInput() {
        voice.cancel()
        switch section {
        case .calculator: expression = ""
        case .translator: translator.input = ""
        case .notes: cancelEditing()
        }
        focus()
    }

    func clear() {
        switch section {
        case .calculator:
            let old = calculations; calculations = []; save(calculations, Key.calculations)
            offerUndo { [weak self] in guard let self else { return }; self.calculations = old; self.save(old, Key.calculations) }
        case .translator:
            let old = translations; translations = []; save(translations, Key.translations)
            offerUndo { [weak self] in guard let self else { return }; self.translations = old; self.save(old, Key.translations) }
        case .notes:
            let old = notes.notes; cancelEditing(); notes.removeAll()
            offerUndo { [weak self] in self?.bringBack(old) }
        }
    }

    func removeNote(_ id: UUID) {
        let old = notes.notes
        if editing == id { cancelEditing() }
        notes.remove(id)
        offerUndo { [weak self] in self?.bringBack(old) }
    }

    /// Возвращаем удалённое, не теряя заметок, добавленных после удаления.
    private func bringBack(_ old: [Note]) {
        let added = notes.notes.filter { n in !old.contains { $0.id == n.id } }
        notes.restore(added + old)
    }

    private func offerUndo(_ action: @escaping () -> Void) {
        undo = action
        canUndo = true
        undoWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dropUndo() }
        undoWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }
    func undoClear() { undo?(); dropUndo() }
    func dropUndo() { undoWork?.cancel(); undoWork = nil; undo = nil; canUndo = false }
}
