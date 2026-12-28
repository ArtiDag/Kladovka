import AppKit
import ImageIO
import Security

private struct AuditDataFailure: Error { let message: String }

@MainActor
func runAuditDataChecks() async throws {
    func require(_ value: Bool, _ message: String) throws {
        if !value { throw AuditDataFailure(message: message) }
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Kladovka-AuditData-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func write(_ name: String, _ value: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
        return url
    }
    func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    let option = try write("same/-m", "this is a selected file, not Move")
    let original = try write("same/original.txt", "original must remain")
    let zip = try Converter.performMulti("zip", [option, original])
    try require(fm.fileExists(atPath: original.path), "ZIP deleted the selected original")
    try require(try text(original) == "original must remain", "ZIP changed original contents")
    let extracted = try await Converter.perform("unzip", zip, progress: { _ in })
    try require(try text(extracted.appendingPathComponent("-m")) == "this is a selected file, not Move", "ZIP omitted -m")
    try require(try text(extracted.appendingPathComponent("original.txt")) == "original must remain", "ZIP lost original data")

    let singleZip = try await Converter.perform("zip", option, progress: { _ in })
    let singleExtracted = try await Converter.perform("unzip", singleZip, progress: { _ in })
    try require(try text(singleExtracted.appendingPathComponent("-m")) == "this is a selected file, not Move", "single ZIP option filename failed")

    let duplicateA = try write("A/report.txt", "A contents")
    let duplicateB = try write("B/report.txt", "B contents")
    let duplicateZip = try Converter.performMulti("zip", [duplicateA, duplicateB])
    let duplicateExtracted = try await Converter.perform("unzip", duplicateZip, progress: { _ in })
    let copied = try fm.contentsOfDirectory(at: duplicateExtracted, includingPropertiesForKeys: nil).map { try text($0) }
    try require(Set(copied) == ["A contents", "B contents"], "ZIP colliding basenames lost a selection")
    try require(try text(duplicateA) == "A contents" && text(duplicateB) == "B contents", "ZIP changed duplicate-named originals")

    for raw in ["https://meet.google.com/abc", "https://us02web.zoom.us/j/123", "https://telemost.yandex.ru/j/123",
                "https://teams.microsoft.com/l/meetup-join/123", "https://teams.live.com/meet/123"] {
        try require(MeetingLink.isSupported(URL(string: raw)!), "valid meeting rejected: \(raw)")
    }
    for raw in ["https://meet.google.com.evil.example/abc", "https://evilzoom.us/j/123", "https://telemost.yandex.evil/123",
                "http://meet.google.com/abc", "ftp://zoom.us/file", "https://meet.google.com@evil.example/abc",
                "https://user:password@meet.google.com/abc"] {
        try require(!MeetingLink.isSupported(URL(string: raw)!), "unsafe meeting accepted: \(raw)")
    }
    try require(MeetingLink.first(in: ["https://meet.google.com.evil.example/room https://meet.google.com/real"])?.host == "meet.google.com",
                "meeting extraction did not skip deceptive host")

    func batteryJSON(_ entries: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["SPBluetoothDataType": [["device_connected": entries]]])
    }
    let headphones = try batteryJSON([
        ["AirPods": ["device_batteryLevelLeft": "11%", "device_batteryLevelRight": "12%"]],
        ["AirPods Pro": ["device_batteryLevelLeft": "91%", "device_batteryLevelRight": "92%", "device_batteryLevelCase": "93%"]]
    ])
    let exact = HeadphonesMonitor.parseBattery(headphones, for: "AirPods Pro")
    try require(exact?.left == 91 && exact?.right == 92 && exact?.caseLevel == 93, "AirPods Pro read another device's battery")
    try require(HeadphonesMonitor.parseBattery(headphones, for: "AirPods Pro Max") == nil, "ambiguous partial battery guessed a device")
    try require(HeadphonesMonitor.parseBattery(headphones, for: "") == nil, "empty headphone name matched every device")
    let partial = try batteryJSON([["Arti AirPods": ["device_batteryLevelMain": "82%"]]])
    try require(HeadphonesMonitor.parseBattery(partial, for: "AirPods")?.single == 82, "unique fallback match lost")

    var updateCalls = 0, addCalls = 0
    var saved = "old password"
    let failed = MailKeychain.save("test@example.invalid", "new password", update: { _, _ in
        updateCalls += 1; return errSecAuthFailed
    }, add: { _ in addCalls += 1; saved = "new password"; return errSecSuccess })
    try require(!failed && updateCalls == 1 && addCalls == 0 && saved == "old password", "failed Keychain update replaced old secret")
    let updated = MailKeychain.save("test@example.invalid", "new password", update: { _, attributes in
        updateCalls += 1
        let values = attributes as NSDictionary
        saved = String(data: values[kSecValueData as String] as! Data, encoding: .utf8)!
        return errSecSuccess
    }, add: { _ in addCalls += 1; return errSecSuccess })
    try require(updated && saved == "new password" && addCalls == 0, "existing Keychain record was not updated atomically")
    let created = MailKeychain.save("new@example.invalid", "first password", update: { _, _ in errSecItemNotFound },
                                   add: { _ in addCalls += 1; return errSecSuccess })
    try require(created && addCalls == 1, "missing Keychain item was not added")

    let custom = MailAccount.preset(.custom, email: "test@example.invalid")
    let gmail = MailAccount.preset(.gmail, email: "test@example.invalid")
    let yandex = MailAccount.preset(.yandex, email: "test@example.invalid")
    try require(custom.passwordForLogin(" abc def ") == " abc def ", "custom IMAP password was changed")
    try require(yandex.passwordForLogin("abc def") == "abc def", "non-Google password was changed")
    try require(gmail.passwordForLogin("abcd efgh ijkl mnop") == "abcdefghijklmnop", "grouped Google app password not normalized")
    try require(gmail.passwordForLogin("abc def") == "abc def", "non-app Google password was silently changed")

    try await runAuditMailboxChecks()
}

