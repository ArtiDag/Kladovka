import AppKit
import ApplicationServices
import Combine

enum RecordingResultState: Equatable {
    case idle, searching, missing, ambiguous
}

enum RecordingObservation: Equatable {
    case active, absent, unavailable
    /// The exact native recorder process observed with Stop has exited.
    case ended
}

/// Metadata matches must belong to this capture, rather than whichever path sorts first.
enum RecordingFileMatch {
    static func localURL(urlValue: Any?, pathValue: Any?) -> URL? {
        if let url = urlValue as? URL, url.isFileURL { return url }
        // Local Spotlight items commonly provide kMDItemPath but no kMDItemURL.
        guard let path = pathValue as? String, path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    struct Candidate {
        let url: URL
        let created: Date
        let bytes: Int64
        let isRegularFile: Bool
    }

    static func candidates(_ candidates: [Candidate], during interval: DateInterval) -> [URL] {
        let matches = candidates.filter {
            $0.isRegularFile && $0.bytes > 0 && ["mov", "mp4"].contains($0.url.pathExtension.lowercased())
                && $0.created >= interval.start && $0.created <= interval.end
        }.map { $0.url.standardizedFileURL }
        return Array(Set(matches)).sorted { $0.path < $1.path }
    }

    static func scopes(destination: URL?) -> [Any] {
        // Includes indexed local external volumes; home-only searching misses native save locations.
        var scopes: [Any] = [NSMetadataQueryLocalComputerScope]
        if let destination, destination.isFileURL { scopes.append(destination.path) }
        return scopes
    }
}

enum RecordingControlMatch {
    static func isStop(label: String, role: String, enabled: Bool) -> Bool {
        guard enabled, [kAXButtonRole, kAXMenuBarItemRole, kAXMenuItemRole].contains(role) else { return false }
        let text = label.lowercased()
        return (text.contains("stop") && (text.contains("record") || text.contains("screencapture")))
            || (text.contains("останов") && text.contains("запис"))
    }
}

enum RecordingStopFallback {
    static func allowsShortcut(sameNativeRecorder: Bool, observation: RecordingObservation) -> Bool {
        sameNativeRecorder && (observation == .active || observation == .unavailable)
    }
}

/// Only Apple's recording UI is inspected. Opening the screenshot toolbar or running
/// OBS/Zoom is not evidence of a system recording. No process is killed to stop a video.
actor SystemRecordingBridge {
    private struct ProcessIdentity: Equatable {
        let pid: pid_t
        let seconds: UInt64
        let microseconds: UInt64
    }
    private struct StopTarget {
        let element: AXUIElement
        let owner: ProcessIdentity
        let recorder: ProcessIdentity?
    }
    private var target: StopTarget?
    private var pendingEnd = false
    private static let captureExecutable = "/System/Library/CoreServices/screencaptureui.app/Contents/MacOS/screencaptureui"
    private static let messagingTimeout: Float = 0.3

    private static func identity(_ pid: pid_t) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessIdentity(pid: pid, seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
    }

    private static func processObservation(_ process: ProcessIdentity) -> RecordingObservation {
        if let current = identity(process.pid) { return current == process ? .active : .ended }
        // A failed process query is not proof of exit. kill(..., 0) only checks existence.
        return kill(process.pid, 0) == -1 && errno == ESRCH ? .ended : .unavailable
    }

    private static func executable(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        return count > 0 ? String(cString: buffer) : nil
    }

    private static func captureProcesses() -> [ProcessIdentity] {
        // Screenshot's agent may have no listed window or NSRunningApplication while
        // it records. Enumerate native processes; their presence alone never means active.
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard bytes > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.size + 32)
        let read = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count)) }
        guard read > 0 else { return [] }
        return pids.prefix(Int(read) / MemoryLayout<pid_t>.size).compactMap { pid in
            guard pid > 0, executable(pid) == captureExecutable else { return nil }
            return identity(pid)
        }
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> (AXError, CFTypeRef?) {
        guard !Task.isCancelled else { return (.cannotComplete, nil) }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        return (result, value)
    }

    private static func isValidStop(_ element: AXUIElement, owner: ProcessIdentity) -> RecordingObservation {
        let ownerState = processObservation(owner)
        guard ownerState == .active else { return ownerState }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == owner.pid else { return .absent }
        let (roleResult, roleValue) = attribute(element, kAXRoleAttribute)
        guard roleResult == .success else {
            return roleResult == .invalidUIElement ? .absent : .unavailable
        }
        let (enabledResult, enabledValue) = attribute(element, kAXEnabledAttribute)
        if enabledResult == .cannotComplete || enabledResult == .apiDisabled { return .unavailable }
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
            .map { attribute(element, $0) }
        let label = labels.compactMap { $0.1 as? String }.joined(separator: " ")
        guard RecordingControlMatch.isStop(label: label, role: roleValue as? String ?? "",
                                          enabled: enabledValue as? Bool ?? true) else {
            return labels.contains { $0.0 == .cannotComplete || $0.0 == .apiDisabled } ? .unavailable : .absent
        }
        guard !Task.isCancelled else { return .unavailable }
        var actions: CFArray?
        let actionResult = AXUIElementCopyActionNames(element, &actions)
        guard actionResult == .success else { return .unavailable }
        guard (actions as? [String])?.contains(kAXPressAction) == true else { return .absent }
        // Collapsed menu extras can omit their children or stop answering a parent
        // request. Validate Stop itself, its owner and action instead of its parent.
        return .active
    }

    func observation() async -> RecordingObservation {
        if pendingEnd { pendingEnd = false; return .ended }
        let previous = target
        if let previous {
            if let recorder = previous.recorder, Self.processObservation(recorder) == .ended {
                target = nil
                Log.write("SystemRecording: native recorder exited pid=\(recorder.pid)")
                return .ended
            }
            switch Self.isValidStop(previous.element, owner: previous.owner) {
            case .active: return .active
            case .ended:
                if previous.owner == previous.recorder {
                    target = nil
                    return .ended
                }
            case .unavailable, .absent: break
            }
        }
        let recorders = Self.captureProcesses()
        // Без программы записи macOS кнопки «Стоп» быть не может: не обходим каждую секунду меню Пункта управления.
        if previous == nil, recorders.isEmpty { return .absent }
        let applications = await MainActor.run {
            NSWorkspace.shared.runningApplications.filter {
                ["com.apple.screencaptureui", "com.apple.systemuiserver", "com.apple.controlcenter"].contains($0.bundleIdentifier ?? "")
                    && ($0.executableURL?.path.hasPrefix("/System/Library/") ?? false)
            }.map(\.processIdentifier)
        }
        // Read the owner of the known recording first. An inaccessible Control Center
        // tree must not invalidate a healthy negative/positive result from that owner.
        var seenPids = Set<pid_t>()
        let candidates = (previous.map { [$0.owner.pid] } ?? []) + recorders.map(\.pid) + applications
        let pids = candidates.filter { seenPids.insert($0).inserted }
        if pids.isEmpty { return .unavailable }
        let clock = ContinuousClock()
        let scanDeadline = clock.now.advanced(by: .seconds(3))
        var observations: [pid_t: RecordingObservation] = [:]
        for pid in pids {
            guard !Task.isCancelled else { return .unavailable }
            guard clock.now < scanDeadline else { return .unavailable }
            guard let owner = Self.identity(pid) else { continue }
            if let previous, pid == previous.owner.pid, owner != previous.owner { continue }
            let ownerDeadline = min(scanDeadline, clock.now.advanced(by: .milliseconds(1200)))
            var unavailable = false
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, Self.messagingTimeout)
            var queue: [(AXUIElement, Int)] = [(root, 0)]
            var visited: [AXUIElement] = []
            while !queue.isEmpty && visited.count < 220 {
                guard !Task.isCancelled else { return .unavailable }
                guard clock.now < ownerDeadline else { unavailable = true; break }
                let (element, depth) = queue.removeFirst()
                if visited.contains(where: { CFEqual($0, element) }) { continue }
                visited.append(element)
                var elementPID: pid_t = 0
                guard AXUIElementGetPid(element, &elementPID) == .success, elementPID == pid else { continue }
                func copyAttribute(_ key: String) -> (AXError, CFTypeRef?) {
                    guard !Task.isCancelled, clock.now < ownerDeadline else {
                        unavailable = true
                        return (.cannotComplete, nil)
                    }
                    let (result, value) = Self.attribute(element, key)
                    if result == .cannotComplete || result == .apiDisabled { unavailable = true }
                    return (result, value)
                }
                func attribute(_ key: String) -> CFTypeRef? {
                    let (result, value) = copyAttribute(key)
                    return result == .success ? value : nil
                }
                let (roleResult, roleValue) = copyAttribute(kAXRoleAttribute)
                // An unreadable node cannot provide a usable Stop; avoid timing out
                // on every optional attribute and descendant of the same dead node.
                guard roleResult == .success else { continue }
                let role = roleValue as? String ?? ""
                let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
                    .compactMap { attribute($0) as? String }.joined(separator: " ")
                let enabled = attribute(kAXEnabledAttribute) as? Bool ?? true
                if RecordingControlMatch.isStop(label: label, role: role, enabled: enabled) {
                    guard !Task.isCancelled, clock.now < ownerDeadline else { unavailable = true; break }
                    var actions: CFArray?
                    if AXUIElementCopyActionNames(element, &actions) == .success,
                       (actions as? [String])?.contains(kAXPressAction) == true {
                        let recorder = recorders.first { $0.pid == pid } ?? (recorders.count == 1 ? recorders[0] : nil)
                        // Window/screen sharing in Control Center is a different feature.
                        // A native Screenshot recorder and an actual Stop are both required.
                        guard let recorder else { continue }
                        target = StopTarget(element: element, owner: owner, recorder: recorder)
                        if previous == nil {
                            Log.write("SystemRecording: resolved Stop owner=\(pid) recorder=\(recorder.pid)")
                        }
                        return .active
                    }
                }
                guard depth < 7 else { continue }
                let children = attribute(kAXChildrenAttribute) as? [AXUIElement] ?? []
                queue.append(contentsOf: children.prefix(70).map { ($0, depth + 1) })
                if let value = attribute("AXMenu"), CFGetTypeID(value) == AXUIElementGetTypeID() {
                    queue.append((unsafeBitCast(value, to: AXUIElement.self), depth + 1))
                }
                if depth == 0 {
                    let windows = attribute(kAXWindowsAttribute) as? [AXUIElement] ?? []
                    queue.append(contentsOf: windows.prefix(30).map { ($0, 1) })
                    for key in [kAXMenuBarAttribute, kAXExtrasMenuBarAttribute] {
                        if let value = attribute(key), CFGetTypeID(value) == AXUIElementGetTypeID() {
                            queue.append((unsafeBitCast(value, to: AXUIElement.self), 1))
                        }
                    }
                }
            }
            if !queue.isEmpty { unavailable = true }
            observations[pid] = unavailable ? .unavailable : .absent
            if let previous, pid == previous.owner.pid, !unavailable {
                return .absent
            }
        }
        if let previous { return observations[previous.owner.pid] ?? .unavailable }
        if observations.values.contains(.unavailable) { return .unavailable }
        return .absent
    }

    func read() async -> Bool {
        await observation() == .active
    }

    func captureAgentIsRunning() -> Bool { !Self.captureProcesses().isEmpty }

    func stop() async -> Bool {
        guard !Task.isCancelled, var target else { return false }
        var state = Self.isValidStop(target.element, owner: target.owner)
        guard let recorder = target.recorder, Self.processObservation(recorder) == .active,
              Self.executable(recorder.pid) == Self.captureExecutable else { return false }
        if state == .absent {
            // Native menus may replace their AX element during the same capture.
            let resolved = await observation()
            if resolved == .ended { pendingEnd = true; return false }
            if resolved == .active, let current = self.target, current.recorder == recorder {
                target = current; state = .active
            } else if resolved == .unavailable { state = .unavailable }
            else { return false }
        }
        var attempted = false
        if state == .active {
            AXUIElementSetMessagingTimeout(target.element, 0.5)
            let result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
            Log.write("SystemRecording: AX Stop owner=\(target.owner.pid) result=\(result.rawValue)")
            attempted = result == .success || result == .cannotComplete
            // An accepted AXPress can only open a menu on some macOS releases. Give it
            // time to finish, then use Apple's native stop shortcut if Stop is still live.
            if attempted {
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return true }
            }
        }
        guard !Task.isCancelled else { return attempted }
        var current = state == .unavailable ? .unavailable : Self.isValidStop(target.element, owner: target.owner)
        if attempted, current == .absent {
            // AXPress may replace a menu item while leaving the same capture running.
            // Resolve the fresh control before deciding whether the shortcut is needed.
            let resolved = await observation()
            if resolved == .ended { pendingEnd = true; return true }
            if let refreshed = self.target, refreshed.recorder == recorder {
                current = resolved
            } else { current = .absent }
        }
        guard !Task.isCancelled else { return attempted }
        let sameRecorder = Self.processObservation(recorder) == .active
            && Self.executable(recorder.pid) == Self.captureExecutable
        guard RecordingStopFallback.allowsShortcut(sameNativeRecorder: sameRecorder, observation: current) else { return attempted }
        // Apple documents Command-Control-Escape for Screenshot recording:
        // https://support.apple.com/102618 . Never send it for a toolbar, sharing,
        // another recorder, or a different/reused native process.
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) else { return attempted }
        down.flags = [.maskCommand, .maskControl]; up.flags = [.maskCommand, .maskControl]
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        Log.write("SystemRecording: native Stop shortcut recorder=\(recorder.pid)")
        return true
    }
}

