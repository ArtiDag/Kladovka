import SwiftUI
import AppKit
import AVFoundation
import SQLite3

/// Проверки к правкам после большого обзора версии 1.1.0: каждая ловит ошибку, которая тогда нашлась.
@MainActor
enum ReviewFixChecks {
    private struct Failure: Error { let message: String }
    private static func fullscreen() async throws {
        typealias W = FullscreenCheck.Window
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1243)
        try require(FullscreenCheck.covers([W(pid: 1, frame: display, layer: 0)], display: display), "a borderless game is not noticed")
        try require(FullscreenCheck.covers([W(pid: 1, frame: display, layer: 1000)], display: display), "a game above the menu bar is not noticed")
        try require(!FullscreenCheck.covers([W(pid: 1, frame: CGRect(x: 0, y: 38, width: 1920, height: 1205), layer: 0)], display: display), "a maximized window hides the notch")
        try require(!FullscreenCheck.covers([W(pid: 1, frame: CGRect(x: 1920, y: -197, width: 2560, height: 1440), layer: 0)], display: display), "a game on another display hides the notch")
        try require(!FullscreenCheck.covers([W(pid: 1, frame: display, layer: 0, alpha: 0), W(pid: 1, frame: display, layer: -1)], display: display), "an invisible window or the desktop hides the notch")
        let spaces: [[String: Any]] = [["Display Identifier": "A", "Current Space": ["type": 4]], ["Display Identifier": "B", "Current Space": ["type": 0]]]
        try require(FullscreenCheck.isFullscreen(spaces: spaces, display: "A") && !FullscreenCheck.isFullscreen(spaces: spaces, display: "B"), "displays are mixed up")
        try require(FullscreenCheck.isFullscreen(spaces: [["Display Identifier": "Main", "Current Space": ["type": 4]]], display: "A") && !FullscreenCheck.isFullscreen(spaces: [], display: "A"), "shared spaces are not understood")
        try require(FullscreenCheck.isGame(category: "public.app-category.action-games") && FullscreenCheck.isGame(category: "public.app-category.games") && !FullscreenCheck.isGame(category: "public.app-category.music") && !FullscreenCheck.isGame(category: nil), "games are not recognised")
    }

    private static func require(_ value: Bool, _ message: String) throws { if !value { throw Failure(message: message) } }

    static let all: [(String, () async throws -> Void)] = [
        ("Mail is opened once per session and never after the person quits it", mailLaunch),
        ("Mail notifications obey both switches and write settings only when something is new", mailCache),
        ("Letters wait out a pause, the pause survives a restart and keeps only a number", mailPause),
        ("Envelope menu says why letters do not come", mailState),
        ("Existing users keep their choices, a new install starts with nothing enabled", firstRun),
        ("The log keeps whole lines and stays small", log),
        ("Files unpacked from a downloaded archive stay marked as downloaded", quarantine),
        ("Damaged and empty documents are refused with a clear reason", damagedDocuments),
        ("Errors of macOS and command line tools reach the person in plain words", plainErrors),
        ("GIF warns that only the beginning of a long video was used", gifLength),
        ("Battery warnings stay silent on the charger and start again without it", batteryOnPower),
        ("Timer survives a restart, a time that ran out meanwhile is reported once", timerRestart),
        ("Finished timer waits for an answer, Pomodoro goes on by a button", timerAnswer),
        ("Shortcuts never take over macOS, typing or each other", shortcuts),
        ("Weather comes back with the network and follows the system temperature unit", weatherNetwork),
        ("Notes come back from the internal copy, erased notes do not", notesBackup),
        ("Player says what it waits for and drops the error after a late answer", playerStage),
        ("Home without music is the same player and the nearest reminder", homeStart),
        ("Finished meetings stay in the day, but stop asking for attention", finishedMeetings),
        ("Full screen is told apart from a maximized window and from another display", fullscreen),
        ("Monitor keeps the colour of a program and counts its helpers with it", monitorPrograms),
        ("Wheel hint appears for the first few file drags only", wheelHint),
        ("Sizes speak the language of Kladovka and never spell zero as a word", sizes),
        ("Welcome shows a working wheel and offers nothing that is already allowed", welcome),
    ]

    private static func withDefaults(_ body: @MainActor (UserDefaults, String) async throws -> Void) async throws {
        let suite = TestSettings.suite("Kladovka.Review." + UUID().uuidString)
        let defaults = UserDefaults(suiteName: suite)!
        // Начальные значения macOS держит одни на весь процесс: без сброса следующая проверка открывала настоящую «Почту».
        defer {
            defaults.removePersistentDomain(forName: suite)
            defaults.register(defaults: [Prefs.mailEnabled: false, Prefs.mailFromApple: false, Prefs.mailFromCache: false, Prefs.mailLaunchApple: false])
        }
        try await body(defaults, suite)
    }

    private static func mailLaunch() async throws {
        try await withDefaults { d, _ in
            d.register(defaults: [Prefs.mailEnabled: true, Prefs.mailFromApple: true, Prefs.mailLaunchApple: true])
            var running = false, launches = 0
            var operations = MailService.Operations()
            operations.appleRunning = { running }
            operations.launchApple = { launches += 1 }
            operations.appleInboxes = { .success([]) }
            let mail = MailService(defaults: d, automaticallyStart: false, operations: operations)
            for _ in 0..<5 { await mail.checkAll() }
            try require(launches == 1, "closed Mail was opened \(launches) times")
            running = true; await mail.checkAll()
            running = false; for _ in 0..<3 { await mail.checkAll() }
            try require(launches == 1, "Mail reopened after the person quit it")
            await mail.checkNow()
            try require(launches == 2, "«Проверить» must open Mail again")
            d.set(false, forKey: Prefs.mailLaunchApple); await mail.checkNow()
            try require(launches == 2, "Mail opened although the switch is off")
        }
    }

    private static func mailCache() async throws {
        try require(!UserDefaults.standard.bool(forKey: Prefs.mailLaunchApple), "the previous check leaves «open Mail» switched on")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-MailCache-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); MailNotificationCache.working = false }
        let db = dir.appendingPathComponent("db")
        var handle: OpaquePointer?
        try require(sqlite3_open(db.path, &handle) == SQLITE_OK, "fixture database")
        defer { sqlite3_close(handle) }
        func sql(_ text: String) { sqlite3_exec(handle, text, nil, nil, nil) }
        func add(_ id: Int, _ title: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: ["req": ["titl": title, "subt": "Тема"]], format: .binary, options: 0)
            sql("INSERT INTO record VALUES (\(id), 1, x'\(data.map { String(format: "%02x", $0) }.joined())')")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(id))], ofItemAtPath: db.path)
        }
        sql("CREATE TABLE app (app_id INTEGER, identifier TEXT); CREATE TABLE record (rec_id INTEGER, app_id INTEGER, data BLOB); INSERT INTO app VALUES (1, 'com.apple.mail')")
        try add(1, "Старое")
        try await withDefaults { d, _ in
            d.register(defaults: [Prefs.mailEnabled: true, Prefs.mailFromCache: true, Prefs.mailNotify: true])
            var shown: [String] = [], writes = 0
            let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: d, queue: nil) { _ in writes += 1 }
            defer { NotificationCenter.default.removeObserver(observer) }
            let cache = MailNotificationCache(defaults: d, automaticallyStart: false, database: { db })
            cache.onMail = { shown += $0.map(\.title) }
            await cache.check()
            try require(cache.access == .ok && shown.isEmpty, "first check must only remember the position")
            let before = writes
            for _ in 0..<5 { await cache.check() }
            try require(writes == before, "idle checks wrote settings \(writes - before) times")
            try add(2, "Новое"); await cache.check()
            try require(shown == ["Новое"], "new mail lost: \(shown)")
            d.set(false, forKey: Prefs.mailNotify); try add(3, "Тихое"); await cache.check()
            d.set(true, forKey: Prefs.mailNotify); await cache.check()
            try require(shown == ["Новое"], "«Показывать новые письма» is ignored: \(shown)")
            d.set(false, forKey: Prefs.mailEnabled); try add(4, "Выключено"); await cache.check()
            try require(shown == ["Новое"] && cache.access == .unknown && !MailNotificationCache.working, "«Проверять почту» is ignored")
        }
    }

    private static func mailPause() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        try await withDefaults { d, suite in
            var now = Date(timeIntervalSince1970: 1_798_000_000), ended: [(Int, String?, Bool)] = []
            @MainActor func make() -> MailPause {
                let pause = MailPause(defaults: d, now: { now }); pause.onEnd = { ended.append(($0, $1?.from, $2)) }; return pause
            }
            @MainActor func note(_ count: Int, _ from: String) -> MailNote { MailNote(count: count, from: from, subject: "Тайная тема", boxes: "", tint: .white) {} }
            func saved() -> [String: Any] { (d.persistentDomain(forName: suite) ?? [:]).filter { $0.key.hasPrefix("mailPaused") } }

            let first = make(); first.start()
            try require(!first.isActive && ended.isEmpty && saved().isEmpty, "a pause appeared by itself")
            first.pause(until: now.addingTimeInterval(3600)); first.collect(note(2, "Анна")); first.collect(note(1, "Борис"))
            now += 3599; first.check()
            try require(first.isActive && ended.isEmpty, "the pause ended too early")
            try require(!"\(saved())".contains("Борис") && !"\(saved())".contains("Тайная") && saved().count == 2, "letters are written to settings: \(saved())")
            now += 1; first.check(); first.check()
            try require(ended.count == 1 && ended[0] == (3, "Борис", false) && first.until == nil && saved().isEmpty, "summary: \(ended)")

            ended = []; first.pause(until: now.addingTimeInterval(3600)); first.collect(note(4, "Вера"))
            now += 7200; let second = make()
            try require(ended.isEmpty, "the summary went out before anybody could show it")
            second.start(); second.start()
            try require(ended.count == 1 && ended[0] == (4, nil, false), "restart: \(ended)")

            ended = []; second.pause(until: now.addingTimeInterval(60)); second.resume(); second.resume()
            try require(ended.isEmpty && second.until == nil, "an empty summary was shown")
            second.pause(until: now.addingTimeInterval(60)); second.collect(note(1, "Глеб")); second.resume()
            try require(ended.count == 1 && ended[0] == (1, "Глеб", true), "resumed by hand: \(ended)")
            ended = []; second.pause(until: now.addingTimeInterval(60)); second.collect(note(1, "Дина")); second.cancel()
            try require(ended.isEmpty && !second.isActive && saved().isEmpty, "cancel")
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))! }
        try require(MailPause.morning(date(27, 15), calendar: calendar) == date(28, 9), "tomorrow")
        try require(MailPause.morning(date(27, 23, 59), calendar: calendar) == date(28, 9), "late evening")
        try require(MailPause.morning(date(28, 1), calendar: calendar) == date(28, 9), "after midnight the pause lasts more than a day")
        try require(MailPause.title(until: date(28, 9), now: date(27, 15), calendar: calendar).hasPrefix("Пауза до завтра, "), "title for tomorrow")
        try require(!MailPause.title(until: date(27, 16), now: date(27, 15), calendar: calendar).contains("завтра"), "title for today")
    }

    private static func mailState() async throws {
        try await withDefaults { d, _ in
            d.register(defaults: [Prefs.mailEnabled: true, Prefs.mailFromApple: true])
            var operations = MailService.Operations(), unread = [1, 2, 3]
            operations.appleRunning = { true }
            operations.appleInboxes = { .success([AppleMail.Inbox(account: MailAccount(provider: .custom, email: "a@example.com", host: ""), mailbox: "INBOX", unreadIDs: unread)]) }
            let mail = MailService(defaults: d, automaticallyStart: false, operations: operations), letter = Date()
            try require(mail.unread(since: nil) == nil, "nothing is known yet")
            await mail.checkAll(); unread = [3]
            try require(mail.unread(since: letter) == 3 && mail.unread(since: Date().addingTimeInterval(1)) == nil, "an old number hides new letters")
            await mail.checkAll(); try require(mail.unread(since: letter) == 1, "letters read during the pause are counted")
        }
        func state(enabled: Bool = true, notify: Bool = true, paused: Date? = nil, own: [Bool] = [], fromMail: Bool = true, running: Bool = true,
                   error: AppleMail.Failure? = nil, cache: Bool = false, cacheDenied: Bool = false) -> MailState {
            .of(enabled: enabled, notify: notify, pausedUntil: paused, own: own, fromMail: fromMail, mailRunning: running, mailError: error, fromCache: cache, cacheDenied: cacheDenied)
        }
        let later = Date().addingTimeInterval(60)
        try require(state() == .arriving && state(running: false) == .closed && state(error: .denied) == .denied && state(error: .failed("x")) == .failing, "Mail")
        try require(state(notify: false, paused: later) == .off && state(enabled: false) == .off && state(paused: later) == .paused(later), "switches")
        try require(state(own: [true], running: false) == .arriving && state(own: [false], fromMail: false) == .failing, "own mailboxes")
        try require(state(fromMail: false, cache: true) == .arriving && state(fromMail: false, cache: true, cacheDenied: true) == .noDiskAccess, "notification cache")
        try require(state(error: .denied, cache: true, cacheDenied: true) == .denied, "both sources are closed")
        try require(state(paused: later).isSilent && state(notify: false).isSilent && !state(running: false).isSilent, "crossed envelope")
    }

    private static func firstRun() async throws {
        try await withDefaults { d, suite in
            try require(Prefs.isFirstRun(d, domain: suite), "empty settings mean a new install")
            try require(Prefs.isFirstRun(d, domain: suite), "an interrupted introduction must be offered again")
            d.set(true, forKey: Prefs.welcomeDone)
            try require(!Prefs.isFirstRun(d, domain: suite), "finished introduction came back")
        }
        try await withDefaults { d, suite in
            d.set("dot", forKey: Prefs.mailBadge); d.set(false, forKey: Prefs.downloadsEnabled); d.set(3, forKey: "mailMarkApple.X"); d.set(["img.jpg": 2], forKey: Catalog.usageKey)
            try require(!Prefs.isFirstRun(d, domain: suite), "an existing user was taken for a new one")
            try require(d.bool(forKey: Prefs.calendarEnabled) && d.bool(forKey: Prefs.screenshotsOnShelf) && !d.bool(forKey: Prefs.downloadsEnabled),
                        "old choices were lost")
            try require(d.string(forKey: Prefs.quickHotkeyName) == "⇧⌥N" && d.integer(forKey: Prefs.hotkeyMods) == 655_360, "shortcuts changed for an existing user")
            try require(d.bool(forKey: Prefs.mailFromApple) && !d.bool(forKey: Prefs.mailFromCache), "mail sources are guessed wrong")
            try require(!WheelHintPlan.isAllowed(d), "the wheel hint bothers someone who already converts files")
        }
    }

    private static func log() async throws {
        let line = String(repeating: "ж", count: 200)
        for i in 0..<1500 { Log.write("\(i) \(line)") }
        let text = try String(contentsOf: Log.file, encoding: .utf8)
        try require(text.utf8.count < 520_000 && text.hasPrefix("20") && text.contains("1499 \(line)\n"), "log is \(text.utf8.count) bytes and starts with \(text.prefix(12))")
    }

    // MARK: Файлы

    private static func withFolder(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-Review-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    private static func failure(_ id: String, _ url: URL) async -> String? {
        do { _ = try await Converter.perform(id, url, progress: { _ in }); return nil }
        catch { return ConvertError.readable(error).message }
    }

    private static func quarantine() async throws {
        func mark(_ url: URL) -> String? {
            var bytes = [UInt8](repeating: 0, count: 200)
            let n = getxattr(url.path, "com.apple.quarantine", &bytes, 200, 0, 0)
            return n > 0 ? String(decoding: bytes.prefix(n), as: UTF8.self) : nil
        }
        try await withFolder { dir in
            let fm = FileManager.default, source = dir.appendingPathComponent("набор")
            try fm.createDirectory(at: source.appendingPathComponent("внутри"), withIntermediateDirectories: true)
            try Data("a".utf8).write(to: source.appendingPathComponent("a.txt"))
            try Data("b".utf8).write(to: source.appendingPathComponent("внутри/только чтение.txt"))
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: source.appendingPathComponent("внутри/только чтение.txt").path)
            let archives: [URL] = [try await Converter.perform("zip", source, progress: { _ in }), try await Converter.perform("arc.tar", source, progress: { _ in })]
            let packed = try await Converter.perform("arc.gz", source.appendingPathComponent("a.txt"), progress: { _ in })
            let tgz = dir.appendingPathComponent("набор2.tgz")
            _ = Shell.run("/usr/bin/tar", ["-czf", tgz.path, "-C", dir.path, "набор"])
            for archive in archives + [packed, tgz] {
                let clean = try await Converter.perform("unzip", archive, progress: { _ in })
                try require(mark(clean) == nil, "a local archive was marked as downloaded: " + archive.lastPathComponent)
                let value = "01c3;65a1b2c3;Safari;0000"
                try require(setxattr(archive.path, "com.apple.quarantine", value, value.utf8.count, 0, 0) == 0, "fixture attribute")
                let result = try await Converter.perform("unzip", archive, progress: { _ in })
                let all = [result] + (fm.enumerator(at: result, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                for url in all { try require(mark(url)?.hasPrefix("0183;65a1b2c3;Safari") == true, "\(archive.pathExtension): \(url.lastPathComponent) → \(mark(url) ?? "нет")") }
                if let locked = all.first(where: { $0.lastPathComponent == "только чтение.txt" }) {
                    try require((try fm.attributesOfItem(atPath: locked.path)[.posixPermissions] as? Int) == 0o444, "permissions changed")
                }
            }
        }
    }

    private static func damagedDocuments() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        try await withFolder { dir in
            func file(_ name: String, _ data: Data) throws -> URL { let u = dir.appendingPathComponent(name); try data.write(to: u); return u }
            let text = try file("текст.txt", Data("привет".utf8))
            let good = try Data(contentsOf: try await Converter.perform("doc.docx", text, progress: { _ in }))
            var junk = Data(count: 3000); for i in junk.indices { junk[i] = UInt8(truncatingIfNeeded: i &* 131 &+ 77) }
            for (name, data) in [("пусто.docx", Data()), ("пусто.txt", Data()), ("мусор.docx", junk), ("обрезан.docx", good.prefix(700)), ("текст.docx", Data("привет".utf8)),
                                 ("мусор.odt", junk), ("мусор.doc", junk), ("мусор.rtf", junk), ("под паролем.docx", Data([0xD0, 0xCF, 0x11, 0xE0]) + junk)] {
                let bad = try file(name, data)
                for id in ["doc.pdf", "doc.txt", "doc.md"] where !name.hasSuffix(String(id.dropFirst(4))) {
                    let message = await failure(id, bad)
                    try require(message != nil, "\(name) → \(id) was accepted")
                    try require(message!.range(of: "[а-я]", options: .regularExpression) != nil && !message!.contains("couldn"), "\(name): \(message!)")
                }
            }
            try require(await failure("doc.pdf", try file("пароль.docx", Data([0xD0, 0xCF, 0x11, 0xE0]) + junk)) == "документ защищён паролем", "password")
            // «.doc», внутри которого RTF или веб-страница, — обычное дело, его читаем.
            let rtf = try Data(contentsOf: try await Converter.perform("doc.rtf", text, progress: { _ in }))
            for (name, data) in [("rtf.doc", rtf), ("page.doc", Data("<html><body><p>привет</p></body></html>".utf8)), ("новый.doc", good), ("хороший.docx", good)] {
                let out = try await Converter.perform("doc.txt", try file(name, data), progress: { _ in })
                try require(try String(contentsOf: out, encoding: .utf8).contains("привет"), "\(name) is unreadable")
            }
        }
    }

    private static func plainErrors() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        try await withFolder { dir in
            let junk = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 77) })
            func file(_ name: String, _ data: Data) throws -> URL { let u = dir.appendingPathComponent(name); try data.write(to: u); return u }
            let secret = try file("a.txt", Data("a".utf8)), zip = dir.appendingPathComponent("секрет.zip")
            _ = Shell.run("/usr/bin/zip", ["-q", "-j", "-P", "x", zip.path, secret.path])
            try require(await failure("unzip", zip) == "архив защищён паролем", "encrypted ZIP: \(await failure("unzip", zip) ?? "принят")")
            for (id, name) in [("unzip", "a.zip"), ("unzip", "a.tar"), ("unzip", "a.gz"), ("aud.m4a", "a.mp3"), ("vid.720", "a.mp4"), ("to.png", "a.jpg"), ("pdf.txt", "a.pdf")] {
                let message = await failure(id, try file(name, junk))
                try require(message?.range(of: "[A-Za-z]{4,}", options: .regularExpression) == nil && message != nil, "\(name): \(message ?? "принят")")
            }
            try require(await failure("doc.txt", dir.appendingPathComponent("нет.docx")) == "файл уже переместили или удалили", "missing file")
        }
    }

    private static func gifLength() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        try await withFolder { dir in
            for (name, seconds, warns) in [("длинное.mov", 17.0, true), ("короткое.mov", 1.0, false)] {
                let url = dir.appendingPathComponent(name)
                try await movie(url, seconds: seconds)
                let service = ConverterService()
                var note: String??
                service.onDone = { _, _, text in note = .some(text) }
                service.onFail = { _, message in note = .some("ошибка: " + message) }
                service.run(ConvertAction(id: "vid.gif", title: "GIF", symbol: "photo"), [url])
                for _ in 0..<600 where note == nil { try await Task.sleep(nanoseconds: 50_000_000) }
                try require((note ?? nil)?.contains("Взято начало, 15 с") == (warns ? true : nil), "\(name): \(String(describing: note))")
            }
        }
    }

    private static func batteryOnPower() async throws {
        var warnings = BatteryWarningThresholds()
        try require(warnings.consume(percent: 9) == 9 && warnings.consume(percent: 8) == nil, "warning on battery")
        try require(warnings.consume(percent: 4, pluggedIn: true) == nil && warnings.consume(percent: 5, pluggedIn: true) == nil, "warned while charging")
        try require(warnings.consume(percent: 5) == 5, "unplugged with an almost empty battery and nothing was said")
    }

    private static func timerRestart() async throws {
        try await withDefaults { d, _ in
            var done: [FocusTimer.Finished] = []
            @MainActor func reopened() -> FocusTimer {
                let timer = FocusTimer(defaults: d)
                timer.onFinish = { done.append($0) }
                timer.restore()
                return timer
            }
            func saved(endsIn seconds: Double) throws {
                var json = try JSONSerialization.jsonObject(with: d.data(forKey: FocusTimer.key)!) as! [String: Any]
                json["endsAt"] = Date().addingTimeInterval(seconds).timeIntervalSinceReferenceDate
                d.set(try JSONSerialization.data(withJSONObject: json), forKey: FocusTimer.key)
            }
            FocusTimer(defaults: d).start(minutes: 25)
            let running = reopened()
            try require(running.isRunning && !running.isPaused && abs(running.remaining(at: Date()) - 1500) < 3, "running timer was lost")
            running.pause()
            let paused = reopened()
            try require(paused.isPaused && abs(paused.remaining(at: Date()) - 1500) < 3 && paused.total == 1500, "paused timer was lost")
            paused.stop()
            try require(!reopened().isRunning && done.isEmpty, "stopped timer came back")
            for (late, reports) in [(-90.0, 1), (-7200, 0)] {
                done = []
                FocusTimer(defaults: d).start(minutes: 10)
                try saved(endsIn: late)
                try require(!reopened().isRunning && !reopened().isRunning && done.count == reports, "\(late): \(done.count) reports")
                if reports > 0 { try require(done[0].minutes == 10 && abs(done[0].date.timeIntervalSinceNow - late) < 3, "wrong finish time") }
            }
        }
    }

    private static func timerAnswer() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        try await withDefaults { d, _ in
            @MainActor func make() -> AppModel { AppModel(shelf: ShelfStore(defaults: d), quick: QuickInputModel(defaults: d, copy: { _ in }), alertDefaults: d) }
            let model = make(); defer { model.media.stop() }
            @MainActor func finish() { model.timer.extend(by: -model.timer.remaining(at: Date())) }
            model.timer.start(minutes: 3); finish()
            try require(!model.timer.isRunning && model.alerts.pending.map(\.title) == ["Время вышло"], "nothing waits: \(model.alerts.pending)")
            var card = model.card(for: model.alerts.pending[0])
            try require(card.subtitle == "Таймер на 3 мин" && card.actionTitle == "Готово" && card.extra.map(\.title) == ["Ещё 5 мин"], "card: \(card.subtitle)")
            let again = make(); defer { again.media.stop() }
            try require(again.alerts.pending.map(\.title) == ["Время вышло"], "unanswered timer was lost by a restart")
            card.extra[0].action()
            try require(model.alerts.pending.isEmpty && model.timer.total == 300, "five more minutes")
            finish(); model.timer.start(minutes: 10)
            try require(model.alerts.pending.isEmpty, "a new timer must answer the previous one"); model.timer.stop()

            var rests: [TimeInterval] = []
            model.timer.start(minutes: 25, phase: .work)
            for round in 1...4 {
                try require(model.timer.phaseTitle == "Работа, круг \(round) из 4", model.timer.phaseTitle ?? "нет")
                finish(); rests.append(model.timer.total)
                try require(model.timer.phase == .rest && model.alerts.pending.isEmpty, "rest must start by itself")
                finish()
                card = model.card(for: model.alerts.pending[0])
                try require(card.title == "Перерыв окончен" && card.actionTitle == "Начать 25 мин" && !model.timer.isRunning, "round started without the person")
                card.action?()
            }
            try require(rests == [300, 300, 300, 900] && model.timer.phaseTitle == "Работа, круг 1 из 4", "breaks: \(rests)")
            model.timer.stop()
        }
    }

    private static func shortcuts() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        try await withDefaults { d, _ in
            func key(_ code: Int, _ flags: NSEvent.ModifierFlags) -> Shortcut { Shortcut(code: code, mods: Int(flags.rawValue)) }
            func save(_ command: HotkeyCommand, _ shortcut: Shortcut, on: Bool = true) {
                d.set(on, forKey: command.keys.enabled); d.set(shortcut.code, forKey: command.keys.code); d.set(shortcut.mods, forKey: command.keys.mods)
            }
            let k = key(40, [.control, .shift]), n = key(45, [.control, .shift]), screenshot = key(21, [.command, .shift])
            func problem(_ s: Shortcut, _ c: HotkeyCommand = .tools) -> String? { s.problem(for: c, in: d, system: [screenshot]) }
            save(.expand, k); save(.notes, n)
            try require(problem(key(8, [.control, .shift])) == nil, "a free shortcut was refused")
            for (s, why) in [(key(40, []), "Добавь"), (key(40, [.shift]), "Добавь"), (key(8, [.command]), "в программах"), (screenshot, "macOS"), (key(12, [.control, .command]), "macOS"), (k, "Развернуть чёлку"), (n, "Заметки")] {
                try require(problem(s)?.contains(why) == true, "\(s.name): \(problem(s) ?? "принято")")
            }
            try require(problem(k, .expand) == nil, "a command is in conflict with itself")
            save(.notes, n, on: false); try require(problem(n) == nil, "a switched off shortcut still holds the keys")
            save(.notes, k); save(.tools, n)
            try require(HotkeyCommand.assigned(in: d) == [.expand: k, .tools: n], "one shortcut answers for two commands")
            try require(k.name == "⌃⇧K" && key(49, [.option]).name == "⌥Пробел" && key(122, [.command, .option]).name == "⌥⌘F1", "names: \(k.name)")
        }
    }

    private static func weatherNetwork() async throws {
        try await withDefaults { d, _ in
            d.set(true, forKey: Prefs.weatherEnabled); d.set("Город", forKey: Prefs.weatherCity); d.set(0.0, forKey: Prefs.weatherLat); d.set(0.0, forKey: Prefs.weatherLon)
            var answer: WeatherService.Forecast?, asked = 0, clock = Date()
            let weather = WeatherService(defaults: d, automaticallyStart: false, fetchForecast: { _, _ in asked += 1; return answer }, fetchLocations: { _ in [] }, now: { clock })
            defer { weather.stop() }
            @MainActor func settle() async throws { for _ in 0..<200 where weather.refreshing || asked == 0 { try await Task.sleep(nanoseconds: 2_000_000) } }
            weather.refresh(); try await settle()
            weather.networkChanged(online: false); answer = (3, "1", nil, 0, 5, true); weather.networkChanged(online: true); try await settle()
            try require(asked == 2 && weather.temp == 3 && weather.forecastError == nil, "the network came back unnoticed")
            weather.networkChanged(online: false); weather.networkChanged(online: true); try await settle()
            try require(asked == 2, "fresh weather was asked for again")
            clock += 3600; weather.networkChanged(online: false); weather.networkChanged(online: true); try await settle()
            try require(asked == 3, "stale weather stayed after sleep")
            try require(WeatherService.usesFahrenheit(unit: nil, region: "US") && !WeatherService.usesFahrenheit(unit: "Celsius", region: "US")
                && WeatherService.usesFahrenheit(unit: "Fahrenheit", region: "RU") && !WeatherService.usesFahrenheit(unit: nil, region: "RU"), "temperature unit")
        }
    }

    private static func notesBackup() async throws {
        try await withFolder { dir in
            let copy = dir.appendingPathComponent("Копия/notes.json")
            try await withDefaults { d, _ in
                let store = NotesStore(defaults: d, backup: copy)
                store.add("Первая"); store.add("Вторая")
                let rights = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
                try require(rights == 0o600, "others can read the copy: \(rights ?? 0)")
                for broken in [nil, Data("не заметки".utf8)] {
                    d.set(broken, forKey: NotesStore.key)
                    try require(NotesStore(defaults: d, backup: copy).notes.map(\.text) == ["Вторая", "Первая"], "notes were not restored")
                    try require(NotesStore(defaults: d).notes.count == 2, "restored notes were not written back")
                }
                NotesStore(defaults: d, backup: copy).removeAll()
                try require(!(try String(contentsOf: copy, encoding: .utf8)).contains("Первая"), "erased notes stay in the copy")
                try require(NotesStore(defaults: d, backup: copy).notes.isEmpty, "erased notes came back")
            }
        }
    }

    private static func playerStage() async throws {
        Lang.modeForTests = "ru"; defer { Lang.modeForTests = nil }
        func track(_ title: String, playing: Bool) -> NowPlaying {
            var s = NowPlaying(); s.title = title; s.artist = "Исполнитель"; s.sourceBundleID = MusicSource.yandex.bundleID
            s.playing = playing; s.rate = playing ? 1 : 0; s.duration = 200; return s
        }
        var stages: [String] = [], visible = false, media: MediaService!
        let operations = PinnedPlaybackOperations(isRunning: { true }, launchInBackground: { true }, send: { _, _ in .unconfirmed },
            sleep: { _ in if let stage = media.controlStage, stages.last != stage { stages.append(stage) }; await Task.yield() },
            isWindowVisible: { visible }, showWindow: { if let stage = media.controlStage { stages.append(stage) }; visible = true })
        media = MediaService(automaticallyStart: false, source: .yandex, pinnedPlayback: operations); defer { media.stop() }
        media.applySnapshot(track("Песня", playing: false))
        media.togglePlayPause()
        for _ in 0..<2000 where media.controlError == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        try require(stages == ["Открываю Яндекс Музыку…", "Жду, пока загрузится плеер…", "Включаю…"], "stages: \(stages)")
        try require(media.controlStage == nil && media.displaySubtitle.contains("не подтвердила"), "error is hidden: \(media.displaySubtitle)")
        media.applySnapshot(track("Песня", playing: false))
        try require(media.controlError != nil, "the same state is not an answer")
        media.applySnapshot(track("Песня", playing: true))
        try require(media.controlError == nil && media.displaySubtitle == "Исполнитель", "the error outlived the answer")
    }

    private static func homeStart() async throws {
        let now = Date()
        func note(_ text: String, in seconds: Double?, fired: Bool = false) -> Note {
            var n = Note(text: text, created: now, remindAt: seconds.map(now.addingTimeInterval)); n.fired = fired; return n
        }
        try require(HomeStart.reminder([], now: now) == nil && HomeStart.reminder([note("Без срока", in: nil), note("Прошло", in: -60, fired: true)], now: now) == nil, "a note without a coming date is on Home")
        let next = HomeStart.reminder([note("Прошло", in: -60, fired: true), note("Позже", in: 7200), note("Скоро\nи подробно", in: 600)], now: now)
        try require(next?.text == "Скоро и подробно" && next?.label.isEmpty == false, "the nearest reminder is \(String(describing: next))")
        for has in [false, true] {
            let height = NSHostingView(rootView: VStack(spacing: PanelLayout.rowSpacing) { MusicCardContent(snapshot: LockScreenSnapshot(title: "Ничего не играет", subtitle: "Яндекс Музыка"), hasTrack: false); if has, let next { HomeReminderRow(reminder: next) } }.frame(width: 600)).fittingSize.height
            try require(abs(height - PanelLayout.startHeight(reminder: has)) < 0.5, "Home without music: \(height), reserved \(PanelLayout.startHeight(reminder: has))")
        }
    }

    private static func finishedMeetings() async throws {
        let now = Date()
        func event(_ id: String, _ start: Double, _ end: Double, allDay: Bool = false, link: Bool = true) -> CalendarEntry {
            CalendarEntry(id: id, eventID: id, title: id, start: now.addingTimeInterval(start * 60), end: now.addingTimeInterval(end * 60), allDay: allDay,
                          calendarID: "a", color: .systemGreen, link: link ? URL(string: "https://meet.example.com/a") : nil)
        }
        let past = event("past", -120, -60), late = event("late", -60, -10), live = event("live", -10, 20), later = event("later", 60, 90), day = event("day", -600, 600, allDay: true)
        try require(past.isOver(at: now) && late.isOver(at: now) && !live.isOver(at: now) && !event("d", -900, -10, allDay: true).isOver(at: now), "wrong events are over")
        try require(!past.canJoin(at: now) && late.canJoin(at: now) && live.canJoin(at: now) && !event("n", 1, 2, link: false).canJoin(at: now), "the camera is on wrong events")
        try require(CalendarMonth.isDone([past, late, day], at: now) && !CalendarMonth.isDone([past, live], at: now) && !CalendarMonth.isDone([day], at: now) && !CalendarMonth.isDone([], at: now), "the day is finished at a wrong time")
        try require(CalendarMonth.firstCurrent([day, past, late, live, later], at: now)?.id == "live" && CalendarMonth.firstCurrent([past, later], at: now)?.id == "later" && CalendarMonth.firstCurrent([past, late], at: now)?.id == "late", "a long day opens at a wrong meeting")
        try require(ShelfName.lines("Отпуск.png", width: 78) == ["Отпуск.png"] && ShelfName.lines("Договор аренды.pdf", width: 78) == ["Договор", "аренды.pdf"] && ShelfName.lines("IMG_20261225_194304_edited.heic", width: 78).count == 1, "a file name breaks inside a word")
        try require(CalendarMonth.upcoming([past, event("far", 9000, 9060), later, day, live], after: now)?.id == "later", "the next meeting is wrong")
    }

    private static func monitorPrograms() async throws {
        var colors = ShareColors(); colors.update(["a", "b", "c"])
        let a = colors.color("a"), c = colors.color("c")
        colors.update(["c", "d", "a"])
        try require(colors.color("a") == a && colors.color("c") == c, "a program changed its colour with its place")
        try require(colors.color("b") == Theme.otherShare && colors.color("d") != Theme.otherShare, "a freed colour is lost")
        try require(SystemStats.appPath("/Applications/Яндекс Музыка.app/Contents/Frameworks/Яндекс Музыка Helper.app/Contents/MacOS/x") == "/Applications/Яндекс Музыка.app", "a helper is not counted with its program")
        try require(SystemStats.appPath("/usr/sbin/syslogd") == nil, "a service became a program")
        try require(SystemStats.fullName("Яндекс Музыка Helpe", path: "/x/Яндекс Музыка Helper") == "Яндекс Музыка Helper" && SystemStats.fullName("Mail", path: "/x/Mail2") == "Mail", "the name is cut")
    }

    private static func wheelHint() async throws {
        try await withDefaults { d, _ in
            d.register(defaults: [Prefs.converterWheel: true])
            func drag(files: Bool = true) -> [Bool] {
                var plan = WheelHintPlan(allowed: WheelHintPlan.isAllowed(d))
                return [0, 0.3, 0.7, 2, 4.4, 5].map { t in
                    if plan.needsProbe(at: t) { plan.probed(at: t, files: files) }
                    let visible = plan.isVisible(at: t)
                    if visible { plan.count(in: d) }
                    return visible
                }
            }
            try require(drag(files: false).allSatisfy { !$0 } && d.integer(forKey: Prefs.wheelHintsShown) == 0, "text selection brought the hint")
            for n in 1...WheelHintPlan.limit {
                try require(drag() == [false, false, true, true, true, false], "drag \(n): the hint is not where it should be")
                try require(d.integer(forKey: Prefs.wheelHintsShown) == n, "one drag must count once")
            }
            try require(drag().allSatisfy { !$0 }, "the hint never stops")
            d.set(0, forKey: Prefs.wheelHintsShown); d.set(true, forKey: Prefs.wheelUsed)
            try require(drag().allSatisfy { !$0 }, "the hint stays after the wheel was used")
            var idle = WheelHintPlan(allowed: false)
            try require(!idle.needsProbe(at: 0), "a finished hint still reads the drag pasteboard"); idle.probed(at: 0, files: true)
            try require(!idle.isVisible(at: 1), "a finished hint is visible")
        }
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944), size = CGSize(width: 280, height: 32)
        for point in [CGPoint(x: 2, y: 2), CGPoint(x: 1510, y: 942), CGPoint(x: 700, y: 500), CGPoint(x: 756, y: 930)] {
            let frame = CGRect(origin: WheelHintPanel.origin(for: size, at: point, in: screen), size: size)
            try require(screen.contains(frame), "the hint leaves the screen at \(point): \(frame)")
            try require(!frame.insetBy(dx: 0, dy: -20).contains(point), "the hint covers the file at \(point)")
        }
    }

    private static func sizes() async throws {
        defer { Lang.modeForTests = "ru" }
        Lang.modeForTests = "ru"
        let ru = [memText(0), memText(72_000), memText(12_920_000_000), diskText(994_610_000_000)].map { $0.replacingOccurrences(of: "\u{A0}", with: " ") }
        try require(ru == ["0 байт", "70 КБ", "12,03 ГБ", "994,61 ГБ"], "Russian sizes: \(ru)")
        Lang.modeForTests = "en"
        let en = [memText(0), memText(72_000), diskText(994_610_000_000)].map { $0.replacingOccurrences(of: "\u{A0}", with: " ") }
        try require(en == ["0 bytes", "70 KB", "994.61 GB"], "English sizes: \(en)")
    }

    private static func welcome() async throws {
        let wheel = WelcomeState.sampleWheel()
        try require(wheel.actions.count == WheelGeometry.maxSectors && wheel.isArmed && wheel.hovered == .sector(0), "the wheel on the picture is not ready")
        try require(!wheel.actions.contains { $0.title == "HEIC" }, "the sample offers its own format")
        for language in ["ru", "en"] {
            Lang.modeForTests = language
            let texts = WelcomeFeature.allCases.flatMap { [$0.title, $0.why] }
            try require(texts.allSatisfy { !$0.isEmpty } && Set(texts).count == texts.count, "a row of the welcome has no text in \(language)")
        }
        Lang.modeForTests = "ru"
    }

    private static func movie(_ url: URL, seconds: Double) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for i in 0...Int(seconds * 2) {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            adaptor.append(buffer!, withPresentationTime: CMTime(seconds: Double(i) / 2, preferredTimescale: 600))
        }
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        input.markAsFinished(); await writer.finishWriting()
        guard writer.status == .completed else { throw Failure(message: "fixture movie") }
    }
}
