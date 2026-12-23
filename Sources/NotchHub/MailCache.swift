import AppKit
import SQLite3

// MARK: - Кэш уведомлений macOS

/// Письма «Почты» из кэша уведомлений macOS. База уведомлений лежит в защищённой папке,
/// поэтому нужен доступ «Полный доступ к диску». Саму базу не трогаем: читаем её копию.
enum NotificationCache {
    struct Entry: Equatable {
        let recID: Int64
        let title: String      // отправитель
        let subtitle: String   // тема
        let body: String
    }

    enum Failure: Error {
        case notFound
        case denied
        case failed(String)
    }

    /// Где лежит база уведомлений: папка группы usernoted или DARWIN_USER_DIR (зависит от версии macOS).
    static func databaseURL() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = [home.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")]
        var buf = [CChar](repeating: 0, count: 1024)
        // _CS_DARWIN_USER_DIR = 65537: папка пользователя в /var/folders
        if confstr(65537, &buf, buf.count) > 0 {
            candidates.append(URL(fileURLWithPath: String(cString: buf)).appendingPathComponent("com.apple.notificationcenter/db2/db"))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
    }

    /// Письма «Почты» с номером записи больше `after` (по возрастанию) и номер самой свежей записи.
    static func mail(in db: URL, after: Int64?) throws -> (last: Int64, entries: [Entry]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NotchHub-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("db")
        do {
            try FileManager.default.copyItem(at: db, to: copy)
            for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: db.path + suffix) {
                try FileManager.default.copyItem(atPath: db.path + suffix, toPath: copy.path + suffix)
            }
        } catch {
            // нет доступа — файл есть, но читать его нельзя (код ошибки у Foundation бывает разный)
            if FileManager.default.fileExists(atPath: db.path), !FileManager.default.isReadableFile(atPath: db.path) { throw Failure.denied }
            throw classify(error)
        }

        var handle: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            throw Failure.failed(tr("не открывается база уведомлений", "can't open the notification database"))
        }
        defer { sqlite3_close(handle) }

        let from = "FROM record r JOIN app a ON a.app_id = r.app_id WHERE a.identifier = 'com.apple.mail'"
        let latest = try rows(handle, "SELECT r.rec_id, r.data \(from) ORDER BY r.rec_id DESC LIMIT 1", bind: nil)
        let last = latest.first?.0 ?? 0
        let fresh = try rows(handle, "SELECT r.rec_id, r.data \(from) AND r.rec_id > ? ORDER BY r.rec_id ASC", bind: after ?? 0)
        let entries = fresh.compactMap { entry($0.0, $0.1) }
        return (last, entries)
    }

    /// Данные записи — бинарный plist: заголовок лежит в `req` (titl, subt, body).
    static func entry(_ id: Int64, _ data: Data?) -> Entry? {
        guard let data, let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let req = obj["req"] as? [String: Any] ?? obj
        func text(_ key: String) -> String { (req[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let title = text("titl"), subtitle = text("subt"), body = text("body")
        guard !(title.isEmpty && subtitle.isEmpty && body.isEmpty) else { return nil }
        return Entry(recID: id, title: title, subtitle: subtitle, body: body)
    }

    private static func rows(_ h: OpaquePointer, _ sql: String, bind: Int64?) throws -> [(Int64, Data?)] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &st, nil) == SQLITE_OK, let st else {
            throw Failure.failed(tr("формат базы уведомлений изменился", "the notification database format has changed"))
        }
        defer { sqlite3_finalize(st) }
        if let bind { sqlite3_bind_int64(st, 1, bind) }
        var out: [(Int64, Data?)] = []
        while sqlite3_step(st) == SQLITE_ROW {
            var data: Data?
            if sqlite3_column_type(st, 1) == SQLITE_BLOB, let p = sqlite3_column_blob(st, 1) {
                data = Data(bytes: p, count: Int(sqlite3_column_bytes(st, 1)))
            }
            out.append((sqlite3_column_int64(st, 0), data))
        }
        return out
    }

    private static func classify(_ error: Error) -> Failure {
        let e = error as NSError
        // причина бывает во вложенной ошибке: «Operation not permitted» (EPERM) от системы
        let causes = [e] + [e.userInfo[NSUnderlyingErrorKey] as? NSError].compactMap { $0 }
        let denied = causes.contains {
            $0.code == NSFileReadNoPermissionError || ($0.domain == NSPOSIXErrorDomain && ($0.code == Int(EPERM) || $0.code == Int(EACCES)))
        }
        if denied { return .denied }
        if e.code == NSFileReadNoSuchFileError { return .notFound }
        return .failed(e.localizedDescription)
    }

    static func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

/// Раз в 15 секунд смотрит кэш уведомлений и отдаёт новые письма «Почты».
/// Первая удачная проверка только запоминает место в кэше — старые письма не показываем.
@MainActor
final class MailNotificationCache: ObservableObject {
    enum Access: Equatable {
        case unknown, ok, denied
        case error(String)
    }

    @Published private(set) var access: Access = .unknown

    /// Пока кэш читается, уведомления идут отсюда, а не из опроса «Почты» (иначе будут дубли).
    static var working = false

    var onMail: (@MainActor ([NotificationCache.Entry]) -> Void)?

    private static let lastKey = "mailCacheLastRec"
    private var timer: Timer?
    private var busy = false

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        check()
    }

    func check() {
        guard Prefs.bool(Prefs.mailFromCache) else {
            Self.working = false
            access = .unknown
            return
        }
        guard !busy else { return }
        busy = true
        let since = UserDefaults.standard.object(forKey: Self.lastKey) as? Int64
        Task {
            let outcome = await Shell.background { () -> Result<(Int64, [NotificationCache.Entry]), NotificationCache.Failure> in
                do {
                    let r = try NotificationCache.mail(in: NotificationCache.databaseURL(), after: since)
                    return .success((r.last, r.entries))
                } catch let f as NotificationCache.Failure {
                    return .failure(f)
                } catch {
                    return .failure(.failed(error.localizedDescription))
                }
            }
            busy = false
            switch outcome {
            case .success(let (last, entries)):
                Self.working = true
                access = .ok
                UserDefaults.standard.set(last, forKey: Self.lastKey)
                if since != nil, !entries.isEmpty { onMail?(entries) }
            case .failure(.denied):
                Self.working = false
                access = .denied
            case .failure(.notFound):
                Self.working = false
                access = .error(tr("база уведомлений не найдена", "notification database not found"))
                Log.write("Кэш уведомлений: база не найдена")
            case .failure(.failed(let s)):
                Self.working = false
                access = .error(s)
                Log.write("Кэш уведомлений: \(s)")
            }
        }
    }
}
