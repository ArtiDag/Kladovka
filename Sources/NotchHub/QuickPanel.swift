import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Поле ввода

/// NSTextView вместо TextField: нужны Enter, ⇧Enter, ⌘Enter и Esc, а «умные» кавычки и тире портят примеры.
struct QuickTextInput: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var fontSize: CGFloat = TextSize.regular
    var focusToken: Int
    var label: String
    var onSubmit: () -> Void
    var onCommandSubmit: () -> Void = {}
    var onCancel: () -> Void
    /// Вставили картинку вместо текста: файлы или сами данные.
    var onImage: ((PastedImage) -> Void)?
    /// Калькулятор: знак сразу после ответа продолжает расчёт от него.
    var onContinue: ((String) -> String?)?
    /// ⇧Enter вместо новой строки.
    var onShiftSubmit: (() -> Void)?
    /// Что скопировать по ⌘C вместо текста строки (выделено ли всё).
    var copyAction: ((Bool) -> (() -> Void)?)?
    enum PastedImage { case files([URL]), data(Data) }

    final class TextView: NSTextView {
        var placeholder = ""
        var onSubmit: () -> Void = {}
        var onCommandSubmit: () -> Void = {}
        var onCancel: () -> Void = {}
        var wantsFocus = false
        var onImage: ((PastedImage) -> Void)?
        var onContinue: ((String) -> String?)?
        var onShiftSubmit: (() -> Void)?
        var copyAction: ((Bool) -> (() -> Void)?)?

        private var ownCopy: (() -> Void)? {
            let selected = selectedRange().length, all = (string as NSString).length
            guard all > 0, selected == 0 || selected == all else { return nil }
            return copyAction?(selected == all)
        }
        override func copy(_ sender: Any?) { if let ownCopy { ownCopy() } else { super.copy(sender) } }

        /// После Enter пример выделен: цифра начинает новый, знак продолжает от ответа, стрелка — правит прежний.
        override func insertText(_ string: Any, replacementRange: NSRange) {
            let all = NSRange(location: 0, length: (self.string as NSString).length)
            if let sign = string as? String, all.length > 0, selectedRange() == all, let next = onContinue?(sign) { super.insertText(next, replacementRange: replacementRange) }
            else { super.insertText(string, replacementRange: replacementRange) }
        }

        private var pastedImage: PastedImage? {
            guard onImage != nil else { return nil }
            let board = NSPasteboard.general
            let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            if !files.isEmpty { return FileKind.of(files) == .image ? .files(files) : nil }
            guard board.string(forType: .string) == nil else { return nil }
            return (board.data(forType: .png) ?? board.data(forType: .tiff)).map { .data($0) }
        }
        override func paste(_ sender: Any?) {
            if let image = pastedImage { onImage?(image) } else { pasteAsPlainText(sender) }
        }
        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)), pastedImage != nil { return true }
            if item.action == #selector(copy(_:)), ownCopy != nil { return true }
            return super.validateUserInterfaceItem(item)
        }
        /// Файлы принимает вся панель; иначе в строку вписался бы путь к файлу.
        override func updateDragTypeRegistration() { unregisterDraggedTypes() }
        private var shiftDown = false

        override func keyDown(with event: NSEvent) {
            shiftDown = event.modifierFlags.contains(.shift)
            super.keyDown(with: event)
            shiftDown = false
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, !hasMarkedText() else { return }
            (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
                withAttributes: [.font: font ?? .systemFont(ofSize: TextSize.regular), .foregroundColor: NSColor.white.withAlphaComponent(0.35)])
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if wantsFocus, let window { wantsFocus = false; window.makeFirstResponder(self) }
        }
        override func doCommand(by selector: Selector) {
            switch selector {
            case #selector(insertNewline(_:)):
                if shiftDown { if let onShiftSubmit { onShiftSubmit() } else { insertNewlineIgnoringFieldEditor(nil) } } else { onSubmit(); if onContinue?("+") != nil { selectAll(nil) } }
            case #selector(cancelOperation(_:)): onCancel()
            case #selector(insertTab(_:)): window?.selectNextKeyView(nil)
            case #selector(insertBacktab(_:)): window?.selectPreviousKeyView(nil)
            default: super.doCommand(by: selector)
            }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self, event.keyCode == 36 || event.keyCode == 76,
               event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
                onCommandSubmit()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
        override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: QuickTextInput
        var token: Int
        init(_ parent: QuickTextInput) { self.parent = parent; token = parent.focusToken }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            view.needsDisplay = true
            parent.text = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScroller?.controlSize = .small
        let view = TextView(frame: .zero)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textColor = .white
        view.insertionPointColor = .white
        view.font = .systemFont(ofSize: fontSize)
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.delegate = context.coordinator
        view.setAccessibilityLabel(label)
        view.string = text
        scroll.documentView = view
        // Новое поле появилось из-за явного действия (вкладка, раздел, клавиша) — ставим курсор.
        view.wantsFocus = focusToken > 0
        apply(to: view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TextView else { return }
        context.coordinator.parent = self
        apply(to: view)
        if view.string != text {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        if context.coordinator.token != focusToken {
            context.coordinator.token = focusToken
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                if let window = view.window { window.makeFirstResponder(view) } else { view.wantsFocus = true }
            }
        }
        view.needsDisplay = true
    }

    private func apply(to view: TextView) {
        view.placeholder = placeholder
        view.onSubmit = onSubmit
        view.onCommandSubmit = onCommandSubmit
        view.onCancel = onCancel
        view.onImage = onImage
        view.onContinue = onContinue
        view.onShiftSubmit = onShiftSubmit
        view.copyAction = copyAction
    }
}