@MainActor final class SystemRecordingMonitor: ObservableObject {
    @Published private(set) var startedAt: Date?
    @Published private(set) var hasPermission = false
    @Published private var stopRequestedAt: Date?
    private(set) var isPreparingCapture = false
    @Published private(set) var error: String?
    @Published private(set) var statusUnavailable = false
    private(set) var resultState: RecordingResultState = .idle
    var isRecording: Bool { startedAt != nil }
    var isStopping: Bool { stopRequestedAt != nil }
    var onChange: ((Bool) -> Void)?
    var onPreparationChange: (() -> Void)?
    var onFinished: (() -> Void)?
    var onFile: ((URL) -> Void)?

    private let readObservation: () async -> RecordingObservation
    private let captureAgentIsRunning: () async -> Bool
    private let stopAction: () async -> Bool
    private let permission: () -> Bool
    private let enabled: () -> Bool
    private let observeFiles: Bool
    private let stopPollingInterval: Duration
    private var timer: Timer?
    private var poll: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var captureID = UUID()
    private var absentSince: Date?
    private var unavailableSince: Date?
    private var files: NSMetadataQuery?
    private var fileObservers: [NSObjectProtocol] = []
    private var fileTimeout: DispatchWorkItem?
    private var resultInterval: DateInterval?

