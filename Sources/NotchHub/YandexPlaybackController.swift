import AppKit
import ApplicationServices
import Darwin

enum YandexPlaybackAction: Sendable, Equatable {
    case play, pause, toggle, previous, next
    case seek(seconds: Double, duration: Double)
}

enum YandexPlaybackResult: Sendable, Equatable {
    case performed, unchanged, notReady, notCurrent, notAuthorized, cancelled, failed, unconfirmed
    var succeeded: Bool { self == .performed || self == .unchanged }
    var canRetry: Bool { self == .notReady }
}

enum YandexPlaybackResolution<Node> {
    case press(Node)
    case setValue(Node, Double)
    case unchanged
}

struct YandexPlaybackWindowInfo {
    var pid: pid_t
    var layer: Int
    var alpha: Double
    var bounds: CGRect
}

enum YandexPlaybackWindow {
    /// Window presence and process liveness are different in Electron: closing
    /// Yandex hides its window while preserving the renderer and its AX tree.
    static func isVisible(pid: pid_t) -> Bool {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let windows = rows.compactMap { row -> YandexPlaybackWindowInfo? in
            guard let owner = row[kCGWindowOwnerPID as String] as? NSNumber,
                  let rectangle = row[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: rectangle as CFDictionary) else { return nil }
            return YandexPlaybackWindowInfo(pid: owner.int32Value,
                layer: (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                alpha: (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1, bounds: bounds)
        }
        return hasUsableWindow(pid: pid, windows: windows)
    }

    /// An occluded window can still expose its player. Its visibility must
    /// never cause a reopen or focus change during playback controls.
    static func hasUsableWindow(pid: pid_t, windows: [YandexPlaybackWindowInfo]) -> Bool {
        windows.contains { $0.pid == pid && $0.layer == 0 && $0.alpha > 0.1
            && $0.bounds.width > 100 && $0.bounds.height > 100 }
    }
}

/// Only the dedicated player of the owning app is eligible. Recommendations
/// contain unrelated Play buttons, and must never enter the candidate set.
enum YandexPlaybackResolver {
    static func player<Node>(root: Node, owns: (Node) -> Bool, children: (Node) -> [Node],
                             role: (Node) -> String, label: (Node) -> String) -> Node? {
        find(root, owns: owns, children: children, budget: 0.7) {
            role($0) == kAXGroupRole && ["плеер", "player"].contains(normalized(label($0)))
        }
    }

    static func resolve<Node>(_ action: YandexPlaybackAction, root: Node,
                              owns: (Node) -> Bool, children: (Node) -> [Node],
                              role: (Node) -> String, label: (Node) -> String,
                              range: (Node) -> (Double, Double)?) -> YandexPlaybackResolution<Node>? {
        guard let player = player(root: root, owns: owns, children: children, role: role, label: label) else { return nil }
        let pauseNames = ["пауза", "pause"]
        let playNames = ["воспроизведение", "воспроизвести", "играть", "play", "playback", "resume"]
        switch action {
        case .play, .pause, .toggle:
            // Search the state buttons together. Looking for an absent Pause
            // first used to consume the entire budget before reaching Play.
            guard let button = find(player, owns: owns, children: children, budget: 0.5, matching: {
                role($0) == kAXButtonRole && (pauseNames + playNames).contains(normalized(label($0)))
            }) else { return nil }
            let playing = pauseNames.contains(normalized(label(button)))
            if action == .play && playing || action == .pause && !playing { return .unchanged }
            return .press(button)
        case .previous, .next:
            let names = action == .previous
                ? ["предыдущая песня", "предыдущий трек", "previous track", "previous song"]
                : ["следующая песня", "следующий трек", "next track", "next song"]
            return find(player, owns: owns, children: children, budget: 0.5, matching: {
                role($0) == kAXButtonRole && names.contains(normalized(label($0)))
            }).map { .press($0) }
        case let .seek(seconds, duration):
            guard seconds.isFinite, duration.isFinite, duration > 0,
                  let slider = find(player, owns: owns, children: children, budget: 0.5, matching: {
                      role($0) == kAXSliderRole && ["управление таймкодом", "playback position", "seek", "track progress", "timeline"]
                          .contains(normalized(label($0)))
                  }), let (minimum, maximum) = range(slider),
                  minimum.isFinite, maximum.isFinite, maximum > minimum else { return nil }
            return .setValue(slider, minimum + (maximum - minimum) * min(1, max(0, seconds / duration)))
        }
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func find<Node>(_ root: Node, owns: (Node) -> Bool, children: (Node) -> [Node],
                                   budget: TimeInterval, matching: (Node) -> Bool) -> Node? {
        let deadline = Date().addingTimeInterval(budget)
        var pending = [root], visited = 0
        while let node = pending.popLast(), visited < 1_000, Date() < deadline {
            visited += 1
            guard owns(node) else { continue }
            if matching(node) { return node }
            pending.append(contentsOf: children(node))
        }
        return nil
    }
}

/// AX messaging is synchronous and timeouts are per element, not inherited by
/// descendants. Keep every read AND action on this serial worker, off the UI.
private actor YandexAccessibilityWorker {
    private var cachedPID: pid_t?
    private var cachedPlayer: AXUIElement?
    private let timeout: Float = 0.15

    private func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func owns(_ element: AXUIElement, pid: pid_t) -> Bool {
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid
    }

    private func role(_ element: AXUIElement) -> String { attribute(element, kAXRoleAttribute) ?? "" }
    private func label(_ element: AXUIElement) -> String {
        let title: String = attribute(element, kAXTitleAttribute) ?? ""
        return title.isEmpty ? attribute(element, kAXDescriptionAttribute) ?? "" : title
    }
    private func children(_ element: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
        if role(element) == kAXApplicationRole {
            // Electron can expose only a menu in AXChildren while its window
            // is still available through the independent AXWindows attribute.
            let windows: [AXUIElement] = attribute(element, kAXWindowsAttribute) ?? []
            for window in windows where !result.contains(where: { CFEqual($0, window) }) { result.append(window) }
        }
        return result
    }
    private func range(_ element: AXUIElement) -> (Double, Double)? {
        guard let minimum: NSNumber = attribute(element, kAXMinValueAttribute),
              let maximum: NSNumber = attribute(element, kAXMaxValueAttribute) else { return nil }
        return (minimum.doubleValue, maximum.doubleValue)
    }
    private func resolution(_ action: YandexPlaybackAction, player: AXUIElement, pid: pid_t) -> YandexPlaybackResolution<AXUIElement>? {
        YandexPlaybackResolver.resolve(action, root: player, owns: { owns($0, pid: pid) },
                                      children: children, role: role, label: label, range: range)
    }

    func perform(_ action: YandexPlaybackAction, pid: pid_t,
                 ifCurrent: @escaping @MainActor @Sendable () -> Bool) async -> YandexPlaybackResult {
        guard !Task.isCancelled, await ifCurrent() else { return .cancelled }
        guard YandexPlaybackWindow.isVisible(pid: pid) else {
            cachedPlayer = nil
            return .notReady
        }
        Log.write("Music: pinned transport=window")
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, timeout)
        if cachedPID != pid { cachedPID = pid; cachedPlayer = nil }
        if cachedPlayer == nil {
            // Electron's accessibility tree is opt-in for external clients.
            // This exposes its controls; it does not grant macOS permissions.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        var prepared: YandexPlaybackResolution<AXUIElement>?
        for delay in [UInt64(0), 100_000_000, 200_000_000] {
            if delay > 0 { do { try await Task.sleep(nanoseconds: delay) } catch { return .cancelled } }
            guard !Task.isCancelled, await ifCurrent() else { return .cancelled }
            if let player = cachedPlayer, owns(player, pid: pid), role(player) == kAXGroupRole {
                prepared = resolution(action, player: player, pid: pid)
            }
            if prepared == nil {
                cachedPlayer = YandexPlaybackResolver.player(root: root, owns: { owns($0, pid: pid) },
                                                            children: children, role: role, label: label)
                if let player = cachedPlayer { prepared = resolution(action, player: player, pid: pid) }
            }
            if prepared != nil { break }
        }
        guard let prepared else { cachedPlayer = nil; return .notReady }
        guard !Task.isCancelled, await ifCurrent() else { return .cancelled }
        guard YandexPlaybackWindow.isVisible(pid: pid) else {
            cachedPlayer = nil
            return .notReady
        }
        let error: AXError
        switch prepared {
        case .unchanged: return .unchanged
        case let .press(element):
            AXUIElementSetMessagingTimeout(element, timeout)
            error = AXUIElementPerformAction(element, kAXPressAction as CFString)
        case let .setValue(element, value):
            AXUIElementSetMessagingTimeout(element, timeout)
            error = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, NSNumber(value: value))
        }
        // Once an AX action was dispatched it must not be blindly retried:
        // kAXErrorCannotComplete can be returned after the click took effect.
        if error == .cannotComplete { return .unconfirmed }
        guard error == .success else { cachedPlayer = nil; return .failed }
        if action == .play || action == .pause, let player = cachedPlayer {
            for delay in [UInt64(40_000_000), 80_000_000, 160_000_000] {
                do { try await Task.sleep(nanoseconds: delay) } catch { return .cancelled }
                guard !Task.isCancelled, await ifCurrent() else { return .cancelled }
                if case .unchanged? = resolution(action, player: player, pid: pid) { return .performed }
            }
            return .unconfirmed
        }
        // Chromium acknowledges dispatching AXPress/AXSetValue immediately.
        // The selected source must acknowledge a track/position change too.
        return .unconfirmed
    }
}

/// A global MediaRemote command with a fresh, exact owner check in the helper.
/// The READY/COMMIT exchange lets a changed source cancel before that check.
/// This does not claim atomic app targeting: macOS has no verified API for it.
@MainActor
private final class YandexOwnedSystemTransport {
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var committed = false
    private var watchdog: Task<Void, Never>?
    private var continuation: CheckedContinuation<YandexPlaybackResult, Never>?
    private let ifCurrent: @MainActor @Sendable () -> Bool

    private static let script = """
    use strict; use warnings; use DynaLoader;
    my ($path) = @ARGV;
    my $h = DynaLoader::dl_load_file($path, 0) or die "load failed";
    my $f = DynaLoader::dl_find_symbol($h, "notchhub_owned_command") or die "symbol not found";
    DynaLoader::dl_install_xsub("main::bridge_entry", $f);
    bridge_entry();
    """

    private init(ifCurrent: @escaping @MainActor @Sendable () -> Bool) { self.ifCurrent = ifCurrent }

    static func perform(_ action: YandexPlaybackAction, pid: pid_t, bundleID: String,
                        ifCurrent: @escaping @MainActor @Sendable () -> Bool) async -> YandexPlaybackResult {
        guard let dylib = PerlMediaBridge.dylibURL() else { return .notReady }
        let command: String
        switch action {
        case .play: command = "0"
        case .pause: command = "1"
        case .toggle: command = "2"
        case .next: command = "4"
        case .previous: command = "5"
        case let .seek(seconds, duration):
            guard seconds.isFinite, duration.isFinite, duration > 0 else { return .failed }
            command = "seek:\(min(max(0, seconds), duration))"
        }
        let session = Self(ifCurrent: ifCurrent)
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                session.continuation = continuation
                guard !Task.isCancelled, ifCurrent() else { session.finish(.cancelled); return }
                session.start(dylib: dylib, command: command, pid: pid, bundleID: bundleID)
            }
        }, onCancel: {
            Task { @MainActor in session.cancel() }
        })
    }

    private func start(dylib: URL, command: String, pid: pid_t, bundleID: String) {
        let process = Process()
        let incoming = Pipe(), outgoing = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", Self.script, dylib.path]
        var environment = ProcessInfo.processInfo.environment
        environment["NOTCHHUB_TARGET_BUNDLE"] = bundleID
        environment["NOTCHHUB_EXPECTED_PID"] = String(pid)
        environment["NOTCHHUB_CMD"] = command
        process.environment = environment
        process.standardInput = incoming
        process.standardOutput = outgoing
        process.standardError = FileHandle.nullDevice
        input = incoming.fileHandleForWriting
        output = outgoing.fileHandleForReading
        guard fcntl(incoming.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            finish(.failed)
            return
        }
        outgoing.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            Task { @MainActor [weak self] in self?.receive(data) }
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result: YandexPlaybackResult
                switch status {
                case 0: result = self.committed ? .unconfirmed : .failed
                case 3, 7: result = .notReady
                case 6: result = .notCurrent
                case 8: result = .unconfirmed
                case 9: result = .cancelled
                default: result = .failed
                }
                if result == .unconfirmed { Log.write("Music: pinned transport=system verifiedOwner=true") }
                self.finish(result)
            }
        }
        self.process = process
        do {
            try process.run()
            watchdog = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
                guard let self, self.continuation != nil else { return }
                // A committed helper may have reached MediaRemote even if its
                // reply was lost. Never retry an ambiguous Next/Previous.
                let result: YandexPlaybackResult = self.committed ? .unconfirmed : .notReady
                if process.isRunning { process.terminate() }
                self.finish(result)
            }
        }
        catch { finish(.notReady) }
    }

    private func receive(_ data: Data) {
        guard continuation != nil, !committed else { return }
        buffer.append(data)
        guard let end = buffer.firstIndex(of: 0x0A),
              let message = try? JSONSerialization.jsonObject(with: buffer.subdata(in: buffer.startIndex..<end)) as? [String: String],
              message["phase"] == "ready" else { return }
        guard ifCurrent(), let input else { cancel(); return }
        do {
            try input.write(contentsOf: Data("commit\n".utf8))
            committed = true
            // Keep stdin open until the helper exits. Closing here can race
            // with its commit read and manufacture a cancellation.
        } catch { cancel() }
    }

    private func cancel() {
        if process?.isRunning == true { process?.terminate() }
        finish(.cancelled)
    }

    private func finish(_ result: YandexPlaybackResult) {
        guard let continuation else { return }
        self.continuation = nil
        watchdog?.cancel()
        watchdog = nil
        output?.readabilityHandler = nil
        try? input?.close()
        input = nil; output = nil
        process?.terminationHandler = nil
        process = nil
        continuation.resume(returning: result)
    }
}