// MARK: - Вкладка

struct QuickPanel: View {
    @ObservedObject var quick: QuickInputModel
    @ObservedObject var notes: NotesStore
    @ObservedObject var translator: TranslatorModel
    @ObservedObject var voice: VoiceInput
    var close: () -> Void
    var requestFocus: () -> Void
    var dropped: () -> Void
    @StateObject private var dropTargeted = Box(false)
    @StateObject private var confirming = Box(false)

    init(quick: QuickInputModel, close: @escaping () -> Void, requestFocus: @escaping () -> Void = {},
         dropped: @escaping () -> Void = {}) {
        self.quick = quick; notes = quick.notes; translator = quick.translator; voice = quick.voice
        self.close = close; self.requestFocus = requestFocus; self.dropped = dropped
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            bar
            switch quick.section {
            case .calculator: calculator
            case .translator: translation
            case .notes: notesList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .onAppear { if quick.section == .notes { notes.markSeen() } }
        .onChange(of: quick.section) { section in
            confirming.value = false
            if section == .notes { notes.markSeen() }
        }
    }

    private var bar: some View {
        HStack(spacing: 4) {
            if quick.section == .notes { Text(tr("Заметки", "Notes")).font(.system(size: TextSize.regular, weight: .semibold)) }
            else { ForEach(QuickSection.tools) { section in
                let active = quick.section == section
                Button { quick.section = section; requestFocus() } label: {
                    Text(section.title).font(.system(size: TextSize.body, weight: .medium)).lineLimit(1)
                        .foregroundStyle(active ? Color.white : Theme.tertiary)
                        .padding(.horizontal, 11).frame(height: 24)
                        .background(Capsule().fill(Color.white.opacity(active ? 0.14 : 0)))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(active ? [.isSelected] : [])
            } }
            Spacer(minLength: 8)
            if hasNotice { notice }
            else if quick.canUndo {
                small(tr("Вернуть", "Undo"), symbol: "arrow.uturn.backward") { quick.undoClear() }
            } else if quick.canClear {
                // Историю не жалко, а заметки удаляем только вторым нажатием.
                clearButton {
                    if quick.section == .notes, !confirming.value {
                        confirming.value = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirming.value = false }
                    } else { confirming.value = false; quick.clear() }
                }
            }
        }
        .frame(height: 24)
    }

    /// До нажатия — тихий значок: удаление не должно быть самой заметной надписью над заметками.
    @ViewBuilder private func clearButton(_ action: @escaping () -> Void) -> some View {
        if confirming.value { small(clearTitle, symbol: "trash", tint: Theme.red, action: action) }
        else {
            Button(action: action) {
                Image(systemName: "trash").font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.tertiary)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }.buttonStyle(PressStyle()).help(clearTitle).accessibilityLabel(clearTitle)
        }
    }

    /// Короткие сообщения живут в верхней строке, чтобы под полем не было пустого места.
    private var hasNotice: Bool {
        voice.phase != .idle || ["result", "translation"].contains(quick.copied) || quick.section == .translator && quick.readingError != nil
    }
    @ViewBuilder private var notice: some View {
        if voice.phase == .idle, quick.section == .translator, let error = quick.readingError { Text(error).font(.system(size: TextSize.small)).foregroundStyle(Theme.orange).lineLimit(1) }
        else { status(quick.copied == "result" ? tr("Ответ скопирован", "Answer copied") : tr("Перевод скопирован", "Translation copied")) }
    }

    private var clearTitle: String {
        guard quick.section == .notes else { return tr("Очистить историю", "Clear history") }
        return confirming.value ? tr("Точно удалить все?", "Really delete all?") : tr("Удалить все", "Delete all")
    }

