import AppKit
import SwiftUI

@MainActor enum UIChecks {
    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") { QuickInputChecks.check(name, ok, detail()) }
    static func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func run(_ defaults: UserDefaults) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/quick-previews")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        func snap(_ view: NSView, _ name: String) throws {
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
        }
        func shot<V: View>(_ view: V, _ size: CGSize, _ name: String) async throws {
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.backgroundColor = .black; w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(.black).environment(\.colorScheme, .dark))
            w.orderFrontRegardless(); await pause(0.25); try snap(w.contentView!, name); w.close()
        }

        var copied = ""
        let translator = TranslatorModel(delay: 0, defaults: defaults, readiness: { _ in .ready })
        let q = QuickInputModel(defaults: defaults, translator: translator, copy: { copied = $0 })
        let model = AppModel(shelf: ShelfStore(defaults: defaults), quick: q, alertDefaults: defaults)
        model.geometry = NotchGeometry(notchWidth: 185, notchHeight: 32, hasNotch: true)
        model.tab = .quick; model.isExpanded = true
        var size: CGSize { model.size(for: .expanded) }
        func fitted() async -> CGSize { await pause(0.4); return size }
        func panel() -> some View { ExpandedView(model: model) }
        for e in ["96 000 / 4", "20 кг в фунты", "15% от 8400", "(1250 + 300) × 12 / 7"] { q.expression = e; q.submitCalculation() }
        q.expression = "1250 × 12 + 15%"
        for lang in ["ru", "en"] {
            Lang.modeForTests = lang
            q.section = .calculator; try await shot(panel(), await fitted(), "calculator-\(lang)")
        }
        Lang.modeForTests = "ru"
        q.expression = "999999999999 * 1234 + 0,123456"; try await shot(panel(), await fitted(), "calculator-long")
        q.expression = "5/0"; try await shot(panel(), await fitted(), "calculator-zero")
        q.clear(); q.dropUndo(); q.expression = ""; try await shot(panel(), await fitted(), "calculator-empty")

        q.section = .translator
        func translate(_ a: String, _ b: String) async { translator.input = a; for _ in 0..<50 where translator.job?.text != a.trimmed { await pause(0.01) }; translator.finish(translator.job!.id, .success(b)); q.submitTranslation() }
        // Снимки без настоящего перевода: ответ подставлен.
        await translate("Good morning", "Доброе утро"); await translate("Документы готовы, можно забирать", "The documents are ready to pick up")
        await translate("See you tomorrow at the office, don’t forget the documents", "Увидимся завтра в офисе, не забудь документы")
        check("Enter в переводчике не копирует", copied.isEmpty && q.translations.count == 3, copied); q.copyAction(allSelected: false)?(); check("⌘C копирует перевод", copied == "Увидимся завтра в офисе, не забудь документы")
        try await shot(panel(), await fitted(), "translator")
        await translate(String(repeating: "Он лежит в папке, открой его двойным щелчком и нажми «Продолжить». ", count: 5), String(repeating: "It is in the folder, open it with a double click and press Continue. ", count: 5))
        try await shot(panel(), await fitted(), "translator-long")
        let missing = TranslatorModel(delay: 0, defaults: defaults, readiness: { _ in .needsDownload }); missing.input = "Hello"
        let q2 = QuickInputModel(defaults: UserDefaults(suiteName: "Kladovka.QuickChecks.tmp")!, translator: missing, copy: { _ in }); q2.section = .translator; await pause(0.1)
        try await shot(QuickPanel(quick: q2, close: {}).padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16), CGSize(width: 660, height: 284), "translator-download")
        UserDefaults.standard.removePersistentDomain(forName: "Kladovka.QuickChecks.tmp")

        model.tab = .notes; check("значок заметок открывает заметки", q.section == .notes)
        q.notes.add("Идея: погода в чёлке"); q.notes.add("Очень длинная заметка, которая не помещается в одну строку и должна аккуратно обрезаться в конце, не наезжая на дату")
        q.notes.add("Позвонить в сервис", remindAt: Date().addingTimeInterval(5400)); q.notes.add("Забрать посылку", remindAt: Date().addingTimeInterval(-600)); q.notes.check()
        q.noteText = "Отправить отчёт завтра в 10:00"
        try await shot(panel(), await fitted(), "notes")
        q.notes.togglePin(q.notes.notes[3].id); q.expandedNote = q.notes.notes[2].id; q.notes.add("Планёрка", remindAt: Date().addingTimeInterval(90000), repeats: .init(unit: .week, weekdays: [2])); q.noteText = "Планёрка каждый понедельник в 10:00"
        try await shot(panel(), await fitted(), "notes-more"); q.expandedNote = nil; q.notes.remove(q.notes.notes[0].id)
        q.noteText = "Отчёт по будням в 10:00"; q.pickingDate = true; try await shot(panel(), await fitted(), "notes-repeat"); q.cancelEditing()
        q.noteText = "Отправить отчёт"; q.chosenDate = Calendar.current.date(bySettingHour: 10, minute: 30, second: 0, of: Date().addingTimeInterval(86400 * 5)); q.pickingDate = true
        try await shot(panel(), await fitted(), "notes-date"); Lang.modeForTests = "en"; try await shot(panel(), await fitted(), "notes-date-en"); Lang.modeForTests = "ru"; q.cancelEditing()
        // Самая длинная строка под полем: правка повторяющейся заметки.
        q.notes.add("Планёрка с командой", remindAt: Date().addingTimeInterval(90000), repeats: .init(unit: .week, weekdays: [2, 3, 4, 5, 6])); q.edit(q.notes.notes[0])
        for lang in ["ru", "en"] { Lang.modeForTests = lang; try await shot(panel(), await fitted(), "notes-edit-\(lang)") }
        Lang.modeForTests = "ru"; q.removeNote(q.notes.notes[0].id)
        q.noteText = "Первая строка\nвторая строка заметки"; try await shot(panel(), await fitted(), "notes-multiline"); q.noteText = ""
        model.tab = .quick; check("инструменты открываются на последнем", q.section == .translator)
        try await shot(QuickInputSettings().padding(20), CGSize(width: 560, height: 210), "settings")

        // Карточки под чёлкой
        func card(_ p: Peek, _ name: String) async throws { model.isExpanded = false; model.peek = p; let s = model.size(for: .peek); try await shot(NotchView(model: model), CGSize(width: s.width + 80, height: s.height + 60), name) }
        let png = out.appendingPathComponent("ocr-source.png")
        let text = NSImage(size: NSSize(width: 900, height: 220), flipped: false) { r in NSColor.white.setFill(); r.fill()
            ("Встреча переносится на пятницу\nThe meeting is moved to Friday" as NSString).draw(at: NSPoint(x: 40, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]); return true }
        try NSBitmapImageRep(data: text.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: png)
        UserDefaults.standard.register(defaults: [Prefs.screenshotsOnShelf: true, Prefs.screenshotsCopied: true]); var shots: [URL] = []; model.copyScreenshot = { shots.append($0) }
        let board = NSPasteboard(name: .init("kladovka-check")); board.clearContents(); if let item = AppModel.imageItem(png) { board.writeObjects([item]) }
        let source = try Data(contentsOf: png); check("снимок в буфере — картинка исходного размера", (NSImage(pasteboard: board)?.representations.first?.pixelsWide).map { $0 == NSBitmapImageRep(data: source)!.pixelsWide } == true && board.data(forType: .png) == source); board.releaseGlobally()
        var cards: [Peek] = []; model.onPresent = { cards.append($0) }
        model.isExpanded = false; model.screenshotSaved(png)
        check("карточка снимка прежняя: только «Показать»", cards.last?.extra.isEmpty == true && cards.last?.actionTitle == "Показать" && cards.last?.duration == 4)
        try await card(cards.last!, "card-screenshot")
        check("снимок скопирован", shots == [png] && cards.last?.subtitle.contains("Скопирован") == true)
        let n = cards.count, items = model.shelf.items.count; UserDefaults.standard.register(defaults: [Prefs.screenshotsOnShelf: false]); model.screenshotSaving(); model.screenshotSaved(URL(fileURLWithPath: "/tmp/none.png")); check("полка выключена: только копия, без карточек", shots.count == 2 && cards.count == n && model.shelf.items.count == items && Prefs.watchesScreenshots)
        UserDefaults.standard.register(defaults: [Prefs.screenshotsCopied: false]); model.screenshotSaved(png); check("копирование выключено", shots.count == 2 && !Prefs.watchesScreenshots); UserDefaults.standard.register(defaults: [Prefs.screenshotsOnShelf: true, Prefs.screenshotsCopied: true])
        try await shot(FileSettings().padding(20), CGSize(width: 560, height: 640), "settings-files"); try await shot(LockScreenSettings().padding(20), CGSize(width: 560, height: 420), "settings-lock")
        var expanded = false, focused = 0; model.onToggleRequest = { expanded = $0; model.isExpanded = $0 }; model.onQuickInputFocus = { focused += 1 }
        let blank = out.appendingPathComponent("ocr-blank.png"); let empty = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
        try NSBitmapImageRep(data: empty.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: blank)

        // Снимок в окно переводчика
        func settled() async { for _ in 0..<100 where q.isReading { await pause(0.1) } }
        translator.input = ""; q.translate(images: [png]); check("пока читает — видно", q.isReading); await settled()
        check("снимок в окно → текст", translator.input.contains("Friday") && translator.input.contains("пятницу"), translator.input)
        q.translate(images: [blank]); await settled(); check("пустой снимок: текст прежний, есть сообщение", q.readingError != nil && translator.input.contains("Friday"))
        translator.input = ""; q.translate(imageData: try Data(contentsOf: png)); await settled(); check("картинка из буфера → текст", translator.input.contains("Friday"))
        model.isExpanded = true; model.tab = .quick; q.section = .translator; translator.input = ""; q.translate(images: [png]); try await shot(panel(), await { model.size(for: .expanded) }(), "translator-reading"); await settled(); model.isExpanded = false
        model.dragFiles = [png]; model.isExpanded = true; model.tab = .shelf; try await shot(panel(), await fitted(), "drop-zones"); model.dragFiles = []; model.isExpanded = false

        model.isExpanded = false; model.screenshotSaved(png); await pause(0.3); check("снимок сам ничего не открывает", !expanded && cards.last?.title == "Снимок на полке")
        model.openQuickInput(.translator); check("инструмент открывается с курсором", expanded && focused > 0 && q.section == .translator); model.isExpanded = false

        // Напоминание
        let first = model.alerts.pending.first; check("просроченное напоминание ждёт, время видно", first?.title == "Забрать посылку" && first.map { model.card(for: $0).subtitle.contains("в ") } == true)
        q.notes.add("Позвонить маме", remindAt: Date().addingTimeInterval(-1)); q.notes.check()
        let reminder = model.card(for: model.alerts.next!); check("карточка: «Готово», отложить и сколько ещё", reminder.title == "Позвонить маме" && reminder.actionTitle == "Готово" && reminder.extra.map(\.title) == ["10 мин", "1 час", "Завтра"] && reminder.subtitle.hasSuffix("ещё 1"), reminder.subtitle)
        try await card(reminder, "card-reminder")
        reminder.extra[0].action(); check("«10 мин» откладывает", (q.notes.notes[0].remindAt ?? .distantPast) > Date().addingTimeInterval(590) && model.alerts.pending.count == 1)
        model.alerts.arrived(.meeting(Meeting(id: "m", title: "Созвон с командой", start: Date().addingTimeInterval(290), end: Date().addingTimeInterval(3600), link: URL(string: "https://meet.google.com/x"))))
        let call = model.card(for: model.alerts.next!); check("встреча: «Подключиться»", call.actionTitle == "Подключиться" && call.extra.isEmpty); try await card(call, "card-meeting")
        model.peek = nil; try await shot(NotchView(model: model), CGSize(width: 360, height: 60), "bell")
        for text in [true, false] {
            let s = LockScreenSnapshot(title: "Трек", subtitle: "Исполнитель", playing: true, duration: 200, elapsed: 40, alerts: LockScreenSnapshot.alerts(model.alerts.pending, rows: 3, showsText: text, now: Date()))
            try await shot(LockScreenCards(snapshot: s).padding(12).background(LinearGradient(colors: [.indigo, .teal], startPoint: .top, endPoint: .bottom)), CGSize(width: 360, height: 320), text ? "lock-alerts" : "lock-alerts-hidden")
        }
        model.alerts.pending.forEach { model.alerts.answer($0.id) }; check("ответили на всё — колокольчика нет", model.activitySlots.left != .alert)
        model.peek = nil

        try await window(app, defaults, q)
    }

    /// Настоящее окно чёлки: печать, Enter, Esc и возврат клавиатуры.
    static func window(_ app: NSApplication, _ defaults: UserDefaults, _ q: QuickInputModel) async throws {
        Prefs.register(); UserDefaults.standard.register(defaults: [Prefs.notifySound: false])
        let model = AppModel(shelf: ShelfStore(defaults: defaults), quick: q, alertDefaults: defaults)
        let controller = NotchController(model: model)
        controller.show()
        guard let panel = app.windows.first(where: { $0 is NotchPanel }) else { check("окно чёлки", false); return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        q.section = .calculator; q.expression = ""
        model.openQuickInput(.calculator); await pause(0.8)
        check("раскрылась на вкладке", model.isExpanded && model.tab == .quick)
        check("клавиатура у чёлки, курсор в строке", panel.isKeyWindow && panel.firstResponder is QuickTextInput.TextView, "key \(panel.isKeyWindow), \(String(describing: panel.firstResponder))")
        check("открытая программа осталась активной", NSWorkspace.shared.frontmostApplication?.processIdentifier == front && front != getpid(), "было \(front ?? 0), стало \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) \(app.isActive), я \(getpid())")
        func press(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { app.sendEvent(e) }
        }
        for ch in "2+3" { press(String(ch), 0) }
        await pause(0.2); check("набранное попало в строку", q.expression == "2+3", q.expression)
        press("\r", 36); await pause(0.2); check("Enter сохраняет расчёт", q.calculations.first?.result == "5")
        press("*", 0); press("4", 0); await pause(0.2); check("знак после Enter считает от ответа", q.expression == "5 * 4", q.expression)
        // Настоящее ⌘C через меню «Правка»; буфер обмена в проверках подменён.
        press("\r", 36); await pause(0.1); let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        if let view = panel.firstResponder as? QuickTextInput.TextView { check("«Копировать» доступно, копируется ответ", view.validateUserInterfaceItem(copyItem) && { view.copy(nil); return q.copied == "result" }()) } else { check("курсор в строке", false) }
        press("\r", 36, .shift); await pause(0.2); for ch in "+500" { press(String(ch), 0) }; await pause(0.2); check("⇧Enter: дальше от ответа", q.expression == "20+500" && q.calculations.first?.expression == "5 * 4", q.expression)
        press("\r", 36); press("7", 0); await pause(0.2); check("цифра после Enter начинает новый пример", q.expression == "7", q.expression); q.clearInput(); await pause(0.2); for ch in "2+3" { press(String(ch), 0) }; press("\r", 36)
        q.clearInput(); await pause(0.2); for ch in "2+3" { press(String(ch), 0) }; await pause(0.2)
        check("«Стереть» очищает строку, курсор остаётся, история цела", q.expression == "2+3" && q.calculations.first?.result == "5", q.expression)
        let notes = q.notes.notes.count; press("\r", 36, .command); await pause(0.2); check("⌘Enter больше не сохраняет в заметки", q.notes.notes.count == notes)
        await pause(1); check("мышь в стороне, но чёлка ждёт ввода", model.isExpanded)
        model.openQuickInput(.notes); await pause(0.6)
        check("заметки открылись отдельно", model.tab == .notes && q.section == .notes && panel.isKeyWindow)
        check("смена раздела переносит курсор", panel.firstResponder is QuickTextInput.TextView)
        for ch in "a" { press(String(ch), 0) }; press("\r", 36, .shift); for ch in "b" { press(String(ch), 0) }; await pause(0.2)
        check("⇧Enter — новая строка", q.noteText == "a\nb", q.noteText.debugDescription)
        press("\u{1b}", 53); await pause(0.7)
        check("Esc закрывает и отдаёт клавиатуру", !model.isExpanded && !panel.isKeyWindow && panel.isVisible)
        check("черновик сохранился", q.noteText == "a\nb")
        controller.setExpanded(true, pinned: false, tab: .notes); await pause(0.6)
        check("раскрытие без клавиши клавиатуру не забирает", !panel.isKeyWindow)
        controller.setExpanded(false, pinned: false); await pause(0.5)
        let hotkey = GlobalHotkey(); check("горячая клавиша регистрируется", hotkey.set(code: 105, mods: Int(NSEvent.ModifierFlags([.control, .option, .shift]).rawValue), enabled: true)); hotkey.unregister()

        // Календарь → заметки → «Дата и время»: форма растёт вместе с содержимым, а не остаётся прежней.
        func drawn() -> CGFloat {
            guard let v = panel.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return -1 }
            v.cacheDisplay(in: v.bounds, to: r); let s = CGFloat(r.pixelsHigh) / v.bounds.height, x = Int((v.bounds.width / 2 - 250) * s); var y = 5
            while y < r.pixelsHigh, (r.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.9 { y += 1 }; return CGFloat(y) / s
        }
        var wrong: [String] = []; q.cancelEditing()
        for wait in [0.05, 0.3, 0.8] {
            controller.setExpanded(true, pinned: true, tab: .calendar); await pause(wait); model.openQuickInput(.notes); await pause(wait); let low = model.size(for: .expanded).height
            q.pickingDate = true; let now = model.size(for: .expanded).height; await pause(0.5); let real = drawn()
            if now <= low || abs(real - now) > 3 { wrong.append("\(wait): было \(low), надо \(now), на экране \(real)") }; q.pickingDate = false; await pause(0.3)
        }
        check("календарь даты не обрезан", wrong.isEmpty, wrong.joined(separator: "; "))
        // Время: стрелка в поле меняет выделенное, набор цифр работает, Enter возвращает к тексту.
        func find<T: NSView>(_ v: NSView?, _ type: T.Type) -> T? { guard let v else { return nil }; if let hit = v as? T { return hit }; for s in v.subviews { if let hit = find(s, type) { return hit } }; return nil }
        q.chosenDate = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date().addingTimeInterval(86400)); q.pickingDate = true; await pause(0.5)
        if let picker = find(panel.contentView, NSDatePicker.self) {
            func hm() -> String { let c = Calendar.current.dateComponents([.hour, .minute], from: q.chosenDate!); return "\(c.hour!):\(c.minute!)" }
            check("время показано", picker.dateValue == q.chosenDate); panel.makeFirstResponder(picker); await pause(0.2)
            press("\u{F700}", 126, [.function, .numericPad]); await pause(0.2); check("выделены часы: вверх — плюс час", hm() == "11:0", hm())
            press("\u{F703}", 124, [.function, .numericPad]); press("\u{F700}", 126, [.function, .numericPad]); await pause(0.2); check("выделены минуты: плюс минута", hm() == "11:1", hm())
            press("4", 21); press("5", 23); await pause(1.2); check("минуты набираются цифрами", hm() == "11:45", hm())
            // Настоящие нажатия на «+» и «−» рядом с полем.
            func tap(_ dx: CGFloat, _ dy: CGFloat = 0) { let f = picker.convert(picker.bounds, to: nil)
                for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { panel.sendEvent(NSEvent.mouseEvent(with: k, location: NSPoint(x: f.midX + dx, y: f.midY + dy), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: k == .leftMouseDown ? 1 : 0)!) } }
            tap(115); await pause(0.3); check("выделены минуты: «+» — плюс минута", hm() == "11:46", hm())
            press("\r", 36); await pause(0.3); check("Enter возвращает к тексту", panel.firstResponder is QuickTextInput.TextView && q.chosenDate != nil)
            tap(115); await pause(0.3); check("без выделения «+» — до ближайших 30 минут", hm() == "12:0", hm())
            tap(115); await pause(0.3); check("без выделения «+» — ещё 30 минут", hm() == "12:30", hm())
            tap(-115); await pause(0.3); check("без выделения «−» — минус 30 минут", hm() == "12:0", hm())
            tap(110, 35); await pause(0.3); check("«Через час»", abs(q.chosenDate!.timeIntervalSinceNow - 3600) <= 61, "\(q.chosenDate!)")
        } else { check("поле времени найдено", false) }
        q.cancelEditing(); controller.setExpanded(false, pinned: false); await pause(0.4)

        // Напоминания в настоящем окне
        let a = model.alerts
        q.notes.add("Первое", remindAt: Date().addingTimeInterval(-2)); q.notes.add("Второе", remindAt: Date().addingTimeInterval(-1)); q.notes.check(); await pause(0.3)
        check("карточка напоминания выехала", model.mode == .peek && model.peek?.title == "Второе", "\(model.mode)")
        model.present(Peek(style: .mail, title: "Письмо", subtitle: "", icon: "envelope", tint: .blue)); check("письмо напоминание не перебивает", model.peek?.title == "Второе")
        controller.setExpanded(true, pinned: true, tab: .home); await pause(0.2); controller.setExpanded(false, pinned: false); await pause(0.3)
        check("после панели письмо, напоминание ждёт колокольчиком", model.peek?.title == "Письмо" && a.pending.count == 2 && model.activitySlots.left == .alert, model.peek?.title ?? "нет")
        model.onPeekClose?(); await pause(0.1); check("свёрнуто: виден колокольчик", model.mode == .collapsed && model.activitySlots.left == .alert)
        model.onShowAlert?(); check("нажали — карточка вернулась", model.peek?.title == "Второе")
        controller.setSessionLocked(true); check("блокировка прячет карточку", model.peek == nil && a.pending.count == 2)
        q.notes.add("Во время блокировки", remindAt: Date().addingTimeInterval(-1)); q.notes.check(); check("на блокировке ждёт", model.peek == nil && a.pending.count == 3)
        model.present(Peek(style: .timer, title: "Время вышло", subtitle: "", icon: "timer", tint: .white))
        controller.setSessionLocked(false); await pause(0.2); check("после входа показано пропущенное", model.peek?.title == "Во время блокировки", model.peek?.title ?? "нет")
        model.onPeekTap?(); check("«Готово» → следующее", a.pending.count == 2 && model.peek?.title == "Второе", model.peek?.title ?? "нет")
        model.onPeekClose?(); check("крестик → следующее", a.pending.count == 1 && model.peek?.title == "Первое"); q.notes.remove(a.pending[0].note!); await pause(0.3)
        check("заметку удалили — карточка ушла, таймер дождался", model.peek?.title == "Время вышло", model.peek?.title ?? "нет"); model.onPeekClose?(); await pause(0.2)
        check("всё отвечено — пусто", model.mode == .collapsed && a.pending.isEmpty && model.activitySlots.left != .alert)
        // Карточка сжимается сама через 20 секунд; без «держать» уходит насовсем.
        q.notes.add("Дождусь", remindAt: Date().addingTimeInterval(-1)); q.notes.check(); await pause(19); let still = model.peek != nil; await pause(3)
        check("20 секунд — и колокольчик", still && model.peek == nil && a.pending.count == 1 && model.activitySlots.left == .alert)
        UserDefaults.standard.register(defaults: [Prefs.keepAlerts: false]); model.onShowAlert?(); await pause(22)
        check("«не держать»: ушла совсем", model.peek == nil && a.pending.isEmpty); UserDefaults.standard.register(defaults: [Prefs.keepAlerts: true])
        panel.orderOut(nil)
    }
}
