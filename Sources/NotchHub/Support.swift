import AppKit
import SwiftUI

// MARK: - Настройки (ключи UserDefaults)

enum Prefs {
    static let expandOnHover = "expandOnHover"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let notifySound = "notifySound"
    static let musicPeek = "musicPeek"
    static let musicSource = "musicSource"
    static let mediaKeys = "mediaKeysFallback"
    static let calendarEnabled = "calendarEnabled"
    static let systemRecording = "systemRecording"
    static let airpodsEnabled = "airpodsEnabled"
    static let downloadsEnabled = "downloadsEnabled"
    static let shelfItems = "shelfItems"
    static let screenshotsOnShelf = "screenshotsOnShelf"
    static let screenshotsCopied = "screenshotsCopied"
    static var watchesScreenshots: Bool { bool(screenshotsOnShelf) || bool(screenshotsCopied) }
    static let panelOpacity = "panelOpacity"
    static let language = "language"
    static let lastPlayer = "lastPlayer"
    static let monitorSortByCPU = "monitorSortByCPU"
    static let hiddenCalendars = "hiddenCalendars"
    static let mailEnabled = "mailEnabled"
    static let mailBadge = "mailBadge"   // dot / number / hidden
    static let mailNotify = "mailNotify"
    static let mailAccounts = "mailAccounts"
    static let mailFromApple = "mailFromApple"
    static let mailFromCache = "mailFromCache"
    static let converterWheel = "converterWheel"
    static let wheelKeysFormats = "wheelKeysFormats"
    static let wheelKeysTools = "wheelKeysTools"
    static let wheelKeysActions = "wheelKeysActions"
    static let wheelHints = "wheelHints"
    static let mailLaunchApple = "mailLaunchApple"
    static let hotkeyEnabled = "hotkeyEnabled"
    static let hotkeyMods = "hotkeyMods"     // NSEvent.ModifierFlags.deviceIndependentFlagsMask
    static let hotkeyCode = "hotkeyCode"     // виртуальный код клавиши
    static let hotkeyName = "hotkeyName"     // печатное представление, для настроек
    static let pomodoro = "pomodoro"
    static let stayAwakeAtLaunch = "stayAwakeAtLaunch"
    static let remindersEnabled = "remindersEnabled"
    static let batteryWarnings = "batteryWarnings"
    static let weatherEnabled = "weatherEnabled"
    static let weatherCity = "weatherCity"
    static let weatherTitle = "weatherTitle"   // «Казань · Татарстан, Россия» для показа
    static let weatherLat = "weatherLat"
    static let weatherLon = "weatherLon"
    static let atmosphere = "atmosphere"   // auto / rain / snow / leaves / petals / off
    static let quickHotkeyEnabled = "quickHotkeyEnabled"
    static let quickHotkeyMods = "quickHotkeyMods"
    static let quickHotkeyCode = "quickHotkeyCode"
    static let quickHotkeyName = "quickHotkeyName"
    // quickHotkey — заметки, toolsHotkey — калькулятор и переводчик
    static let toolsHotkeyEnabled = "toolsHotkeyEnabled"
    static let toolsHotkeyMods = "toolsHotkeyMods"
    static let toolsHotkeyCode = "toolsHotkeyCode"
    static let toolsHotkeyName = "toolsHotkeyName"
    static let lockScreenEnabled = "lockScreenEnabled"
    static let lockScreenPlayer = "lockScreenPlayer"
    static let lockScreenTimer = "lockScreenTimer"
    static let lockScreenAlerts = "lockScreenAlerts"
    static let lockScreenAlertText = "lockScreenAlertText"
    static let keepAlerts = "keepAlerts"
    static let checkUpdates = "checkUpdates"