    private func small(_ title: String, symbol: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) { Image(systemName: symbol).font(.system(size: TextSize.mini, weight: .medium)); Text(title).font(.system(size: TextSize.small)) }
                .foregroundStyle(tint.opacity(tint == .white ? 0.6 : 1)).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func field<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        content().padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Theme.fill))
    }

    /// Стереть и микрофон: значки стоят на том же отступе от края, что и текст слева.
    private func controls(clear: Bool) -> some View {
        HStack(spacing: 2) {
            if clear {
                Button { quick.clearInput() } label: {
                    Image(systemName: "xmark").font(.system(size: TextSize.small, weight: .semibold)).foregroundStyle(Theme.tertiary).frame(width: 24, height: 24).contentShape(Circle())
                }.buttonStyle(PressStyle()).help(tr("Стереть", "Clear text")).accessibilityLabel(tr("Стереть", "Clear text"))
            }
            microphone
        }.padding(.trailing, -5)
    }

    @ViewBuilder private var microphone: some View {
        if SpeechText.isSupported {
            Button { quick.dictate(); if !voice.isActive { quick.focus() } } label: {
                Image(systemName: voice.isActive ? "stop.fill" : "mic").font(.system(size: voice.isActive ? 10 : 13, weight: .medium))
                    .foregroundStyle(voice.isActive ? Color.white : Theme.secondary).frame(width: 24, height: 24)
                    .background(Circle().fill(voice.isActive ? Theme.red : .clear)).contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .help(voice.isActive ? tr("Закончить", "Stop") : tr("Сказать голосом", "Dictate"))
            .accessibilityLabel(voice.isActive ? tr("Закончить диктовку", "Stop dictation") : tr("Сказать голосом", "Dictate"))
        }
    }

    /// Сообщение; во время диктовки — что происходит с микрофоном.
    @ViewBuilder private func status(_ text: String) -> some View {
        switch voice.phase {
        case .idle: hint(text)
        case .starting: hint(tr("Включаю микрофон…", "Turning on the microphone…"))
        case .listening:
            Text(tr("Говори. Микрофон выключится сам после паузы", "Speak. The microphone turns off after a pause")).font(.system(size: TextSize.small)).foregroundStyle(Theme.red)
        case .failed(let message, let settings):
            HStack(spacing: 8) {
                Text(message).font(.system(size: TextSize.small)).foregroundStyle(Theme.orange).lineLimit(1).minimumScaleFactor(0.8).help(message)
                if settings, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    small(tr("Открыть настройки", "Open Settings"), symbol: "gearshape") { NSWorkspace.shared.open(url) }.frame(height: 16)
                }
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: TextSize.small)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.system(size: TextSize.body)).foregroundStyle(Theme.tertiary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Калькулятор

    private var calculator: some View {
        VStack(alignment: .leading, spacing: 8) {
            field {
                HStack(spacing: 12) {
                    QuickTextInput(text: $quick.expression, placeholder: tr("15% от 8400", "15% of 8400"), fontSize: TextSize.large,
                                   focusToken: quick.focusToken, label: tr("Пример", "Expression"),
                                   onSubmit: quick.submitCalculation, onCancel: close, onContinue: quick.continued, onShiftSubmit: quick.keepAnswer, copyAction: quick.copyAction)
                        .frame(height: quick.expressionHeight)
                    switch quick.outcome {
                    case .answer(let a)?:
                        Text("= " + a.text).font(.system(size: TextSize.display, weight: .semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5).layoutPriority(1).textSelection(.enabled)
                    case .divisionByZero?:
                        Text(tr("На ноль делить нельзя", "Can't divide by zero")).font(.system(size: TextSize.body)).foregroundStyle(Theme.orange).fixedSize()
                    case .tooLarge?:
                        Text(tr("Слишком большое число", "The number is too large")).font(.system(size: TextSize.body)).foregroundStyle(Theme.orange).fixedSize()
                    case nil: EmptyView()
                    }
                    controls(clear: !quick.expression.isEmpty)
                }.frame(height: 20 + quick.expressionHeight)
            }
            if quick.calculations.isEmpty {
                empty(tr("Можно так: 1250 × 12 + 15%, 20 кг в фунты, (3 + 4) × 2", "Try 1250 × 12 + 15%, 20 kg to lb, (3 + 4) × 2"))
            } else {
                ThinScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(quick.calculations) { r in
                            HistoryRow(left: r.expression, right: quick.copied == r.id.uuidString ? tr("Скопировано", "Copied") : r.result,
                                       help: tr("Вернуть пример в строку", "Edit this expression"),
                                       copy: { quick.copyText(r.copy, mark: r.id.uuidString) }) { quick.reuse(r); requestFocus() }
                        }
                    }
                }
            }
        }
    }

    // MARK: Переводчик

    private var translation: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                languageBox(sourceMenu, controls: true) {
                    QuickTextInput(text: $translator.input, placeholder: tr("Напиши текст или перетащи снимок", "Type or drop a screenshot"),
                                   focusToken: quick.focusToken, label: tr("Текст для перевода", "Text to translate"),
                                   onSubmit: quick.submitTranslation, onCancel: close,
                                   onImage: { image in
                                       switch image {
                                       case .files(let urls): quick.translate(images: urls)
                                       case .data(let data): quick.translate(imageData: data)
                                       }
                                   }, copyAction: quick.copyAction)
                }
                IconButton("arrow.left.arrow.right") { translator.swap(); quick.focus() }
                    .help(tr("Перевести в обратную сторону", "Translate the other way")).accessibilityLabel(tr("Поменять языки", "Swap languages"))
                languageBox(targetMenu) { translationResult }
            }
            .frame(height: quick.translatorBoxHeight)
            .overlay {
                if dropTargeted.value || quick.isReading {
                    RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Color.black.opacity(0.82))
                        .overlay(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).strokeBorder(Theme.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                        .overlay {
                            HStack(spacing: 8) {
                                if quick.isReading { ProgressView().controlSize(.small) } else { Image(systemName: "text.viewfinder") }
                                Text(quick.isReading ? tr("Читаю текст со снимка…", "Reading text from the image…") : tr("Отпусти — переведу текст со снимка", "Drop to translate the text in the image"))
                            }.font(.system(size: TextSize.regular, weight: .medium))
                        }.allowsHitTesting(false)
                }
            }
            .onChange(of: translator.input) { _ in quick.forgetReadingError() }
            .runsTranslations(translator)
            if quick.translations.isEmpty { Spacer(minLength: 0) }
            else {
                ThinScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(quick.translations) { r in
                            HistoryRow(left: r.source, right: quick.copied == r.id.uuidString ? tr("Скопировано", "Copied") : r.result,
                                       help: r.source + "\n\n" + r.result, even: true) { quick.copyText(r.result, mark: r.id.uuidString) }
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [UTType.fileURL, .image, .utf8PlainText], isTargeted: $dropTargeted.value, perform: acceptDrop)
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        dropped()
        Task { @MainActor in
            let files = await droppedFileURLs(providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) })
            if !files.isEmpty {
                let images = files.filter { FileKind.of($0) == .image }
                images.isEmpty ? quick.rejectDrop() : quick.translate(images: images)
            } else if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
                let data: Data? = await withCheckedContinuation { reply in _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in reply.resume(returning: data) } }
                if let data { quick.translate(imageData: data) } else { quick.rejectDrop() }
            } else if let provider = providers.first {
                let text: String? = await withCheckedContinuation { reply in _ = provider.loadObject(ofClass: String.self) { text, _ in reply.resume(returning: text) } }
                if let text, !text.trimmed.isEmpty { translator.set(text) }
            }
            requestFocus()
        }
        return true
    }

    private func languageBox<T: View, V: View>(_ title: T, controls shown: Bool = false, @ViewBuilder _ content: () -> V) -> some View {
        field {
            VStack(alignment: .leading, spacing: 4) {
                HStack { title; Spacer(); if shown { controls(clear: !translator.input.isEmpty) } }.frame(height: 14)
                content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.padding(.vertical, 8)
        }
    }

    private var sourceMenu: some View {
        let auto = translator.detects, empty = translator.input.trimmed.isEmpty
        return languageMenu(auto && empty ? tr("Язык определится сам", "Detect language") : TranslationDirection.name(translator.direction.source), selected: auto ? nil : translator.direction.source,
                            auto: { translator.choose(source: nil); quick.focus() }) { translator.choose(source: $0); quick.focus() }
            .accessibilityLabel(tr("С какого языка", "Translate from"))
    }
    private var targetMenu: some View {
        languageMenu(TranslationDirection.name(translator.direction.target), selected: translator.direction.target) { translator.choose(target: $0); quick.focus() }
            .accessibilityLabel(tr("На какой язык", "Translate to"))
    }
    private func languageMenu(_ title: String, selected: String?, auto: (() -> Void)? = nil, choose: @escaping (String) -> Void) -> some View {
        Menu {
            if let auto { Toggle(tr("Определять сам", "Detect automatically"), isOn: Binding(get: { selected == nil }, set: { _ in auto() })); Divider() }
            let first = translator.own.filter(translator.languages.contains)
            let rest = translator.languages.filter { !first.contains($0) }.sorted { TranslationDirection.name($0) < TranslationDirection.name($1) }
            ForEach(first + rest, id: \.self) { code in
                Toggle(TranslationDirection.name(code), isOn: Binding(get: { selected == code }, set: { _ in choose(code) }))
            }
        } label: {
            HStack(spacing: 3) { Text(title).font(.system(size: TextSize.small)); Image(systemName: "chevron.down").font(.system(size: TextSize.mini, weight: .semibold)) }
                .foregroundStyle(Theme.tertiary).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder private var translationResult: some View {
        switch translator.phase {
        case .idle: Color.clear
        case .working:
            if translator.output.isEmpty { ProgressView().controlSize(.small).accessibilityLabel(tr("Перевожу", "Translating")) }
            else { outputText.opacity(0.5) }
        case .done: outputText
        case .needsDownload, .downloading:
            VStack(alignment: .leading, spacing: 8) {
                Text({
                    let names = [translator.direction.source, translator.direction.target].map { TranslationDirection.name($0) }.joined(separator: " → ")
                    return tr("\(names): нужно один раз скачать языки. Их загружает macOS, дальше перевод работает без интернета.",
                              "\(names): macOS needs to download the languages once. After that, translation works offline.")
                }())
                    .font(.system(size: TextSize.body)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                if translator.phase == .downloading { ProgressView().controlSize(.small) }
                else { capsule(tr("Скачать языки", "Download languages")) { translator.download() } }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.system(size: TextSize.body)).foregroundStyle(Theme.orange)
                capsule(tr("Повторить", "Retry")) { translator.retry() }
            }
        }
    }

    private var outputText: some View {
        ThinScrollView {
            Text(translator.output).font(.system(size: TextSize.regular)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading).padding(.top, 2)
        }
    }

    private func capsule(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
        }.buttonStyle(SilverButtonStyle())
    }

    // MARK: Заметки

    private var notesList: some View {
        VStack(alignment: .leading, spacing: 8) {
            field {
                HStack(alignment: .center, spacing: 10) {
                    QuickTextInput(text: $quick.noteText, placeholder: tr("Позвонить в 15:00", "Call at 3 pm"),
                                   focusToken: quick.focusToken, label: tr("Заметка", "Note"),
                                   onSubmit: quick.submitNote, onCommandSubmit: quick.submitNote,
                                   onCancel: { if quick.editing != nil { quick.cancelEditing() } else { close() } })
                        .frame(height: quick.noteFieldHeight)
                    HStack(spacing: 2) {
                    microphone
                    if !quick.noteText.trimmed.isEmpty {
                        IconButton("arrow.up.circle.fill", size: TextSize.large) { quick.submitNote() }
                            .help(tr("Сохранить", "Save")).accessibilityLabel(tr("Сохранить заметку", "Save note"))
                    }
                    }.padding(.trailing, -5)
                }.padding(.vertical, 4).frame(minHeight: 40)
            }
            HStack(spacing: 10) {
                if let plan = quick.schedule, plan.date > Date() {
                    Button { quick.dropReminder() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: plan.repeats == nil ? "bell.fill" : "repeat").font(.system(size: TextSize.mini))
                            Text(tr("Напомню ", "Reminder ") + (plan.repeats?.label(plan.date) ?? ReminderParser.label(plan.date))).font(.system(size: TextSize.small, weight: .medium))
                            Image(systemName: "xmark").font(.system(size: TextSize.mini, weight: .bold)).opacity(0.7)
                        }
                        .foregroundStyle(Theme.orange).padding(.horizontal, 9).frame(height: 20)
                        .background(Capsule().fill(Theme.orange.opacity(0.16))).contentShape(Capsule())
                    }.buttonStyle(PressStyle()).help(tr("Не напоминать", "Don't remind me"))
                } else if let answer = Calculator.hint(quick.noteText) {
                    Text("= " + answer.text).font(.system(size: TextSize.body, weight: .medium)).foregroundStyle(Theme.secondary)
                }
                let dated = quick.schedule != nil
                small(quick.pickingDate ? tr("К заметкам", "Back to notes") : dated ? tr("Изменить дату и время", "Change date and time") : tr("Добавить напоминание", "Add reminder"),
                      symbol: quick.pickingDate ? "list.bullet" : dated ? "pencil" : "bell") {
                    quick.pickingDate.toggle()
                }
                if quick.editing != nil { small(tr("Отменить правку", "Cancel editing"), symbol: "xmark") { quick.cancelEditing() } }
                Spacer(minLength: 0)
            }.frame(height: 20)
            if quick.pickingDate { ReminderPicker(quick: quick) }
            else if notes.notes.isEmpty { empty(tr("Заметок пока нет", "No notes yet")) }
            else {
                ThinScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(notes.listed) { note in
                            NoteRow(note: note, expanded: quick.expandedNote == note.id, copied: quick.copied == note.id.uuidString, editing: quick.editing == note.id,
                                    edit: { quick.edit(note); requestFocus() },
                                    remind: { quick.edit(note, pickDate: true); requestFocus() },
                                    copy: { quick.copyText(note.text, mark: note.id.uuidString) },
                                    cancelReminder: { notes.cancelReminder(note.id) },
                                    delete: { quick.removeNote(note.id) },
                                    pin: { notes.togglePin(note.id) },
                                    expand: { quick.expandedNote = quick.expandedNote == note.id ? nil : note.id })
                        }
                    }
                }
            }
        }
    }
}

