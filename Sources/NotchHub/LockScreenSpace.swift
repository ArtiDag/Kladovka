import AppKit

/// A window level alone cannot cross loginwindow's shielding Space.
/// SkyLight call sequence adapted from Lakr233/SkyLightWindow (MIT).
/// See Resources/ThirdPartyNotices.txt. Resolve every symbol before making any call.
@MainActor
final class LockScreenSpace {
    struct API {
        var connection: () -> Int32
        var create: (Int32) -> UInt64
        var level: (Int32, UInt64, Int32) -> Int32
        var show: (Int32, UInt64) -> Void
        var adopt: (Int32, UInt64, Int) -> Void
        var hide: (Int32, UInt64) -> Void
        var destroy: (Int32, UInt64) -> Void

        // Keep the framework loaded for the lifetime of the process/function pointers.
        private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)

        static func load() -> Self? {
            guard let handle,
                  let connection = dlsym(handle, "SLSMainConnectionID"),
                  let create = dlsym(handle, "SLSSpaceCreate"),
                  let level = dlsym(handle, "SLSSpaceSetAbsoluteLevel"),
                  let show = dlsym(handle, "SLSShowSpaces"),
                  let adopt = dlsym(handle, "SLSSpaceAddWindowsAndRemoveFromSpaces"),
                  let hide = dlsym(handle, "SLSHideSpaces"),
                  let destroy = dlsym(handle, "SLSSpaceDestroy") else { return nil }
            let connectionFn = unsafeBitCast(connection, to: (@convention(c) () -> Int32).self)
            let createFn = unsafeBitCast(create, to: (@convention(c) (Int32, Int32, Int32) -> UInt64).self)
            let levelFn = unsafeBitCast(level, to: (@convention(c) (Int32, UInt64, Int32) -> Int32).self)
            // These calls have no reliable result value. In particular on macOS 27,
            // reading their return register as CGError produces arbitrary nonzero values.
            let showFn = unsafeBitCast(show, to: (@convention(c) (Int32, CFArray) -> Void).self)
            let adoptFn = unsafeBitCast(adopt, to: (@convention(c) (Int32, UInt64, CFArray, Int32) -> Void).self)
            let hideFn = unsafeBitCast(hide, to: (@convention(c) (Int32, CFArray) -> Void).self)
            let destroyFn = unsafeBitCast(destroy, to: (@convention(c) (Int32, UInt64) -> Void).self)
            return Self(connection: connectionFn, create: { createFn($0, 1, 0) }, level: levelFn,
                        show: { showFn($0, [NSNumber(value: $1)] as CFArray) },
                        adopt: { adoptFn($0, $1, [NSNumber(value: $2)] as CFArray, 7) },
                        hide: { hideFn($0, [NSNumber(value: $1)] as CFArray) }, destroy: destroyFn)
        }
    }

    private let api: API?
    private var owned: (connection: Int32, space: UInt64)?
    private var adoptedWindow: Int?
    private(set) var lastError: String?
    var isAvailable: Bool { api != nil }

    init(api: API? = API.load()) { self.api = api }

    @discardableResult
    func present(windowNumber: Int, force: Bool = false) -> Bool {
        guard let api else { lastError = "SkyLight symbols unavailable"; return false }
        guard windowNumber > 0 else { lastError = "No WindowServer window number"; return false }
        // A normal model/timer refresh is not a Space transition. Re-showing and
        // re-adopting an already visible window makes loginwindow recomposite it.
        if owned != nil, adoptedWindow == windowNumber, !force {
            lastError = nil
            return true
        }
        if owned == nil {
            let connection = api.connection()
            guard connection != 0 else { lastError = "No WindowServer connection"; return false }
            let space = api.create(connection)
            guard space != 0 else { lastError = "SLSSpaceCreate failed"; return false }
            let result = api.level(connection, space, 400)
            guard result == 0 else {
                api.destroy(connection, space)
                lastError = "SLSSpaceSetAbsoluteLevel: \(result)"
                return false
            }
            owned = (connection, space)
        }
        guard let owned else { return false }
        // Both are necessary again after locking/waking; re-adoption alone leaves a hidden Space.
        api.show(owned.connection, owned.space)
        api.adopt(owned.connection, owned.space, windowNumber)
        adoptedWindow = windowNumber
        lastError = nil
        return true
    }

    func hide() {
        guard let api, let owned else { return }
        api.hide(owned.connection, owned.space)
        api.destroy(owned.connection, owned.space)
        self.owned = nil
        adoptedWindow = nil
    }
}