    init(observe: Bool = true, enabled: @escaping () -> Bool = { Prefs.bool(Prefs.systemRecording) },
         permission: @escaping () -> Bool = { AXIsProcessTrusted() },
         read: (() async -> Bool)? = nil, stop: (() async -> Bool)? = nil,
         observation: (() async -> RecordingObservation)? = nil, observeFiles: Bool = true,
         stopPollingInterval: Duration = .milliseconds(500), captureAgentIsRunning: (() async -> Bool)? = nil) {
        let bridge = SystemRecordingBridge()
        if let observation { self.readObservation = observation }
        else if let read { self.readObservation = { await read() ? .active : .absent } }
        else { self.readObservation = { await bridge.observation() } }
        self.stopAction = stop ?? { await bridge.stop() }
        self.captureAgentIsRunning = captureAgentIsRunning ?? { await bridge.captureAgentIsRunning() }
        self.permission = permission; self.enabled = enabled
        self.observeFiles = observeFiles
        self.stopPollingInterval = stopPollingInterval
        hasPermission = permission()
        if observe {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            timer.tolerance = 0.2   // macOS объединит пробуждение с другими
            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
            refresh()
        }
    }

    func elapsed(at now: Date) -> TimeInterval {
        startedAt.map { max(0, (stopRequestedAt ?? now).timeIntervalSince($0)) } ?? 0
    }

