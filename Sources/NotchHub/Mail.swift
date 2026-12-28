import AppKit
import CryptoKit
import Network
import Security
import SwiftUI

// MARK: - Ящик

/// Почтовый ящик. В настройках хранится только адрес и сервер; пароль приложения — в Связке ключей.
struct MailAccount: Codable, Identifiable, Equatable {
    enum Provider: String, Codable, CaseIterable { case gmail, yandex, mailru, custom }

    var id = UUID()
    var provider: Provider
    var email: String
    var host: String
    var port: Int = 993

    static func preset(_ p: Provider, email: String) -> MailAccount {
        switch p {
        case .gmail: return MailAccount(provider: p, email: email, host: "imap.gmail.com")
        case .yandex: return MailAccount(provider: p, email: email, host: "imap.yandex.ru")
        case .mailru: return MailAccount(provider: p, email: email, host: "imap.mail.ru")
        case .custom: return MailAccount(provider: p, email: email, host: "")
        }
    }

    var name: String {
        switch provider {
        case .gmail: return "Gmail"
        case .yandex: return tr("Яндекс Почта", "Yandex Mail")
        case .mailru: return "Mail.ru"
        case .custom: return host
        }
    }

    var tint: Color {
        switch provider {
        case .gmail: return Color(red: 0.92, green: 0.26, blue: 0.21)
        case .yandex: return Color(red: 1.0, green: 0.80, blue: 0.0)
        case .mailru: return Color(red: 0.0, green: 0.47, blue: 1.0)
        case .custom: return Theme.silver
        }
    }

    /// Куда вести по клику на уведомление.
    var webURL: URL? {
        switch provider {
        case .gmail:
            let e = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://mail.google.com/mail/u/?authuser=\(e)")
        case .yandex: return URL(string: "https://mail.yandex.ru")
        case .mailru: return URL(string: "https://e.mail.ru/inbox")
        case .custom: return nil
        }
    }

    /// Где получить пароль приложения.
    var appPasswordHelp: URL? {
        switch provider {
        case .gmail: return URL(string: "https://myaccount.google.com/apppasswords")
        case .yandex: return URL(string: "https://id.yandex.ru/security/app-passwords")
        case .mailru: return URL(string: "https://account.mail.ru/user/2-step-auth/passwords")
        case .custom: return nil
        }
    }

    func passwordForLogin(_ value: String) -> String {
        // Google displays its 16-letter app passwords in groups. Do not alter a
        // legitimate password for a custom server or any other provider.
        let compact = value.replacingOccurrences(of: " ", with: "")
        if provider == .gmail, compact.utf8.count == 16,
           compact.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) { return compact }
        return value
    }
}

struct MailMessage: Equatable {
    var uid: UInt32
    var from: String
    var subject: String
    /// message://… — открыть именно это письмо в «Почте» macOS.
    var link: URL? = nil
}

// MARK: - Пароли в Связке ключей

enum MailKeychain {
    private static let service = "NotchHub Mail"