    static func register() {
        UserDefaults.standard.register(defaults: [
            expandOnHover: true,
            showMenuBarIcon: true,
            notifySound: true,
            musicPeek: true,
            musicSource: MusicSource.automatic.rawValue,
            mediaKeys: false,
            calendarEnabled: true,
            systemRecording: true,
            airpodsEnabled: true,
            downloadsEnabled: true,
            screenshotsOnShelf: true,
            screenshotsCopied: true,
            panelOpacity: 1.0,
            mailEnabled: true,
            mailBadge: "dot",
            mailNotify: true,
            mailFromApple: true,
            mailFromCache: true,
            converterWheel: true,
            wheelKeysFormats: WheelKeys.shift.rawValue,
            wheelKeysTools: WheelKeys.shiftOption.rawValue,
            wheelKeysActions: WheelKeys.shiftCommand.rawValue,
            wheelHints: true,
            mailLaunchApple: true,
            hotkeyEnabled: true,
            hotkeyMods: 655_360,      // ⇧⌥ — NSEvent.ModifierFlags
            hotkeyCode: 40,           // K
            hotkeyName: "⇧⌥K",
            quickHotkeyEnabled: true,
            quickHotkeyMods: 655_360,
            quickHotkeyCode: 45,      // N
            quickHotkeyName: "⇧⌥N",
            toolsHotkeyEnabled: true,
            toolsHotkeyMods: 655_360,
            toolsHotkeyCode: 8,       // C
            toolsHotkeyName: "⇧⌥C",
            pomodoro: false,
            stayAwakeAtLaunch: false,
            remindersEnabled: false,
            batteryWarnings: true,
            weatherEnabled: false,
            weatherCity: "",
            weatherTitle: "",
            weatherLat: 0.0,
            weatherLon: 0.0,
            atmosphere: "auto",
            language: "auto",
            lockScreenEnabled: true,
            lockScreenPlayer: true,
            lockScreenTimer: true,
            lockScreenAlerts: true,
            lockScreenAlertText: true,
            keepAlerts: true,
            checkUpdates: true,
        ])
    }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
}

// MARK: - Язык интерфейса

/// Русский или английский. «Авто» — по языку системы: русский для ru/uk/be/kk, иначе английский.
enum Lang {
    static var locale: Locale { Locale(identifier: isRussian ? "ru_RU" : "en_US") }

    /// Keep the user's week and time-zone preferences when changing UI language.
    static var calendar: Calendar {
        var value = Calendar.current
        let firstWeekday = value.firstWeekday
        let minimumDays = value.minimumDaysInFirstWeek
        value.locale = locale
        value.firstWeekday = firstWeekday
        value.minimumDaysInFirstWeek = minimumDays
        return value
    }
    static let systemIsRussian: Bool = {
        let code = (Locale.preferredLanguages.first ?? "en").prefix(2).lowercased()
        return ["ru", "uk", "be", "kk"].contains(code)
    }()

    /// Переопределение для тестов: "ru" или "en"; nil — обычное поведение по настройкам.
    static var modeForTests: String?

    static var isRussian: Bool {
        if let mode = modeForTests { return mode == "ru" }
        switch UserDefaults.standard.string(forKey: Prefs.language) ?? "auto" {
        case "ru": return true
        case "en": return false
        default: return systemIsRussian
        }
    }
}

/// Строка на языке интерфейса.
func tr(_ ru: String, _ en: String) -> String { Lang.isRussian ? ru : en }

// MARK: - Shell

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String], mergeStderr: Bool = true,
                    start: (Process) throws -> Void = { try $0.run() }) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = mergeStderr ? out : FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        // ждём семафором, а не waitUntilExit: тот прокручивает цикл событий, и если Shell.run вызван
        // во время отрисовки SwiftUI, отрисовка начинается заново изнутри себя — NotchHub падал
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try start(p) } catch { return (-1, error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func runCancellable(_ path: String, _ args: [String]) async throws -> (Int32, String) {
        let process = CancellableProcess()
        return try await withTaskCancellationHandler {
            let result = run(path, args, start: process.start)
            try Task.checkCancellation()
            return result
        } onCancel: { process.cancel() }
    }

    static func background<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated) { work() }.value
    }
}

private final class CancellableProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    func start(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run()
        self.process = process
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Лог

/// Диагностика в ~/Library/Logs/Kladovka.log: сюда пишутся сбои, которые иначе видны только в Console.
/// Файл обрезается, когда переваливает за 512 КБ.
enum Log {
    /// Проверки запускают тот же код без приложения — их записи в журнал пользователя не попадают.
    static let file = Bundle.main.bundleIdentifier == "app.notchhub.NotchHub"
        ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Kladovka.log")
        : FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-checks.log")

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "\(stamp) \(message)\n".data(using: .utf8) else { return }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: file.path) { try Data().write(to: file) }
            if let old = try? Data(contentsOf: file), old.count > 512_000 {
                try old.suffix(256_000).write(to: file)
            }
            let h = try FileHandle(forWritingTo: file)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: data)
        } catch {
            NSLog("Kladovka log: %@", error.localizedDescription)
        }
    }
}

