import AppKit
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
    let suite = "Kladovka.MailAudit." + UUID().uuidString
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