    /// The standard toolbar can start recording before AX delivers its Stop
    /// control. Hide our windows as soon as the system shortcut opens it.
    func prepareNativeCapture() {
        guard enabled(), permission(), !isRecording, !isPreparingCapture else { return }
        isPreparingCapture = true
        onPreparationChange?()
        preparation = Task { [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            let launchDeadline = clock.now.advanced(by: .seconds(3))
            let preparationDeadline = clock.now.advanced(by: .seconds(120))
            var sawAgent = false
            while clock.now < preparationDeadline {
                let running = await captureAgentIsRunning()
                guard !Task.isCancelled else { return }
                if running { sawAgent = true }
                else if sawAgent || clock.now >= launchDeadline { break }
                do { try await clock.sleep(for: .milliseconds(250)) } catch { return }
            }
            endPreparation()
        }
    }

    private func endPreparation() {
        guard isPreparingCapture else { return }
        preparation?.cancel(); preparation = nil
        isPreparingCapture = false
        onPreparationChange?()
    }

    func refresh() {
        let allowed = permission()
        if hasPermission != allowed { hasPermission = allowed }
        guard enabled(), allowed else {
            endPreparation()
            poll?.cancel(); poll = nil
            update(active: false, finished: false)
            return
        }
        guard poll == nil, !isStopping else { return }
        poll = Task { [weak self] in
            guard let self else { return }
            let observation = await readObservation()
            guard !Task.isCancelled else { return }
            poll = nil
            guard enabled(), permission() else { return }
            processObservation(observation)
        }
    }

    /// A failed AX request is not a negative observation. Keep the original capture and
    /// timestamp until healthy, continuously absent Stop observations confirm its end.
    func processObservation(_ observation: RecordingObservation, now: Date = Date()) {
        switch observation {
        case .active:
            absentSince = nil; unavailableSince = nil
            if statusUnavailable {
                statusUnavailable = false
                Log.write("SystemRecording: AX status recovered; retained original capture start")
            }
            update(active: true, now: now)
        case .absent:
            unavailableSince = nil
            guard isRecording else { return }
            if absentSince == nil { absentSince = now }
            if let absentSince, now.timeIntervalSince(absentSince) >= 1.5 {
                statusUnavailable = false
                Log.write("SystemRecording: native Stop continuously absent; capture ended")
                update(active: false, now: now)
            }
        case .unavailable:
            absentSince = nil
            guard isRecording else { return }
            if unavailableSince == nil { unavailableSince = now }
            if let unavailableSince, now.timeIntervalSince(unavailableSince) >= 10, !statusUnavailable {
                statusUnavailable = true
                Log.write("SystemRecording: AX status unavailable; retaining original capture start")
            }
        case .ended:
            guard isRecording else { return }
            Log.write("SystemRecording: native recorder identity ended; capture ended")
            update(active: false, now: now)
        }
    }

    func dismissUnavailableStatus() {
        guard statusUnavailable else { return }
        update(active: false, finished: false)
    }

    func update(active: Bool, finished: Bool = true, now: Date = Date()) {
        if !active && !finished {
            stopFindingFiles(); resultInterval = nil
            if resultState != .idle { resultState = .idle }
            absentSince = nil; unavailableSince = nil; statusUnavailable = false
        }
        if active, startedAt == nil {
            stopping?.cancel(); stopping = nil; stopRequestedAt = nil
            captureID = UUID()
            stopFindingFiles()
            resultInterval = nil; resultState = .idle
            startedAt = now; error = nil; absentSince = nil; unavailableSince = nil; statusUnavailable = false
            Log.write("SystemRecording: native Stop control appeared")
            endPreparation()
            onChange?(true)
        } else if !active, let start = startedAt {
            stopping?.cancel(); stopping = nil
            startedAt = nil; stopRequestedAt = nil; error = nil
            absentSince = nil; unavailableSince = nil; statusUnavailable = false
            if finished {
                resultInterval = DateInterval(start: start.addingTimeInterval(-2), end: max(start, now).addingTimeInterval(10))
                findRecording()
            } else { resultState = .idle }
            onChange?(false)
            if finished { onFinished?() }
        }
    }

    func stopRecording() {
        guard isRecording, !isStopping else { return }
        guard permission() else { requestPermission(); return }
        stopRequestedAt = Date(); error = nil
        poll?.cancel(); poll = nil
        let capture = captureID
        stopping = Task { [weak self] in
            guard let self else { return }
            let accepted = await stopAction()
            guard !Task.isCancelled, capture == captureID, isRecording else { return }
            if accepted {
                // Screenshot may keep the native recorder alive while showing the
                // floating preview even though video frames have already stopped.
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(18))
                while clock.now < deadline {
                    do { try await clock.sleep(for: stopPollingInterval) } catch { return }
                    guard capture == captureID, isRecording else { return }
                    let observation = await readObservation()
                    guard !Task.isCancelled, capture == captureID, isRecording else { return }
                    processObservation(observation)
                }
            } else {
                // The native process might already have exited before AXPress. Check
                // that identity before reporting an error for an already finished movie.
                let observation = await readObservation()
                guard !Task.isCancelled, capture == captureID, isRecording else { return }
                processObservation(observation)
            }
            guard !Task.isCancelled, capture == captureID, isRecording else { return }
            stopRequestedAt = nil
            Log.write("SystemRecording: Stop not confirmed for current capture")
            error = tr("macOS не подтвердила остановку. Нажми штатную кнопку записи в строке меню.",
                       "macOS did not confirm stopping. Use the recording button in the menu bar.")
        }
    }

    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func stop() {
        endPreparation()
        captureID = UUID()
        timer?.invalidate(); timer = nil
        poll?.cancel(); poll = nil; stopping?.cancel(); stopping = nil
        stopRequestedAt = nil
        stopFindingFiles()
        resultState = .idle
    }