    static func password(_ email: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: email, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func save(_ email: String, _ password: String) -> Bool {
        save(email, password, update: { SecItemUpdate($0, $1) }, add: { SecItemAdd($0, nil) })
    }

    static func save(_ email: String, _ password: String,
                     update: (CFDictionary, CFDictionary) -> OSStatus,
                     add: (CFDictionary) -> OSStatus) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: email]
        let attributes: [String: Any] = [kSecValueData as String: Data(password.utf8),
                                         kSecAttrLabel as String: "Kladovka — \(email)"]
        let status = update(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let added = add(query.merging(attributes) { _, new in new } as CFDictionary)
        if added == errSecDuplicateItem {
            return update(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
        }
        return added == errSecSuccess
    }

    static func remove(_ email: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: email]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - IMAP

enum IMAPError: LocalizedError {
    case connection(String), timeout, auth, server(String)
    var errorDescription: String? {
        switch self {
        case .connection(let s): return tr("нет соединения с сервером", "can't reach the server") + (s.isEmpty ? "" : " (\(s))")
        case .timeout: return tr("сервер не ответил", "server didn't respond")
        case .auth: return tr("не подошёл адрес или пароль приложения", "wrong address or app password")
        case .server(let s): return s
        }
    }
}

/// Минимальный IMAP-клиент: вход, ящик «Входящие», новые непрочитанные письма и их отправитель/тема.
/// Письма читаются через BODY.PEEK — они не помечаются прочитанными.
final class IMAPClient: @unchecked Sendable {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "notchhub.imap")
    private var buffer = Data()
    private var tagN = 0

    init(host: String, port: Int, tls: Bool = true) {
        conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(clamping: port)),
                            using: tls ? .tls : .tcp)
    }

    func connect() async throws {
        try await withTimeout(15) { done in
            self.conn.stateUpdateHandler = { st in
                switch st {
                case .ready: done(.success(()))
                case .failed(let e): done(.failure(IMAPError.connection(e.localizedDescription)))
                case .waiting(let e): done(.failure(IMAPError.connection(e.localizedDescription)))
                default: break
                }
            }
            self.conn.start(queue: self.queue)
        }
        _ = try await readLine()   // приветствие сервера: * OK ...
    }

    func close() {
        conn.cancel()
    }

    func login(_ user: String, _ pass: String) async throws {
        let (status, _) = try await command("LOGIN \(quote(user)) \(quote(pass))")
        guard status.hasPrefix("OK") else { throw IMAPError.auth }
    }

    /// UIDVALIDITY и список UID непрочитанных во «Входящих».
    func unseen() async throws -> (validity: UInt32, uids: [UInt32]) {
        let (st, lines) = try await command("EXAMINE INBOX")
        guard st.hasPrefix("OK") else { throw IMAPError.server(st) }
        var validity: UInt32 = 0
        for l in lines {
            if let r = l.range(of: "UIDVALIDITY ") {
                validity = UInt32(l[r.upperBound...].prefix { $0.isNumber }) ?? 0
            }
        }
        let (st2, lines2) = try await command("UID SEARCH UNSEEN")
        guard st2.hasPrefix("OK") else { throw IMAPError.server(st2) }
        var uids: [UInt32] = []
        for l in lines2 where l.hasPrefix("* SEARCH") {
            uids += l.dropFirst(8).split(separator: " ").compactMap { UInt32($0) }
        }
        return (validity, uids.sorted())
    }

    func headers(_ uids: [UInt32]) async throws -> [MailMessage] {
        guard !uids.isEmpty else { return [] }
        let set = uids.map(String.init).joined(separator: ",")
        let (st, lines) = try await command("UID FETCH \(set) (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT)])")
        guard st.hasPrefix("OK") else { throw IMAPError.server(st) }
        // Ответ на письмо — одна склеенная строка: «* 3 FETCH (UID 5 BODY[…]» \n заголовки \n «)».
        // UID сервер может поставить и до, и после литерала — ищем в служебных частях, не в заголовках.
        var out: [MailMessage] = []
        for l in lines where l.hasPrefix("* ") && l.contains("FETCH") {
            let parts = l.components(separatedBy: "\n")
            guard parts.count >= 3 else { continue }
            let service = parts.first! + " " + parts.last!
            guard let r = service.range(of: "UID "), let uid = UInt32(service[r.upperBound...].prefix { $0.isNumber }) else { continue }
            let h = MailHeaders.parse(parts.dropFirst().dropLast().joined(separator: "\n"))
            out.append(MailMessage(uid: uid, from: h.from, subject: h.subject))
        }
        return out
    }

    func logout() async {
        _ = try? await command("LOGOUT")
        close()
    }

    // MARK: Протокол

    private func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Отправить команду, собрать ответ до строки с нашим тегом. Литералы {n} подклеиваются к строке.
    private func command(_ cmd: String) async throws -> (String, [String]) {
        tagN += 1
        let tag = "n\(tagN)"
        try await send(Data("\(tag) \(cmd)\r\n".utf8))
        var lines: [String] = []
        while true {
            let line = try await readLine()
            if line.hasPrefix(tag + " ") { return (String(line.dropFirst(tag.count + 1)), lines) }
            lines.append(line)
        }
    }

    private func send(_ data: Data) async throws {
        try await withTimeout(15) { done in
            self.conn.send(content: data, completion: .contentProcessed { e in
                done(e.map { .failure(IMAPError.connection($0.localizedDescription)) } ?? .success(()))
            })
        }
    }

    /// Строка ответа. Если строка заканчивается литералом {n}, следующие n байт идут в неё же.
    private func readLine() async throws -> String {
        var line = try await rawLine()
        while let m = line.range(of: #"\{(\d+)\}$"#, options: .regularExpression) {
            let n = Int(line[m].dropFirst().dropLast()) ?? 0
            let lit = try await readBytes(n)
            line = String(line[..<m.lowerBound]) + "\n" + String(decoding: lit, as: UTF8.self) + "\n" + (try await rawLine())
        }
        return line
    }

    private func rawLine() async throws -> String {
        while true {
            if let r = buffer.range(of: Data("\r\n".utf8)) {
                let d = buffer.subdata(in: buffer.startIndex..<r.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                return String(decoding: d, as: UTF8.self)
            }
            try await fill()
        }
    }

    private func readBytes(_ n: Int) async throws -> Data {
        while buffer.count < n { try await fill() }
        let d = buffer.prefix(n)
        buffer.removeFirst(n)
        return Data(d)
    }

    private func fill() async throws {
        let chunk: Data = try await withTimeout(20) { done in
            self.conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error { done(.failure(IMAPError.connection(error.localizedDescription))) }
                else if let data, !data.isEmpty { done(.success(data)) }
                else if isComplete { done(.failure(IMAPError.connection(""))) }
                else { done(.success(Data())) }
            }
        }
        buffer.append(chunk)
    }

    /// Колбэк → async с таймаутом; результат принимается один раз.
    private func withTimeout<T>(_ seconds: Double, _ body: @escaping (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            let lock = NSLock()
            var finished = false
            let finish: (Result<T, Error>) -> Void = { r in
                lock.lock(); defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                c.resume(with: r)
            }
            queue.asyncAfter(deadline: .now() + seconds) { finish(.failure(IMAPError.timeout)) }
            body(finish)
        }
    }
}