/// Дата и время напоминания: месяц слева, готовые варианты и точное время справа.
struct ReminderPicker: View {
    @ObservedObject var quick: QuickInputModel
    @StateObject private var month = Box(Date())
    @StateObject private var field = TimeField.Handle()

    private var calendar: Calendar { Lang.calendar }
    private var date: Date { quick.reminder ?? Self.nextHour() }
    static func nextHour(_ now: Date = Date()) -> Date { Calendar.current.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now }

    var body: some View {
        let page = CalendarMonth(containing: month.value)
        // Слева день, справа время и повтор.
        HStack(alignment: .top, spacing: 32) {
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    Text(page.start.formatted(.dateTime.locale(Lang.locale).month(.wide).year()).capitalizedFirst).font(.system(size: TextSize.body, weight: .semibold))
                    Spacer()
                    arrow("chevron.left", tr("Предыдущий месяц", "Previous month"), -1).disabled(page.start <= Date()).opacity(page.start <= Date() ? 0.3 : 1)
                    arrow("chevron.right", tr("Следующий месяц", "Next month"), 1)
                }.frame(height: 20)
                HStack(spacing: 0) { ForEach(page.weekdays, id: \.self) { Text($0).frame(maxWidth: .infinity) } }
                    .font(.system(size: TextSize.small)).foregroundStyle(Theme.tertiary).frame(height: 14)
                VStack(spacing: 0) {
                    ForEach(QuickInputModel.weeks(month.value), id: \.self) { week in
                        HStack(spacing: 0) { ForEach(week, id: \.self) { cell($0, page) } }
                    }
                }
            }.frame(width: 280)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    caption(tr("Время", "Time"))
                    if let d = quick.reminder, d <= Date() { Text(tr("уже прошло", "already passed")).font(.system(size: TextSize.small)).foregroundStyle(Theme.orange) }
                    Spacer()
                    Button { choose(Self.inAnHour()) } label: {
                        Text(tr("Через час", "In an hour")).font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.text).frame(height: 14).contentShape(Rectangle().inset(by: -5))
                    }.buttonStyle(PressStyle())
                }
                HStack(spacing: 0) {
                    step("minus", tr("На 30 минут раньше", "30 minutes earlier"), -1).disabled(!field.isEditing && Self.shifted(date, -1) <= Date())
                    TimeField(date: Binding(get: { date }, set: { choose($0) }), active: quick.reminder != nil, handle: field, done: { quick.focus() })
                        .fixedSize().frame(maxWidth: .infinity)
                    step("plus", tr("На 30 минут позже", "30 minutes later"), 1)
                }
                .frame(height: 40).background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Theme.fill))
                HStack(spacing: 6) {
                    ForEach([9, 12, 15, 18], id: \.self) { hour in
                        let d = Self.at(hour, on: date), active = quick.reminder == d
                        Button { choose(d) } label: {
                            Text(Fmt.time(d)).font(.system(size: TextSize.body)).monospacedDigit().foregroundStyle(active ? Theme.onSilver : .white).frame(maxWidth: .infinity).frame(height: 24)
                                .background(SilverGlass(filled: active)).contentShape(Capsule())
                        }.buttonStyle(PressStyle())
                    }
                }
                caption(tr("Повтор", "Repeat")).padding(.top, 6)
                Menu {
                    ForEach(repeatOptions, id: \.title) { o in Toggle(o.title, isOn: Binding(get: { o.rule == current }, set: { _ in quick.chooseRepeat(o.rule) })) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "repeat").font(.system(size: TextSize.mini, weight: .semibold)); Text(repeatTitle).font(.system(size: TextSize.regular)); Spacer(minLength: 4)
                        Image(systemName: "chevron.down").font(.system(size: TextSize.mini, weight: .semibold)).opacity(0.7)
                    }
                    .foregroundStyle(current == nil ? Color.white : Theme.orange).padding(.horizontal, 12).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(current == nil ? Theme.fill : Theme.orange.opacity(0.16))).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("Повтор", "Repeat"))
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .onAppear { month.value = quick.reminder ?? Date() }
    }

    static func inAnHour(_ now: Date = Date()) -> Date { Calendar.current.date(bySetting: .second, value: 0, of: now.addingTimeInterval(3600)) ?? now }

    private func choose(_ d: Date) { quick.choose(d); month.value = d }

    /// Ближайшее «:00» или «:30» в нужную сторону: 10:10 → 10:30, 10:30 → 11:00.
    static func shifted(_ d: Date, _ direction: Int, calendar c: Calendar = .current) -> Date {
        let part = c.dateComponents([.minute, .second], from: d), past = Double((part.minute ?? 0) % 30) * 60 + Double(part.second ?? 0)
        return d.addingTimeInterval(direction > 0 ? 1800 - past : past > 0 ? -past : -1800)
    }
    /// Час в выбранный день; если он уже прошёл — завтра.
    static func at(_ hour: Int, on day: Date, now: Date = Date(), calendar c: Calendar = .current) -> Date {
        let d = c.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        return d > now ? d : c.date(byAdding: .day, value: 1, to: d) ?? d
    }
    private func caption(_ s: String) -> some View { Text(s).font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.tertiary).frame(height: 14) }
    private func step(_ symbol: String, _ title: String, _ direction: Int) -> some View {
        // Выделены часы или минуты — меняем их, иначе шаг 30 минут.
        Button { if !field.nudge(direction) { choose(Self.shifted(date, direction)) } } label: {
            Image(systemName: symbol).font(.system(size: TextSize.regular, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 48, height: 40).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).help(field.isEditing ? "" : title).accessibilityLabel(title)
    }

    private var current: ReminderRepeat? { quick.schedule?.repeats }
    private var repeatOptions: [(title: String, rule: ReminderRepeat?)] {
        let c = Calendar.current
        return [(tr("Не повторять", "Never"), nil), (tr("Каждый день", "Every day"), .init(unit: .day)), (tr("По будням", "On weekdays"), .init(unit: .week, weekdays: ReminderRepeat.workdays)),
                (tr("Каждую неделю", "Every week"), .init(unit: .week, weekdays: [c.component(.weekday, from: date)])),
                (tr("Каждый месяц", "Every month"), .init(unit: .month, day: c.component(.day, from: date))), (tr("Каждый год", "Every year"), .init(unit: .year))]
    }
    private var repeatTitle: String {
        guard let rule = current else { return tr("Не повторять", "Never") }
        if let known = repeatOptions.first(where: { $0.rule == rule }) { return known.title }
        let full = rule.label(date), time = tr(" в ", " at ") + Fmt.time(date)
        return (full.hasSuffix(time) ? String(full.dropLast(time.count)) : full).capitalizedFirst
    }

    private func cell(_ day: Date, _ page: CalendarMonth) -> some View {
        let past = day < calendar.startOfDay(for: Date()), inMonth = calendar.isDate(day, equalTo: page.start, toGranularity: .month)
        let active = quick.reminder.map { calendar.isDate($0, inSameDayAs: day) } ?? false, today = calendar.isDateInToday(day)
        return Button {
            let t = calendar.dateComponents([.hour, .minute], from: date)
            if let d = calendar.date(bySettingHour: t.hour ?? 9, minute: t.minute ?? 0, second: 0, of: day) { choose(d) }
        } label: {
            Text("\(calendar.component(.day, from: day))").font(.system(size: TextSize.body, weight: active || today ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(active ? Theme.onSilver : .white.opacity(past ? 0.2 : inMonth ? 0.95 : 0.4))
                .frame(maxWidth: .infinity).frame(height: QuickInputModel.pickerRow)
                .background { if active { SilverGlass(filled: true).opacity(0.8).frame(width: 28) } else if today { Capsule().fill(Theme.fillStrong).frame(width: 28) } }.contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).disabled(past)
        .accessibilityLabel(day.formatted(.dateTime.locale(Lang.locale).day().month(.wide))).accessibilityAddTraits(active ? [.isSelected] : [])
    }

    private func arrow(_ symbol: String, _ title: String, _ step: Int) -> some View {
        Button { month.value = CalendarMonth(containing: month.value).shifted(by: step) } label: {
            Image(systemName: symbol).font(.system(size: TextSize.mini, weight: .semibold)).frame(width: 26, height: 20).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).accessibilityLabel(title)
    }
}

/// Крупное время: щёлкни по часам или минутам и набери цифры либо меняй стрелками.
private struct TimeField: NSViewRepresentable {
    @MainActor final class Handle: ObservableObject {
        weak var picker: NSDatePicker?
        @Published var isEditing = false
        /// Меняет выделенную часть, если поле в работе.
        func nudge(_ direction: Int) -> Bool {
            guard isEditing, let picker, let window = picker.window, window.firstResponder === picker else { return false }
            let key = direction > 0 ? NSUpArrowFunctionKey : NSDownArrowFunctionKey, text = String(UnicodeScalar(UInt16(key))!)
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: direction > 0 ? 126 : 125) else { return false }
            picker.keyDown(with: e)
            return true
        }
    }
    final class Picker: NSDatePicker {
        var onFocus: (Bool) -> Void = { _ in }
        var onDone: () -> Void = {}
        override func becomeFirstResponder() -> Bool { let ok = super.becomeFirstResponder(); if ok { onFocus(true) }; return ok }
        override func resignFirstResponder() -> Bool { let ok = super.resignFirstResponder(); if ok { onFocus(false) }; return ok }
        override func keyDown(with event: NSEvent) { if [36, 76, 53].contains(event.keyCode) { onDone() } else { super.keyDown(with: event) } }
    }

    @Binding var date: Date
    let active: Bool
    let handle: Handle
    let done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    @MainActor final class Coordinator: NSObject {
        var parent: TimeField
        init(_ parent: TimeField) { self.parent = parent }
        @objc func changed(_ sender: NSDatePicker) { parent.date = sender.dateValue }
    }

    func makeNSView(context: Context) -> Picker {
        let p = Picker()
        p.datePickerStyle = .textField; p.datePickerElements = .hourMinute
        p.isBordered = false; p.isBezeled = false; p.drawsBackground = false; p.focusRingType = .none
        p.font = .monospacedDigitSystemFont(ofSize: TextSize.display, weight: .medium)
        p.target = context.coordinator; p.action = #selector(Coordinator.changed(_:))
        p.setAccessibilityLabel(tr("Время", "Time"))
        handle.picker = p
        p.onFocus = { [weak handle] on in DispatchQueue.main.async { handle?.isEditing = on } }
        return p
    }
    func updateNSView(_ p: Picker, context: Context) {
        context.coordinator.parent = self
        p.onDone = done
        p.locale = Lang.locale
        p.textColor = NSColor.white.withAlphaComponent(active ? 1 : 0.5)   // время ещё не выбрано
        if p.dateValue != date { p.dateValue = date }
    }
}

private struct HistoryRow: View {
    let left: String
    let right: String
    let help: String
    var even = false
    var copy: (() -> Void)?
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        row.overlay(alignment: .trailing) {
            if let copy {
                Button(action: copy) {
                    Image(systemName: "doc.on.doc").font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.secondary).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).opacity(hover.value ? 1 : 0).padding(.trailing, 7)
                .help(tr("Скопировать ответ", "Copy the answer")).accessibilityLabel(tr("Скопировать ответ", "Copy the answer"))
            }
        }.onHover { hover.value = $0 }
    }

    private var row: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text(left.replacingOccurrences(of: "\n", with: " ")).foregroundStyle(Theme.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                Text(right.replacingOccurrences(of: "\n", with: " ")).monospacedDigit().frame(maxWidth: even ? .infinity : nil, alignment: even ? .leading : .trailing)
                    .layoutPriority(even ? 0 : 1)
            }
            .font(.system(size: TextSize.regular)).lineLimit(1)
            .padding(.leading, 12).padding(.trailing, copy == nil ? 12 : 36).frame(height: 27)
            .background(RoundedRectangle(cornerRadius: Radius.small).fill(Color.white.opacity(hover.value ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).help(help)
    }
}