/// Exercise the real account/poll orchestration without contacting a mail
/// server, reading Keychain, launching Mail or modifying the user's settings.
@MainActor private func runAuditMailboxChecks() async throws {
    func require(_ value: Bool, _ message: String) throws {
        if !value { throw AuditDataFailure(message: message) }
    }
    let suite = TestSettings.suite("Kladovka.MailAudit." + UUID().uuidString)
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.register(defaults: [Prefs.mailEnabled: true, Prefs.mailNotify: true, Prefs.mailFromApple: false])
    var snapshot = MailService.MailboxSnapshot(validity: 7, uids: [1, 2, 3, 4, 5])
    var passwords: [String: String] = [:]
    var hold = false
    var pending: CheckedContinuation<MailService.MailboxSnapshot, Error>?
    var operations = MailService.Operations()
    operations.mailbox = { _, _, _ in
        if hold { return try await withCheckedThrowingContinuation { pending = $0 } }
        return snapshot
    }
    operations.password = { passwords[$0] }
    operations.savePassword = { passwords[$0] = $1; return true }
    operations.removePassword = { passwords[$0] = nil }
    let service = MailService(defaults: defaults, automaticallyStart: false, operations: operations)
    var notifications = 0
    service.onNewMail = { _ in notifications += 1 }
    let original = MailAccount.preset(.custom, email: "audit@example.invalid")
    try require(await service.add(original, password: "first") == nil, "Could not add isolated mailbox fixture")
    try require(service.totalUnread == 5, "Initial mailbox unread count is wrong")
    let replacement = MailAccount.preset(.custom, email: original.email)
    snapshot.uids = [6, 7]
    try require(await service.add(replacement, password: "replacement") == nil, "Could not replace isolated mailbox")
    try require(service.accounts == [replacement] && service.totalUnread == 2 && service.status[original.id] == nil,
                "Replacing the same mailbox kept a duplicate unread status")
    try require(defaults.object(forKey: "mailMark." + original.id.uuidString) == nil,
                "Replacing the mailbox retained its old UID mark")
    let reloaded = MailService(defaults: defaults, automaticallyStart: false, operations: operations)
    try require(reloaded.accounts == [replacement], "Replacement mailbox did not persist")
    service.remove(replacement)
    try require(service.accounts.isEmpty && service.status.isEmpty && service.totalUnread == 0,
                "Deleting a replacement left unread mail behind")

    for fail in [false, true] {
        let account = MailAccount.preset(.custom, email: original.email)
        try require(await service.add(account, password: "poll") == nil, "Could not prepare removal race")
        hold = true
        let polling = Task { await service.checkAll() }
        for _ in 0..<200 where pending == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        guard let reply = pending else { throw AuditDataFailure(message: "Mailbox check did not reach its delayed reply") }
        pending = nil
        service.remove(account)
        if fail { reply.resume(throwing: NSError(domain: "Audit.IMAP", code: 1)) }
        else {
            reply.resume(returning: MailService.MailboxSnapshot(validity: 7, uids: [8],
                messages: [MailMessage(uid: 8, from: "Sender", subject: "Late")]))
        }
        await polling.value
        hold = false
        try require(service.status.isEmpty && service.totalUnread == 0 && notifications == 0,
                    "A deleted mailbox was restored by a late \(fail ? "failure" : "success")")
        try require(defaults.object(forKey: "mailMark." + account.id.uuidString) == nil,
                    "A deleted mailbox's UID mark was restored by a late reply")
    }

    let disabled = MailAccount.preset(.custom, email: original.email)
    try require(await service.add(disabled, password: "disable") == nil, "Could not prepare disabled-mail race")
    hold = true
    let polling = Task { await service.checkAll() }
    for _ in 0..<200 where pending == nil { try await Task.sleep(nanoseconds: 1_000_000) }
    guard let reply = pending else { throw AuditDataFailure(message: "Disabled-mail check did not start") }
    pending = nil
    defaults.set(false, forKey: Prefs.mailEnabled)
    reply.resume(returning: MailService.MailboxSnapshot(validity: 7, uids: [8],
        messages: [MailMessage(uid: 8, from: "Sender", subject: "Disabled")]))
    await polling.value
    try require(service.totalUnread == 2 && notifications == 0,
                "A late poll changed state or notified after mail was disabled")
}