// MARK: - Заголовки письма

enum MailHeaders {
    /// «From» и «Subject» из блока заголовков (с переносами строк и кодировками =?utf-8?B?…?=).
    static func parse(_ block: String) -> (from: String, subject: String) {
        var unfolded: [String] = []
        for raw in block.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            if let f = raw.first, f == " " || f == "\t", !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + raw.trimmed
            } else if !raw.isEmpty {
                unfolded.append(raw)
            }
        }
        var from = "", subject = ""
        for l in unfolded {
            let lower = l.lowercased()
            if lower.hasPrefix("from:") { from = decodeWords(String(l.dropFirst(5)).trimmed) }
            if lower.hasPrefix("subject:") { subject = decodeWords(String(l.dropFirst(8)).trimmed) }
        }
        return (displayName(from), subject.isEmpty ? tr("(без темы)", "(no subject)") : subject)
    }

    /// `"Иван Петров" <ivan@x.ru>` → `Иван Петров`; без имени — адрес.
    static func displayName(_ from: String) -> String {
        if let lt = from.firstIndex(of: "<") {
            let name = String(from[..<lt]).trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !name.isEmpty { return name }
            return String(from[from.index(after: lt)...].prefix { $0 != ">" })
        }
        return from
    }

    /// RFC 2047: =?charset?B|Q?текст?= (UTF-8, KOI8-R, Windows-1251 и др.).
    static func decodeWords(_ s: String) -> String {
        let pattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        var prevWasWord = false
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let between = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            // пробелы между соседними закодированными словами не печатаются
            if !(prevWasWord && between.trimmingCharacters(in: .whitespaces).isEmpty) { out += between }
            let charset = ns.substring(with: m.range(at: 1))
            let mode = ns.substring(with: m.range(at: 2)).uppercased()
            let text = ns.substring(with: m.range(at: 3))
            var bytes: Data?
            if mode == "B" {
                var t = text
                while t.count % 4 != 0 { t += "=" }
                bytes = Data(base64Encoded: t)
            } else {
                bytes = qDecode(text)
            }
            let enc = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            let nsEnc = enc == kCFStringEncodingInvalidId ? String.Encoding.utf8.rawValue : CFStringConvertEncodingToNSStringEncoding(enc)
            if let b = bytes, let str = String(data: b, encoding: String.Encoding(rawValue: nsEnc)) {
                out += str
            } else {
                out += ns.substring(with: m.range)
            }
            last = m.range.location + m.range.length
            prevWasWord = true
        }
        out += ns.substring(from: last)
        return out
    }

    private static func qDecode(_ s: String) -> Data {
        var d = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "_" { d.append(0x20); i = s.index(after: i) }
            else if ch == "=", let j = s.index(i, offsetBy: 3, limitedBy: s.endIndex), let b = UInt8(s[s.index(after: i)..<j], radix: 16) {
                d.append(b); i = j
            } else {
                d.append(contentsOf: Array(String(ch).utf8)); i = s.index(after: i)
            }
        }
        return d
    }
}