// MARK: - Форматирование

enum Fmt {
    // Форматтеры для обоих языков — язык можно сменить на ходу в настройках.
    private static func formatter(_ template: String, ru: Bool) -> DateFormatter {
        let df = DateFormatter()
        df.locale = Locale(identifier: ru ? "ru_RU" : "en_US")
        df.setLocalizedDateFormatFromTemplate(template)
        return df
    }
    private static let hm = (ru: formatter("Hm", ru: true), en: formatter("jm", ru: false))
    private static let weekday = (ru: formatter("EEE Hm", ru: true), en: formatter("EEE jm", ru: false))

    static func time(_ d: Date) -> String { (Lang.isRussian ? hm.ru : hm.en).string(from: d) }

    static func compactDuration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        let h = m / 60
        if h >= 24 { return tr("\(h / 24) д \(h % 24) ч", "\(h / 24) d \(h % 24) h") }
        if h > 0 { return tr("\(h) ч \(m % 60) мин", "\(h) h \(m % 60) min") }
        return tr("\(m) мин", "\(m) min")
    }

    /// «сброс в 15:40 · через 3 ч 3 мин» — и время, и сколько осталось.
    static func resetIn(_ d: Date?, now: Date) -> String {
        guard let d else { return "" }
        if d <= now { return tr("сбрасывается…", "resetting…") }
        let left = compactDuration(d.timeIntervalSince(now))
        return tr("сброс в \(time(d)) · через \(left)", "resets \(time(d)) · in \(left)")
    }

    /// «сброс: вс 13:00»; если до сброса меньше суток — как у сессии.
    static func resetWeek(_ d: Date?, now: Date) -> String {
        guard let d else { return "" }
        if d.timeIntervalSince(now) < 24 * 3600 { return resetIn(d, now: now) }
        return Lang.isRussian ? "сброс: " + weekday.ru.string(from: d).lowercased() : "resets " + weekday.en.string(from: d)
    }

    static func clock(_ s: Double) -> String {
        let t = max(0, Int((s.isFinite ? s : 0).rounded(.up)))
        if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) }
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    static func until(_ d: Date, now: Date) -> String {
        let s = d.timeIntervalSince(now)
        if s <= 0 { return tr("сейчас", "now") }
        if s < 60 { return tr("через минуту", "in a minute") }
        return tr("через ", "in ") + compactDuration(s)
    }
}

// MARK: - Цвета

enum Theme {
    static let spinner = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let music = Color(white: 0.92)   // если цвет обложки неизвестен
    static let bar = Color(red: 0.25, green: 0.52, blue: 0.96)
    static let green = Color(red: 0.35, green: 0.85, blue: 0.5)
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.2)
    static let red = Color(red: 1.0, green: 0.36, blue: 0.33)

    static func usage(_ percent: Double) -> Color {
        if percent < 80 { return bar }
        if percent < 95 { return orange }
        return red
    }
}

// MARK: - Замена @State

/// В SDK macOS 27 @State стал макросом, а его плагина нет в Command Line Tools,
/// поэтому без полного Xcode @State не собирается. Box + @StateObject работает везде.
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Картинки

extension NSImage {
    /// Иконка приложения как обычная sRGB-картинка заданного размера. Системные иконки бывают
    /// в расширенном цветовом пространстве — без этого они могут «выбеливать» всю отрисовку вокруг.
    func flattened(side: CGFloat) -> NSImage {
        let px = Int(side * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB) else { return self }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

// MARK: - Средний цвет картинки

extension NSImage {
    /// Яркий средний цвет — для подсветки под обложку.
    var accentColor: Color? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let c = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: Double(h), saturation: Double(min(1, s * 1.25 + 0.1)), brightness: Double(max(0.75, b)))
    }
}