/// Files that real programs produce and the first converter version mishandled.
@MainActor
func runConverterFixChecks() async throws {
    func require(_ value: Bool, _ message: String) throws { if !value { throw AuditDataFailure(message: message) } }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Kladovka-ConverterFixes-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    func write(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }
    func convert(_ id: String, _ name: String, _ value: String, encoding: String.Encoding = .utf8) async throws -> String {
        let out = try await Converter.perform(id, write(name, value.data(using: encoding)!), progress: { _ in })
        return try String(contentsOf: out, encoding: .utf8)
    }

    let srt = try await convert("sub.srt", "a.vtt", "WEBVTT\n\nNOTE x\n\n00:01.000 --> 00:02.500 align:start\nПривет\n\n00:03.000 --> 00:04.000\nМир\n")
    try require(srt == "1\n00:00:01,000 --> 00:00:02,500\nПривет\n\n2\n00:00:03,000 --> 00:00:04,000\nМир\n", "VTT without hours: " + srt)
    let vtt = try await convert("sub.vtt", "b.srt", "1\r\n01:02:03,004 --> 01:02:05,000\r\nА, б.\r\n")
    try require(vtt == "WEBVTT\n\n01:02:03.004 --> 01:02:05.000\nА, б.\n", "SRT to VTT: " + vtt)

    try require(try await convert("tab.tsv", "ru.csv", "Имя;Цена\nСтол;1,5\n") == "Имя\tЦена\nСтол\t1,5\n", "semicolon CSV")
    try require(try await convert("tab.tsv", "us.csv", "name,price\n\"a;b\",1.5\nc;d,2\n") == "name\tprice\na;b\t1.5\nc;d\t2\n", "comma CSV containing semicolons")
    try require(try await convert("tab.csv", "q.tsv", "5\" x\tдва\nтри\tчетыре\n") == "\"5\"\" x\",два\nтри,четыре\n", "quote inside a cell")

    for (name, encoding) in [("win.txt", String.Encoding.windowsCP1251), ("wide.txt", .utf16)] {
        try require(try await convert("doc.html", name, "Привет, мир", encoding: encoding).contains("Привет, мир"), "encoding of " + name)
    }
    try require(try await convert("doc.txt", "plain.html", "<p>Привет, мир</p>").contains("Привет, мир"), "HTML without charset")
    let md = try await convert("doc.md", "h.html", "<h1>Заголовок</h1><p>и <b>жирный</b> текст</p><ul><li>один</li></ul>")
    try require(md.contains("# Заголовок\n") && md.contains("и **жирный** текст") && md.contains("- один"), "HTML to Markdown: " + md)
    let html = try await convert("doc.html", "m.md", "# Заголовок\n\nтекст **жирный**\n")
    try require(!html.contains("# Заголовок") && html.contains("<b>жирный"), "Markdown formatting lost")

    let epub = try await Converter.perform("doc.epub", write("Том & <Джерри>.txt", Data("a & <b>\u{1}".utf8)), progress: { _ in })
    let book = root.appendingPathComponent("book")
    _ = Shell.run("/usr/bin/ditto", ["-x", "-k", epub.path, book.path])
    for part in ["content.opf", "content.xhtml", "nav.xhtml"] {
        _ = try XMLDocument(contentsOf: book.appendingPathComponent("OEBPS/" + part))
    }

    let a = try write("one/a.txt", Data("A".utf8)), b = try write("two/a.txt", Data("B".utf8))
    try require(Catalog.isMultiID("arc.tar", count: 2) && !Catalog.isMultiID("arc.tar", count: 1), "TAR must join several files")
    let listing = Shell.run("/usr/bin/tar", ["-tf", try Converter.performMulti("arc.tar", [a, b]).path]).1
    try require(listing.contains("a.txt") && listing.contains("a (2).txt"), "TAR from different folders: " + listing)

    for name in ["bad.gz", "bad.zip", "bad.tar"] {
        let bad = try write("damaged-" + name + "/" + name, Data("junk".utf8))
        do { _ = try await Converter.perform("unzip", bad, progress: { _ in }); throw AuditDataFailure(message: "accepted " + name) }
        catch is ConvertError { }
        try require(try fm.contentsOfDirectory(atPath: bad.deletingLastPathComponent().path) == [name], "leftovers after " + name)
    }

    let svg = try write("icon.svg", Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\" fill=\"red\"/></svg>".utf8))
    for id in ["to.png", "to.jpg", "to.pdf", "img.half"] {
        try require(fm.fileExists(atPath: try await Converter.perform(id, svg, progress: { _ in }).path), "SVG " + id)
    }
    // Второй кадр меняет только правый нижний угол: так экономят место все настоящие GIF.
    let clip = try write("clip.gif", animatedGIFFixture())
    func frames(_ url: URL) throws -> (count: Int, width: Int, height: Int, loops: Int?, delays: [Double], images: [CGImage]) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw AuditDataFailure(message: "GIF unreadable") }
        let gif = kCGImagePropertyGIFDictionary
        let images = (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
        let delays = images.indices.map { i -> Double in
            let p = (CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any])?[gif] as? [CFString: Any]
            return p?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? -1
        }
        // Само число в файле: ImageIO при чтении прибавляет к нему единицу.
        let bytes = try Data(contentsOf: url)
        let loops = bytes.range(of: Data("NETSCAPE2.0".utf8)).map { Int(bytes[$0.upperBound + 2]) + Int(bytes[$0.upperBound + 3]) * 256 }
        return (images.count, images.first?.width ?? 0, images.first?.height ?? 0, loops, delays, images)
    }
    func red(_ image: CGImage, _ x: Double, _ y: Double) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let c = rep.colorAt(x: Int(x * Double(image.width)), y: Int(y * Double(image.height)))?.usingColorSpace(.sRGB) else { return false }
        return c.redComponent > 0.7 && c.blueComponent < 0.3
    }
    let original = try frames(clip)
    try require(original.count == 2 && original.loops == 3 && original.width == 40 && original.height == 20, "GIF fixture: \(original)")
    for (id, turn, width, height) in [("img.half", nil, 20, 10), ("img.strip", nil, 40, 20), ("img.rotate", ImageRotation.right, 20, 40)] as [(String, ImageRotation?, Int, Int)] {
        let result = try frames(try await Converter.perform(id, clip, rotation: turn, progress: { _ in }))
        try require(result.count == 2 && result.loops == 3 && result.width == width && result.height == height
                    && abs(result.delays[0] - 0.2) < 0.011 && abs(result.delays[1] - 0.5) < 0.011, "animated GIF \(id): \(result)")
        // Неизменённая часть второго кадра обязана сохраниться, а не стать пустой.
        let kept = turn == nil ? (0.1, 0.2) : (0.8, 0.1), changed = turn == nil ? (0.9, 0.8) : (0.2, 0.9)
        try require(red(result.images[1], kept.0, kept.1) && !red(result.images[1], changed.0, changed.1), "GIF frame content \(id)")
    }

    let heavy = root.appendingPathComponent("heavy.gif")
    guard let writer = CGImageDestinationCreateWithURL(heavy as CFURL, "com.compuserve.gif" as CFString, 6, nil) else { throw AuditDataFailure(message: "GIF writer") }
    var seed: UInt32 = 7
    for _ in 0..<6 {
        var pixels = [UInt8](repeating: 255, count: 320 * 200 * 4)
        for i in pixels.indices where i % 4 != 3 { seed = seed &* 1_664_525 &+ 1_013_904_223; pixels[i] = UInt8(seed >> 24) }
        let context = CGContext(data: &pixels, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 320 * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        CGImageDestinationAddImage(writer, context!.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
    }
    try require(CGImageDestinationFinalize(writer), "heavy GIF")
    let packed = try await Converter.perform("img.compress", heavy, progress: { _ in })
    let packedFrames = try frames(packed)
    try require(packed.pathExtension == "gif" && packedFrames.count == 6 && packedFrames.width == 240 && packedFrames.loops == nil
                && (try Data(contentsOf: packed).count) < (try Data(contentsOf: heavy).count), "animated GIF compression")

    var load = SystemSnapshot(cpu: 13, cores: 10, memTotal: 1, memUsed: 0, memWired: 0, memCompressed: 0, diskTotal: 0, diskFree: 0,
                              temps: Temperatures(), battery: nil, apps: [AppUsage(name: "A", cpu: 1, mem: 1, processes: [])], appsMem: 1)
    let busy = [AppUsage(name: "big", cpu: 0, mem: 9, processes: []), AppUsage(name: "small", cpu: 5, mem: 1, processes: []),
                AppUsage(name: "mid", cpu: 0, mem: 4, processes: [])]
    try require(SystemStats.topByCPU(busy).map(\.name) == ["small", "big", "mid"], "CPU sorting")
    if let live = SystemStats.sample() { try require(!live.appsByCPU.isEmpty && live.appsByCPU.count <= 15, "CPU list is empty") }
    try require(load.unlistedCPU(besides: load.apps) == 12, "CPU of macOS services must be visible")
    load.cpu = 0.5
    try require(load.unlistedCPU(besides: load.apps) == 0, "unlisted CPU must not be negative")
    try require((0...5).map { WeatherService.retryDelay(afterFailures: $0) } == [nil, 60, 120, 240, 480, nil], "weather retry delays")
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
    let day = Date(timeIntervalSince1970: 1_797_811_200)   // 2026-12-21 00:00 UTC
    func hours(_ now: Double, _ offset: Double = 0) -> Double {
        CalendarEventEditor.defaultStart(for: day.addingTimeInterval(offset), now: day.addingTimeInterval(now * 3600), calendar: utc).timeIntervalSince(day) / 3600
    }
    try require(hours(8) == 10 && hours(15.5) == 16 && hours(23.5) == 24 && hours(15.5, 86_400) == 34, "default event time")

    try require(DeferredPeekQueue.waitsForCollapse(.timer) && !DeferredPeekQueue.waitsForCollapse(.track), "timer result must wait for the open panel")
}

/// 40×20, 2 кадра: красный целиком, затем синий угол 20×10. Собран вручную: ImageIO пишет только полные кадры.
private func animatedGIFFixture() -> Data {
    func block(_ x: UInt8, _ y: UInt8, _ w: UInt8, _ h: UInt8, _ color: Int, delay: UInt8) -> [UInt8] {
        // LZW без сжатия: коды по 3 бита, сброс словаря перед каждыми двумя точками.
        var bits: [Bool] = []
        func put(_ code: Int) { for i in 0..<3 { bits.append(code >> i & 1 == 1) } }
        for i in 0..<Int(w) * Int(h) { if i % 2 == 0 { put(4) }; put(color) }
        put(5)
        while bits.count % 8 != 0 { bits.append(false) }
        let bytes = stride(from: 0, to: bits.count, by: 8).map { s in (0..<8).reduce(UInt8(0)) { $0 | (bits[s + $1] ? 1 << UInt8($1) : 0) } }
        var out: [UInt8] = [0x21, 0xF9, 4, 4, delay, 0, 0, 0, 0x2C, x, 0, y, 0, w, 0, h, 0, 0, 2]
        for s in stride(from: 0, to: bytes.count, by: 255) {
            let part = bytes[s..<min(s + 255, bytes.count)]
            out.append(UInt8(part.count)); out += part
        }
        return out + [0]
    }
    var gif = Array("GIF89a".utf8) + [40, 0, 20, 0, 0xF1, 0, 0] + [255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0]
    gif += [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1, 3, 0, 0]
    gif += block(0, 0, 40, 20, 0, delay: 20) + block(20, 10, 20, 10, 1, delay: 50) + [0x3B]
    return Data(gif)
}