// MARK: - Сервис

/// Проверяет ящики раз в минуту и сообщает о новых письмах. Старые письма при первом подключении
/// не показываются — только то, что пришло после.
// MARK: - Почта macOS

/// Письма из приложения «Почта»: ящики, добавленные в Учётных записях интернета (Google, Яндекс, iCloud…).
/// Паролей Kladovka не видит — «Почта» сама входит в ящик, мы берём у неё только «от кого» и тему.
/// Через AppleScript: macOS один раз спросит, можно ли Kladovka управлять «Почтой».
enum AppleMail {
    static let bundleID = "com.apple.mail"

    struct Inbox: Sendable {
        var account: MailAccount
        var mailbox: String
        var unreadIDs: [Int]
    }

    enum Failure: Error, Sendable {
        case denied, closed
        case failed(String)

        var text: String {
            switch self {
            case .closed: return tr("«Почта» закрыта. Новые письма появятся, когда она откроется.", "Mail is closed. New emails will appear once it is open.")
            case .denied: return tr("нет разрешения управлять «Почтой» — включи Кладовку в Настройках → Конфиденциальность → Автоматизация",
                                    "no permission to control Mail — allow Kladovka in Settings → Privacy → Automation")
            case .failed(let s): return s
            }
        }
    }

    // Разделители полей и строк: в теме письма может оказаться что угодно, кроме управляющих символов.
    private static let fs: Character = "\u{1F}", rs: Character = "\u{1E}"

    private static let listScript = """
    set FS to character id 31
    set RS to character id 30
    set out to ""
    tell application "Mail"
        repeat with a in (every account)
            try
                if enabled of a then
                    set mbName to ""
                    repeat with nm in {"INBOX", "Inbox", "Входящие"}
                        try
                            get name of mailbox (contents of nm) of a
                            set mbName to contents of nm
                            exit repeat
                        end try
                    end repeat
                    if mbName is not "" then
                        set srv to ""
                        try
                            set srv to server name of a
                        end try
                        set addr to ""
                        try
                            set addr to item 1 of (email addresses of a)
                        end try
                        set ids to id of (messages of mailbox mbName of a whose read status is false)
                        set AppleScript's text item delimiters to ","
                        set idText to ids as text
                        set AppleScript's text item delimiters to ""
                        set out to out & (id of a) & FS & (name of a) & FS & srv & FS & addr & FS & mbName & FS & idText & RS
                    end if
                end if
            end try
        end repeat
    end tell
    return out
    """