@MainActor
enum YandexPlaybackController {
    static var authorized: Bool { AXIsProcessTrusted() }
    private static let worker = YandexAccessibilityWorker()

    static func requestAuthorization() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func perform(_ action: YandexPlaybackAction, preferWindow: Bool = false,
                        ifCurrent: @escaping @MainActor @Sendable () -> Bool = { true }) async -> YandexPlaybackResult {
        guard !Task.isCancelled, ifCurrent() else { return .cancelled }
        guard let bundleID = MusicSource.yandex.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return .notReady }
        let pid = app.processIdentifier
        let current: @MainActor @Sendable () -> Bool = {
            ifCurrent() && NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
        }
        // When nothing plays, a system Play can reach no session at all. The
        // window's own Play button starts the loaded track directly.
        if preferWindow, authorized, YandexPlaybackWindow.isVisible(pid: pid) {
            return await worker.perform(action, pid: pid, ifCurrent: { current() && authorized })
        }
        // Yandex 5.128 creates a tray only on Windows/Linux. Its macOS window
        // can be closed while the system media session continues playing.
        let system = await YandexOwnedSystemTransport.perform(action, pid: pid, bundleID: bundleID, ifCurrent: current)
        guard !Task.isCancelled, current() else { return .cancelled }
        if system != .notCurrent && system != .notReady { return system }
        guard YandexPlaybackWindow.isVisible(pid: pid) else { return system }
        guard authorized else { return .notAuthorized }
        return await worker.perform(action, pid: pid, ifCurrent: {
            current() && authorized
        })
    }

    static func send(_ action: YandexPlaybackAction,
                     ifCurrent: @escaping @MainActor @Sendable () -> Bool = { true }) async -> Bool {
        await perform(action, ifCurrent: ifCurrent).succeeded
    }
}