    private func findRecording() {
        guard let interval = resultInterval else { return }
        stopFindingFiles()
        resultState = .searching
        guard observeFiles else { return }
        let location = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let saveDestination = location.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        // Spotlight observes the native file; the recorder's save location/thumbnail stay native.
        let query = NSMetadataQuery()
        query.searchScopes = RecordingFileMatch.scopes(destination: saveDestination)
        query.predicate = NSPredicate(format: "kMDItemIsScreenRecording == 1 AND kMDItemFSCreationDate >= %@ AND kMDItemFSCreationDate <= %@",
                                      interval.start as NSDate, interval.end as NSDate)
        files = query
        let capture = captureID, id = ObjectIdentifier(query)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, Notification.Name.NSMetadataQueryDidUpdate] {
            fileObservers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.files.map(ObjectIdentifier.init) == id, self.captureID == capture else { return }
                    self.checkFile()
                }
            })
        }
        guard query.start() else { stopFindingFiles(); resultState = .missing; return }
        let timeout = DispatchWorkItem { [weak self] in Task { @MainActor in
            guard let self, self.files.map(ObjectIdentifier.init) == id, self.captureID == capture else { return }
            self.stopFindingFiles()
            if self.resultState == .searching { self.resultState = .missing }
        } }
        fileTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
    }

    private func checkFile() {
        guard let files, let interval = resultInterval else { return }
        files.disableUpdates()
        let candidates = (files.results as? [NSMetadataItem] ?? []).compactMap { item -> RecordingFileMatch.Candidate? in
            guard let url = RecordingFileMatch.localURL(urlValue: item.value(forAttribute: NSMetadataItemURLKey),
                                                        pathValue: item.value(forAttribute: NSMetadataItemPathKey)),
                  let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey, .isRegularFileKey]),
                  let created = values.creationDate else { return nil }
            return .init(url: url, created: created, bytes: Int64(values.fileSize ?? 0), isRegularFile: values.isRegularFile == true)
        }
        files.enableUpdates()
        let urls = RecordingFileMatch.candidates(candidates, during: interval)
        guard !urls.isEmpty else { return }
        guard urls.count == 1, let url = urls.first else {
            stopFindingFiles(); resultState = .ambiguous
            return
        }
        finishFindingFile(url)
    }

    private func finishFindingFile(_ url: URL) {
        stopFindingFiles(); resultState = .idle; resultInterval = nil
        Log.write("SystemRecording: saved recording resolved")
        onFile?(url)
    }

    private func stopFindingFiles() {
        fileTimeout?.cancel(); fileTimeout = nil
        fileObservers.forEach { NotificationCenter.default.removeObserver($0) }; fileObservers = []
        files?.stop(); files = nil
    }
}