    private static let messagesScript = """
    on run argv
        set FS to character id 31
        set RS to character id 30
        set out to ""
        tell application "Mail"
            set mb to mailbox (item 2 of argv) of account id (item 1 of argv)
            repeat with i from 3 to count of argv
                try
                    set m to first message of mb whose id is ((item i of argv) as integer)
                    set out to out & (id of m) & FS & (sender of m) & FS & (subject of m) & FS & (message id of m) & RS
                end try
            end repeat
        end tell
        return out
    end run
    """

    static var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    /// Запустить «Почту» скрытой, без окна и фокуса.
    static func launchHidden() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = false
        c.hides = true
        c.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: c)
    }

    static func openApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { NSWorkspace.shared.open(url) }
    }

    static func openAutomationPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    /// Ящики «Почты» и номера непрочитанных писем во «Входящих». Только когда «Почта» уже запущена:
    /// AppleScript сам открыл бы её на весь экран.
    static func inboxes() -> Result<[Inbox], Failure> {
        let (code, out) = Shell.run("/usr/bin/osascript", ["-e", listScript])
        if code != 0 {
            return .failure(out.contains("-1743") || out.contains("-1744") ? .denied : .failed(out.trimmed))
        }
        return .success(parseInboxes(out))
    }

    static func parseInboxes(_ out: String) -> [Inbox] {
        out.trimmed.split(separator: rs).compactMap { rec in
            let f = rec.split(separator: fs, omittingEmptySubsequences: false).map { String($0).trimmed }
            guard f.count == 6 else { return nil }
            let (id, name, server, addr) = (f[0], f[1], f[2], f[3])
            let s = (server + " " + addr).lowercased()
            let provider: MailAccount.Provider =
                s.contains("gmail") || s.contains("google") ? .gmail :
                s.contains("yandex") || s.contains("ya.ru") ? .yandex :
                ["mail.ru", "bk.ru", "inbox.ru", "list.ru"].contains(where: s.contains) ? .mailru : .custom
            let account = MailAccount(id: UUID(uuidString: id) ?? stableID(id + name), provider: provider,
                                      email: addr.isEmpty ? name : addr, host: provider == .custom ? name : server)
            let ids = f[5].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return Inbox(account: account, mailbox: f[4], unreadIDs: ids)
        }
    }

    /// Отправитель и тема писем с номерами `ids`.
    static func messages(_ box: Inbox, ids: [Int]) -> [MailMessage] {
        guard !ids.isEmpty else { return [] }
        let (code, out) = Shell.run("/usr/bin/osascript", ["-e", messagesScript, box.account.id.uuidString, box.mailbox] + ids.map(String.init))
        guard code == 0 else { return [] }
        return parseMessages(out)
    }

    static func parseMessages(_ out: String) -> [MailMessage] {
        out.trimmed.split(separator: rs).compactMap { rec in
            let f = rec.split(separator: fs, omittingEmptySubsequences: false)
                .map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmed }   // тема в одну строку
            guard f.count == 4, let id = Int(f[0]) else { return nil }
            let mid = f[3].trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            let link = mid.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: ".-_@$")))
                .flatMap { URL(string: "message://%3C\($0)%3E") }
            return MailMessage(uid: UInt32(clamping: id), from: MailHeaders.displayName(f[1]),
                               subject: f[2].isEmpty ? tr("(без темы)", "(no subject)") : f[2], link: link)
        }
    }

    private static func stableID(_ s: String) -> UUID {
        var b = Array(Insecure.MD5.hash(data: Data(s.utf8)))
        b[6] = (b[6] & 0x0F) | 0x30; b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

@MainActor
final class MailService: ObservableObject {
    typealias Mark = (validity: UInt32, lastUID: UInt32)

    struct MailboxSnapshot {
        var validity: UInt32
        var uids: [UInt32]
        var messages: [MailMessage] = []
    }

    struct Operations {
        var mailbox: (MailAccount, String, Mark?) async throws -> MailboxSnapshot = { account, password, mark in
            let client = IMAPClient(host: account.host, port: account.port)
            defer { client.close() }
            try await client.connect()
            try await client.login(account.email, password)
            let unseen = try await client.unseen()
            let newUIDs = mark.flatMap { $0.validity == unseen.validity ? $0.lastUID : nil }
                .map { last in unseen.uids.filter { $0 > last } } ?? []
            let messages = try await client.headers(Array(newUIDs.suffix(10)))
            await client.logout()
            return MailboxSnapshot(validity: unseen.validity, uids: unseen.uids, messages: messages)
        }
        var password: (String) -> String? = { MailKeychain.password($0) }
        var savePassword: (String, String) -> Bool = { MailKeychain.save($0, $1) }
        var removePassword: (String) -> Void = { MailKeychain.remove($0) }
        var appleRunning: () -> Bool = { AppleMail.isRunning }
        var launchApple: () -> Void = { AppleMail.launchHidden() }
        var appleInboxes: () async -> Result<[AppleMail.Inbox], AppleMail.Failure> = { await Shell.background { AppleMail.inboxes() } }
    }

    struct Status: Equatable {
        var unread: Int?
        var error: String?
        var checked: Date?
    }

    @Published private(set) var accounts: [MailAccount] = []
    @Published private(set) var status: [UUID: Status] = [:]
    /// Ящики из «Почты» macOS (без паролей) и что с ними не так.
    @Published private(set) var appleAccounts: [MailAccount] = []
    @Published private(set) var appleError: AppleMail.Failure?

    var allAccounts: [MailAccount] { accounts + appleAccounts }

    /// Новые письма: ящик → письма (свежие сверху).
    var onNewMail: (@MainActor ([(MailAccount, [MailMessage])]) -> Void)?

    private var timer: Timer?
    private var checking = false
    private var accountRevision = 0
    /// Сами открываем «Почту» не больше раза за сеанс: закрыл её человек — значит, так и надо.
    private var mayLaunchApple = true
    private let defaults: UserDefaults
    private let operations: Operations

    var totalUnread: Int { status.values.compactMap(\.unread).reduce(0, +) }
    /// nil — хотя бы один ящик не проверяли после этого письма: число могло устареть.
    func unread(since date: Date?) -> Int? {
        let counts = allAccounts.map { account in status[account.id].flatMap { $0.error == nil && ($0.checked ?? .distantPast) >= date ?? .distantPast ? $0.unread : nil } }
        return counts.isEmpty || counts.contains(nil) ? nil : counts.compactMap { $0 }.reduce(0, +)
    }
    var mainAccount: MailAccount? { allAccounts.first { (status[$0.id]?.unread ?? 0) > 0 } ?? allAccounts.first }

    /// Открыта ли «Почта» macOS. Меняется сразу, а не на следующей проверке.
    @Published private(set) var appleIsRunning = false
    private var appObservers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard, automaticallyStart: Bool = true, operations: Operations? = nil) {
        self.defaults = defaults
        self.operations = operations ?? Operations()
        accounts = Self.loadAccounts(defaults: defaults)
        appleIsRunning = self.operations.appleRunning()
        guard automaticallyStart else { return }
        for (name, opened) in [(NSWorkspace.didLaunchApplicationNotification, true), (NSWorkspace.didTerminateApplicationNotification, false)] {
            appObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == AppleMail.bundleID else { return }
                Task { @MainActor in
                    self?.appleIsRunning = opened
                    guard opened else { return }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)   // «Почта» ещё загружает ящики
                    await self?.checkAll()
                }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkAll() }
        }
        Task { await checkAll() }
    }

    // MARK: Ящики

    /// Проверить вход и добавить ящик. Возвращает текст ошибки или nil.
    func add(_ account: MailAccount, password: String) async -> String? {
        let pass = account.passwordForLogin(password)
        do {
            let u = try await operations.mailbox(account, pass, nil)
            guard operations.savePassword(account.email, pass) else { return tr("не удалось сохранить пароль в Связку ключей", "couldn't save the password to Keychain") }
            // Re-adding a mailbox creates a new UUID. Retiring the previous
            // status and UID mark prevents a permanently duplicated unread badge.
            for old in accounts where old.email.lowercased() == account.email.lowercased() {
                status[old.id] = nil
                defaults.removeObject(forKey: markKey(old))
            }
            accountRevision += 1
            accounts.removeAll { $0.email.lowercased() == account.email.lowercased() }
            accounts.append(account)
            saveAccounts()
            // всё, что уже лежит в ящике, считаем «старым» — уведомлять только о новом
            setMark(account, validity: u.validity, lastUID: u.uids.max() ?? 0)
            status[account.id] = Status(unread: u.uids.count, error: nil, checked: Date())
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func remove(_ account: MailAccount) {
        guard accounts.contains(where: { $0.id == account.id }) else { return }
        accountRevision += 1
        accounts.removeAll { $0.id == account.id }
        status[account.id] = nil
        operations.removePassword(account.email)
        defaults.removeObject(forKey: markKey(account))
        saveAccounts()
    }

    func isFromMailApp(_ account: MailAccount) -> Bool { appleAccounts.contains { $0.id == account.id } }

    func canOpen(_ account: MailAccount) -> Bool { isFromMailApp(account) || account.webURL != nil }

    func open(_ account: MailAccount) {
        if isFromMailApp(account) { AppleMail.openApp() } else if let u = account.webURL { NSWorkspace.shared.open(u) }
    }

    // MARK: Проверка

    /// Кнопка «Проверить»: человек ждёт письма сейчас, поэтому «Почту» можно открыть ещё раз.
    func checkNow() async {
        mayLaunchApple = true
        await checkAll()
    }

    func checkAll() async {
        guard defaults.bool(forKey: Prefs.mailEnabled), !checking else { return }
        checking = true
        defer { checking = false }
        let revision = accountRevision
        var fresh: [(MailAccount, [MailMessage])] = []
        for a in accounts {
            guard let pass = operations.password(a.email) else {
                status[a.id] = Status(unread: nil, error: tr("нет пароля — добавь ящик заново", "no password — add the mailbox again"), checked: Date())
                continue
            }
            do {
                let mark = mark(a)
                let u = try await operations.mailbox(a, pass, mark)
                guard isCurrentCheck(revision) else { return }
                // UIDVALIDITY сменился — ящик пересоздан, старые номера недействительны: начинаем заново без уведомлений
                let isNewBox = mark == nil || mark!.validity != u.validity
                setMark(a, validity: u.validity, lastUID: max(u.uids.max() ?? 0, isNewBox ? 0 : mark!.lastUID))
                status[a.id] = Status(unread: u.uids.count, error: nil, checked: Date())
                if !u.messages.isEmpty { fresh.append((a, u.messages.sorted { $0.uid > $1.uid })) }
            } catch {
                guard isCurrentCheck(revision) else { return }
                // Адрес в журнал не пишем: его присылают разработчику целиком. И одну ошибку — один раз.
                if status[a.id]?.error != error.localizedDescription { Log.write("Почта \(a.host): \(error.localizedDescription)") }
                status[a.id] = Status(unread: status[a.id]?.unread, error: error.localizedDescription, checked: Date())
            }
        }
        fresh += await checkMailApp()
        guard isCurrentCheck(revision) else { return }
        if !fresh.isEmpty, defaults.bool(forKey: Prefs.mailNotify) { onNewMail?(fresh) }
    }

    private func isCurrentCheck(_ revision: Int) -> Bool {
        accountRevision == revision && defaults.bool(forKey: Prefs.mailEnabled)
    }

    /// «Почта» macOS: непрочитанные во «Входящих» и новые письма с прошлой проверки.
    private func checkMailApp() async -> [(MailAccount, [MailMessage])] {
        guard defaults.bool(forKey: Prefs.mailFromApple) else {
            for a in appleAccounts { status[a.id] = nil }
            appleAccounts = []
            appleError = nil
            return []
        }
        let launch = mayLaunchApple && defaults.bool(forKey: Prefs.mailLaunchApple)
        mayLaunchApple = false
        let running = operations.appleRunning()
        if appleIsRunning != running { appleIsRunning = running }
        guard running else {
            appleError = .closed
            if launch { operations.launchApple() }   // письма будут на следующей проверке
            return []
        }
        let result = await operations.appleInboxes()
        guard defaults.bool(forKey: Prefs.mailEnabled), defaults.bool(forKey: Prefs.mailFromApple) else { return [] }
        switch result {
        case .failure(let f):
            if case .failed(let s) = f, appleError?.text != s { Log.write("Почта macOS: \(s)") }
            appleError = f
            return []
        case .success(let boxes):
            appleError = nil
            for a in appleAccounts where !boxes.contains(where: { $0.account.id == a.id }) { status[a.id] = nil }
            appleAccounts = boxes.map(\.account)
            var fresh: [(MailAccount, [MailMessage])] = []
            for b in boxes {
                status[b.account.id] = Status(unread: b.unreadIDs.count, error: nil, checked: Date())
                // номера писем в «Почте» только растут; первая проверка — всё старое, без уведомлений
                let key = "mailMarkApple.\(b.account.id.uuidString)"
                let last = defaults.object(forKey: key) as? Int
                defaults.set(max(b.unreadIDs.max() ?? 0, last ?? 0), forKey: key)
                guard let last else { continue }
                let newIDs = Array(b.unreadIDs.filter { $0 > last }.sorted().suffix(10))
                guard !newIDs.isEmpty else { continue }
                let msgs = await Shell.background { AppleMail.messages(b, ids: newIDs) }
                guard defaults.bool(forKey: Prefs.mailEnabled), defaults.bool(forKey: Prefs.mailFromApple) else { return [] }
                if !msgs.isEmpty { fresh.append((b.account, msgs.sorted { $0.uid > $1.uid })) }
            }
            // уведомления из кэша macOS важнее: тогда письма из «Почты» не дублируем
            return MailNotificationCache.working ? [] : fresh
        }
    }

    // MARK: Хранение

    private static func loadAccounts(defaults: UserDefaults) -> [MailAccount] {
        guard let d = defaults.data(forKey: Prefs.mailAccounts),
              let list = try? JSONDecoder().decode([MailAccount].self, from: d) else { return [] }
        return list
    }

    private func saveAccounts() {
        if let d = try? JSONEncoder().encode(accounts) { defaults.set(d, forKey: Prefs.mailAccounts) }
    }

    private func markKey(_ a: MailAccount) -> String { "mailMark.\(a.id.uuidString)" }

    private func mark(_ a: MailAccount) -> Mark? {
        guard let v = defaults.array(forKey: markKey(a)) as? [NSNumber], v.count == 2 else { return nil }
        return (v[0].uint32Value, v[1].uint32Value)
    }

    private func setMark(_ a: MailAccount, validity: UInt32, lastUID: UInt32) {
        defaults.set([NSNumber(value: validity), NSNumber(value: lastUID)], forKey: markKey(a))
    }
}
