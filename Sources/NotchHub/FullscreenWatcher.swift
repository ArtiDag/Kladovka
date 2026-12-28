import AppKit

/// Открыта ли на экране с чёлкой программа во весь экран: игра, фильм, показ, любое окно по зелёной кнопке.
/// Развёрнутое на весь стол окно не считается: строка меню над ним остаётся.
enum FullscreenCheck {
    struct Window: Equatable {
        let pid: pid_t
        let frame: CGRect      // координаты CoreGraphics: ноль сверху слева
        let layer: Int
        var alpha: Double = 1
    }

    @MainActor static func isCovered(_ screen: NSScreen) -> Bool {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return false }
        if onFullscreenSpace(display: id) { return true }
        let own = ProcessInfo.processInfo.processIdentifier
        let regular = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        return covers(windows().filter { $0.pid != own && regular.contains($0.pid) }, display: CGDisplayBounds(id))
    }

    /// Игры без отдельного стола кладут одно окно поверх всего экрана, вместе со строкой меню.
    static func covers(_ windows: [Window], display: CGRect) -> Bool {
        windows.contains { $0.layer >= 0 && $0.alpha > 0.9 && $0.frame.insetBy(dx: -1, dy: -1).contains(display) }
    }

    /// Ответ macOS о столах каждого экрана. Вид 4 — стол полноэкранной программы (и двух рядом).
    static func isFullscreen(spaces: [[String: Any]], display: String) -> Bool {
        // Общие для всех экранов столы macOS отдаёт одной записью «Main».
        let entry = spaces.first { $0["Display Identifier"] as? String == display } ?? spaces.first { $0["Display Identifier"] as? String == "Main" }
        return ((entry?["Current Space"] as? [String: Any])?["type"] as? NSNumber)?.intValue == 4
    }

    /// Передняя программа — игра: в ней сочетания клавиш принадлежат ей.
    @MainActor static var gameInFront: Bool {
        let info = NSWorkspace.shared.frontmostApplication?.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary }
        return isGame(category: info?["LSApplicationCategoryType"] as? String)
    }
    static func isGame(category: String?) -> Bool { category?.lowercased().hasSuffix("games") ?? false }

    private static func windows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(pid: pid, frame: frame, layer: w[kCGWindowLayer as String] as? Int ?? 0, alpha: w[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let spacesCall: (ConnectionFn, SpacesFn)? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(h, "SLSMainConnectionID"), let spaces = dlsym(h, "SLSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: ConnectionFn.self), unsafeBitCast(spaces, to: SpacesFn.self))
    }()

    private static func onFullscreenSpace(display: CGDirectDisplayID) -> Bool {
        guard let (connection, copy) = spacesCall, let list = copy(connection())?.takeRetainedValue() as? [[String: Any]],
              let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return false }
        return isFullscreen(spaces: list, display: CFUUIDCreateString(nil, uuid) as String)
    }
}