private struct NoteRow: View {
    let note: Note
    let expanded: Bool
    let copied: Bool
    let editing: Bool
    let edit: () -> Void
    let remind: () -> Void
    let copy: () -> Void
    let cancelReminder: () -> Void
    let delete: () -> Void
    let pin: () -> Void
    let expand: () -> Void
    @StateObject private var hover = Box(false)

    private var pinned: Bool { note.pinned == true }
    private var pinTitle: String { pinned ? tr("Открепить", "Unpin") : tr("Закрепить сверху", "Pin to top") }

    var body: some View {
        let long = QuickInputModel.isLong(note.text), open = long && expanded
        HStack(alignment: open ? .top : .center, spacing: 8) {
            Button(action: edit) {
                HStack(alignment: open ? .top : .center, spacing: 7) {
                    if pinned { Image(systemName: "pin.fill").font(.system(size: TextSize.mini)).foregroundStyle(Theme.tertiary).padding(.top, open ? 3 : 0) }
                    Text(open ? note.text : note.text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: TextSize.regular)).lineLimit(open ? nil : 1)
                        .multilineTextAlignment(.leading)
                        .frame(width: open ? QuickInputModel.noteTextWidth - (pinned ? 16 : 0) : nil, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: open)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(PressStyle()).help(open ? "" : note.text)
            Group {
                if copied { Text(tr("Скопировано", "Copied")).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary) }
                else if !hover.value || note.remindAt != nil && !open { stamp }
                if hover.value {
                    HStack(spacing: 0) {
                        icon(pinned ? "pin.slash" : "pin", pinTitle, pin)
                        icon("bell", tr("Напомнить…", "Remind me…"), remind)
                        if note.remindAt != nil { icon("bell.slash", tr("Убрать напоминание", "Remove reminder"), cancelReminder) }
                        icon("doc.on.doc", tr("Скопировать", "Copy"), copy)
                        icon("trash", tr("Удалить", "Delete"), delete)
                    }
                }
                if long { icon(open ? "chevron.up" : "chevron.down", open ? tr("Свернуть", "Collapse") : tr("Показать целиком", "Show all"), expand) }
            }.frame(height: open ? 16 : nil)
        }
        .padding(.leading, 12).padding(.trailing, long ? 5 : 12).padding(.vertical, open ? 7 : 0).frame(minHeight: 29)
        .background(RoundedRectangle(cornerRadius: Radius.small).fill(Color.white.opacity(editing ? 0.14 : hover.value ? 0.08 : 0)))
        .onHover { hover.value = $0 }
        .contextMenu {
            Button(tr("Изменить", "Edit"), action: edit)
            Button(pinTitle, action: pin)
            Button(tr("Напомнить…", "Remind me…"), action: remind)
            Button(tr("Скопировать", "Copy"), action: copy)
            if note.remindAt != nil { Button(tr("Убрать напоминание", "Remove reminder"), action: cancelReminder) }
            Button(tr("Удалить", "Delete"), action: delete)
        }
    }

    @ViewBuilder private var stamp: some View {
        if let date = note.remindAt {
            HStack(spacing: 4) {
                Image(systemName: note.repeats != nil ? "repeat" : note.fired ? "bell" : "bell.fill").font(.system(size: TextSize.mini))
                Text(note.snoozedUntil.map { ReminderParser.label($0) } ?? note.repeats?.label(date) ?? ReminderParser.label(date)).font(.system(size: TextSize.small))
            }.foregroundStyle(note.fired ? Theme.tertiary : Theme.orange).fixedSize()
        } else {
            Text(note.created.formatted(.dateTime.locale(Lang.locale).day().month(.abbreviated))).font(.system(size: TextSize.small)).foregroundStyle(Theme.tertiary).fixedSize()
        }
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).help(title).accessibilityLabel(title)
    }
}
