import AppKit
import ApplicationServices
import SwiftUI

struct NowPlaying: Sendable {
    var title = ""
    var artist = ""
    var album = ""
    var duration: Double = 0
    var elapsed: Double = 0
    var timestamp: Date?
    var rate: Double = 0
    var playing: Bool?
    var artwork: Data?
    var artworkUnchanged = false
    var pid: pid_t?
    var sourceBundleID: String?
    var trackID: String?
    var durationProvided = true
    var elapsedProvided = true
    var rateProvided = true

    /// Из словаря MediaRemote (прямой вызов).
    static func from(mediaRemote d: [String: Any]) -> NowPlaying {
        func s(_ k: String) -> String { d["kMRMediaRemoteNowPlayingInfo" + k] as? String ?? "" }
        func n(_ k: String) -> Double { (d["kMRMediaRemoteNowPlayingInfo" + k] as? NSNumber)?.doubleValue ?? 0 }
        var np = NowPlaying()
        np.title = s("Title"); np.artist = s("Artist"); np.album = s("Album")
        np.duration = n("Duration"); np.elapsed = n("ElapsedTime"); np.rate = n("PlaybackRate")
        np.timestamp = d["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date
        np.artwork = d["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data
        np.durationProvided = d["kMRMediaRemoteNowPlayingInfoDuration"] is NSNumber
        np.elapsedProvided = d["kMRMediaRemoteNowPlayingInfoElapsedTime"] is NSNumber
        np.rateProvided = d["kMRMediaRemoteNowPlayingInfoPlaybackRate"] is NSNumber
        for key in ["kMRMediaRemoteNowPlayingInfoContentItemIdentifier", "kMRMediaRemoteNowPlayingInfoUniqueIdentifier"] {
            if let value = d[key] as? String, !value.isEmpty { np.trackID = value; break }
            if let value = d[key] as? NSNumber { np.trackID = value.stringValue; break }
        }
        return np
    }

    /// Из JSON-строки, которую печатает perl-мост. nil — ничего не играет.
    static func from(json o: [String: Any]) -> NowPlaying? {
        if o["empty"] as? Bool == true { return nil }
        func n(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
        var np = NowPlaying()
        np.title = o["title"] as? String ?? ""
        np.artist = o["artist"] as? String ?? ""
        np.album = o["album"] as? String ?? ""
        np.duration = n("duration"); np.elapsed = n("elapsed"); np.rate = n("rate")
        if let t = o["timestamp"] as? NSNumber { np.timestamp = Date(timeIntervalSince1970: t.doubleValue) }
        np.playing = o["playing"] as? Bool
        if let b64 = o["artwork"] as? String { np.artwork = Data(base64Encoded: b64) }
        np.artworkUnchanged = o["artworkUnchanged"] as? Bool ?? false
        np.pid = (o["pid"] as? NSNumber).map { pid_t($0.int32Value) }
        np.sourceBundleID = o["sourceBundleID"] as? String
        np.trackID = o["trackID"] as? String
        if np.trackID == nil, let value = o["trackID"] as? NSNumber { np.trackID = value.stringValue }
        np.durationProvided = o["duration"] is NSNumber
        np.elapsedProvided = o["elapsed"] is NSNumber
        np.rateProvided = o["rate"] is NSNumber
        return np
    }
}

/// Shared callback authority: a late fallback response or old stream must never
/// replace a newer Now Playing snapshot. This value core is deterministic in tests.
struct MediaUpdateGate {
    struct DirectRequest: Equatable {
        let generation: UInt64
        let request: UInt64
    }
    private(set) var bridgeSession: UUID?
    private(set) var bridgeActive = false
    private var generation: UInt64 = 0
    private var directRequest: UInt64 = 0
    private var bridgeSequence: UInt64?

    mutating func beginBridge(session: UUID) {
        generation &+= 1
        bridgeSession = session
        bridgeActive = false
        bridgeSequence = nil
    }
    mutating func beginDirectRequest() -> DirectRequest? {
        guard !bridgeActive else { return nil }
        directRequest &+= 1
        return DirectRequest(generation: generation, request: directRequest)
    }
    func acceptDirect(_ token: DirectRequest) -> Bool {
        !bridgeActive && token.generation == generation && token.request == directRequest
    }
    mutating func acceptBridge(session: UUID, sequence: UInt64?) -> Bool {
        guard bridgeSession == session else { return false }
        if let sequence, let previous = bridgeSequence, sequence <= previous { return false }
        if let sequence { bridgeSequence = sequence }
        bridgeActive = true
        return true
    }
    mutating func endBridge(session: UUID) -> Bool {
        guard bridgeSession == session else { return false }
        invalidate()
        return true
    }
    mutating func invalidate() {
        generation &+= 1
        bridgeSession = nil
        bridgeActive = false
        bridgeSequence = nil
    }
}

/// Missing fields are sparse metadata, not a new track. Title, artist and
/// source establish identity. MediaRemote ContentItem/Unique identifiers are
/// session/update tokens in some browsers: Chrome rotates its UUID during the
/// same playing video, briefly omitting artwork alongside each new identifier.
private struct MediaTrackIdentity {
    var title: String
    var artist: String
    var pid: pid_t?
    init(_ snapshot: NowPlaying) {
        title = snapshot.title; artist = snapshot.artist
        pid = snapshot.pid.flatMap { $0 > 0 ? $0 : nil }
    }
    func differs(from snapshot: NowPlaying) -> Bool {
        if let pid, let incoming = snapshot.pid, incoming > 0, pid != incoming { return true }
        if !title.isEmpty, !snapshot.title.isEmpty, title != snapshot.title { return true }
        if !artist.isEmpty, !snapshot.artist.isEmpty, artist != snapshot.artist { return true }
        return false
    }
    mutating func merge(_ snapshot: NowPlaying) {
        if !snapshot.title.isEmpty { title = snapshot.title }
        if !snapshot.artist.isEmpty { artist = snapshot.artist }
        if let pid = snapshot.pid, pid > 0 { self.pid = pid }
    }
}

/// Приложение, которое играет музыку: плеер или браузер с вкладкой.
struct PlayerApp: Equatable {
    var bundleID: String
    var name: String
    var icon: NSImage?

    static func == (a: PlayerApp, b: PlayerApp) -> Bool { a.bundleID == b.bundleID }

    static func installed(_ bundleID: String) -> PlayerApp? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return PlayerApp(bundleID: bundleID, name: name, icon: NSWorkspace.shared.icon(forFile: url.path).flattened(side: 64))
    }
}

/// Fixed-source controls never reopen a running application. Only an explicit
/// Play can launch the selected player, without taking the user's focus.
@MainActor
struct PinnedPlaybackOperations {
    var isRunning: () -> Bool
    var launchInBackground: () async -> Bool
    var send: (YandexPlaybackAction, @escaping @MainActor @Sendable () -> Bool) async -> YandexPlaybackResult
    var sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    /// Play presses the button in Yandex's window, so it must have a usable one.
    var isWindowVisible: () -> Bool = { true }
    /// Shows the player's window without taking focus: unhide, or reopen a closed window.
    var showWindow: () async -> Void = {}
    /// Hides a window Kladovka itself showed, after playback has started.
    var hideWindow: () -> Void = {}
    /// Brings the window forward and leaves it, when playback did not start.
    var revealWindow: () -> Void = {}

    private static func yandexApp() -> NSRunningApplication? {
        guard let id = MusicSource.yandex.bundleID else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    }

    static var live: Self {
        Self(isRunning: {
            guard let id = MusicSource.yandex.bundleID else { return false }
            return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        }, launchInBackground: {
            guard let id = MusicSource.yandex.bundleID else { return false }
            if !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { return true }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            // The window must exist: Play is pressed in it. It is hidden again
            // once playback starts.
            configuration.hides = false
            return await withCheckedContinuation { continuation in
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                    continuation.resume(returning: app != nil && error == nil)
                }
            }
        }, send: { action, isCurrent in
            await YandexPlaybackController.perform(action, preferWindow: action == .play, ifCurrent: isCurrent)
        }, isWindowVisible: {
            guard let app = yandexApp() else { return false }
            return YandexPlaybackWindow.isVisible(pid: app.processIdentifier)
        }, showWindow: {
            guard let app = yandexApp() else { return }
            if app.isHidden { app.unhide() }
            if YandexPlaybackWindow.isVisible(pid: app.processIdentifier) { return }
            // A closed Electron window is recreated by the reopen event that
            // opening a running application sends.
            guard let id = MusicSource.yandex.bundleID,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
                    continuation.resume()
                }
            }
        }, hideWindow: {
            yandexApp()?.hide()
        }, revealWindow: {
            guard let app = yandexApp() else { return }
            if app.isHidden { app.unhide() }
            app.activate()
        })
    }
}

/// «Сейчас играет» + управление. Работает с любым плеером, который отдаёт данные в системный
/// Now Playing: Яндекс Музыка, Spotify, Apple Music, VK Музыка, плееры в браузере и т.д.
@MainActor
final class MediaService: ObservableObject {
    @Published private(set) var source: MusicSource = .automatic
    @Published private(set) var controlError: String?
    @Published private(set) var isControllingPlayback = false
    /// Что происходит, пока плеер не ответил: молчащий кружок выглядит как поломка.
    @Published private(set) var controlStage: String?
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var artwork: NSImage?
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var hasInfo = false
    /// Кто играет сейчас; если ничего — последний плеер, который играл.
    @Published private(set) var player: PlayerApp?
    @Published private(set) var accent: Color?

    /// Сменился трек (не первый запуск) — для «выезда» с обложкой.
    var onTrackChange: (@MainActor () -> Void)?
    private var trackWork: DispatchWorkItem?
    private var elapsedBase: Double = 0
    private var elapsedStamp = Date()

    var hasTrack: Bool { hasInfo && !title.isEmpty }
    /// Есть что показать в плеере: трек, выполняемая команда или её ошибка.
    var showsCard: Bool { hasTrack || isControllingPlayback || controlStage != nil || controlError != nil }
    var displayTitle: String { hasTrack ? title : tr("Ничего не играет", "Nothing playing") }
    var displaySubtitle: String {
        if let controlStage { return controlStage }
        if let controlError { return controlError }
        if hasTrack { return artist.isEmpty ? album : artist }
        if let p = player { return p.name }
        return tr("Включи музыку в любом плеере", "Play music in any player")
    }


    private let direct = DirectMediaRemote()
    private var bridge: PerlMediaBridge?
    private var updateGate = MediaUpdateGate()
    private var bridgeRestarts = 0
    private var lastArtwork: Data?
    private var cachedArtwork: NSImage?
    private var cachedAccent: Color?
    private var identity: MediaTrackIdentity?
    private var emptyWork: DispatchWorkItem?
    private var emptyToken: UUID?
    private let automaticallyStart: Bool
    private let emptyGrace: TimeInterval
    private var isStopped = false
    private var sourceGeneration: UInt64 = 0
    private var snapshotRevision: UInt64 = 0
    private var playbackObservationRevision: UInt64 = 0
    private var positionObservationRevision: UInt64 = 0
    private var pinnedCommandTask: Task<Void, Never>?
    private var pinnedRequestID: UUID?
    private let pinnedPlayback: PinnedPlaybackOperations
    private let bundleIDForPID: (pid_t) -> String?
    private var pollTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    init(automaticallyStart: Bool = true, emptyGrace: TimeInterval = 0.4,
         source: MusicSource? = nil, bundleIDForPID: ((pid_t) -> String?)? = nil,
         pinnedPlayback: PinnedPlaybackOperations? = nil) {
        self.automaticallyStart = automaticallyStart
        self.emptyGrace = max(0, emptyGrace)
        self.bundleIDForPID = bundleIDForPID ?? Self.normalizedBundleID
        self.pinnedPlayback = pinnedPlayback ?? .live
        self.source = source ?? (automaticallyStart ? MusicSource.saved() : .automatic)
        guard automaticallyStart else { return }
        startBridge()
        direct.register()
        let names = ["kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                     "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                     "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshDirect() }
            })
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        player = sourcePlayer()
        refresh()
    }

    func stop() {
        sourceGeneration &+= 1
        isStopped = true
        cancelPinnedRequest()
        updateGate.invalidate()
        bridge?.stop(); bridge = nil
        pollTimer?.invalidate(); pollTimer = nil
        emptyWork?.cancel(); emptyWork = nil; emptyToken = nil
        trackWork?.cancel(); trackWork = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    var commandTargetBundleID: String? { source.bundleID }
    var allowsGlobalCommands: Bool { source == .automatic }
    var playerToOpenBundleID: String? { source.bundleID ?? player?.bundleID }

    /// A source switch is immediate and invalidates every pending metadata,
    /// command fallback and delayed play request from the previous mode.
    func setSource(_ newSource: MusicSource) {
        guard !isStopped, source != newSource else { return }
        sourceGeneration &+= 1
        cancelPinnedRequest()
        updateGate.invalidate()
        bridge?.stop(); bridge = nil
        emptyWork?.cancel(); emptyWork = nil; emptyToken = nil
        trackWork?.cancel(); trackWork = nil
        source = newSource
        if automaticallyStart { UserDefaults.standard.set(newSource.rawValue, forKey: Prefs.musicSource) }
        hasInfo = false; isPlaying = false; controlError = nil
        title = ""; artist = ""; album = ""; duration = 0
        elapsedBase = 0; elapsedStamp = Date()
        artwork = nil; accent = nil
        lastArtwork = nil; cachedArtwork = nil; cachedAccent = nil; identity = nil
        player = automaticallyStart ? sourcePlayer() : nil
        bridgeRestarts = 0
        guard automaticallyStart else { return }
        startBridge()
        refresh()
    }

    func onExpand() { refresh() }

    func refresh() {
        if !allowsGlobalCommands {
            refreshPinnedMetadata()
            return
        }
        refreshDirect()
    }

    private func refreshPinnedMetadata() {
        // The first accepted payload proves that the current helper has already
        // installed its signal handler. Startup otherwise uses its normal poll.
        guard !isStopped, !allowsGlobalCommands, updateGate.bridgeActive else { return }
        bridge?.refresh()
    }

    func elapsed(at date: Date) -> Double {
        var e = elapsedBase + (isPlaying ? date.timeIntervalSince(elapsedStamp) : 0)
        if duration > 0 { e = min(e, duration) }
        return max(0, e)
    }

    // MARK: Данные

    private func refreshDirect() {
        guard !isStopped, allowsGlobalCommands, let token = updateGate.beginDirectRequest() else { return }
        direct.fetch { [weak self] snapshot in
            Task { @MainActor in
                guard let self, !self.isStopped, self.updateGate.acceptDirect(token) else { return }
                self.applySnapshot(snapshot)
            }
        }
    }

    /// Actual ingestion path, also available to isolated tests without starting
    /// MediaRemote, processes, timers, player lookup or preference writes.
    func applySnapshot(_ snapshot: NowPlaying?) {
        guard !isStopped else { return }
        guard let snapshot else { scheduleEmpty(); return }
        if let selected = source.bundleID {
            let incoming = snapshot.sourceBundleID ?? snapshot.pid.flatMap(bundleIDForPID)
            // A filtered global update must never erase or replace a selected
            // player's card. The per-app bridge supplies normalized identity.
            guard incoming == selected else { return }
        }
        let meaningful = !snapshot.title.isEmpty || !snapshot.artist.isEmpty || !snapshot.album.isEmpty
            || snapshot.trackID?.isEmpty == false || snapshot.pid != nil || snapshot.artwork != nil
            || snapshot.playing != nil || snapshot.duration > 0 || snapshot.elapsed > 0 || snapshot.rate > 0
        guard meaningful else { scheduleEmpty(); return }
        snapshotRevision &+= 1
        if snapshot.playing != nil || snapshot.rateProvided { playbackObservationRevision = snapshotRevision }
        if snapshot.elapsedProvided { positionObservationRevision = snapshotRevision }
        emptyWork?.cancel(); emptyWork = nil; emptyToken = nil

        let now = Date()
        let previousElapsed = elapsed(at: now), wasPlaying = isPlaying
        let newIdentity = identity == nil || identity!.differs(from: snapshot)
        let changed = hasInfo && newIdentity
        if newIdentity {
            identity = MediaTrackIdentity(snapshot)
            lastArtwork = nil; cachedArtwork = nil; cachedAccent = nil
        } else { identity?.merge(snapshot) }
        let resolvedTitle = identity?.title ?? snapshot.title
        let resolvedArtist = identity?.artist ?? snapshot.artist
        if automaticallyStart, allowsGlobalCommands, let pid = snapshot.pid, snapshot.playing ?? (snapshot.rate > 0) { notePlayer(pid) }
        hasInfo = !resolvedTitle.isEmpty || !resolvedArtist.isEmpty
        if title != resolvedTitle { title = resolvedTitle }
        if artist != resolvedArtist { artist = resolvedArtist }
        if !snapshot.album.isEmpty || newIdentity { album = snapshot.album }
        if snapshot.durationProvided || newIdentity { duration = snapshot.duration }
        if snapshot.elapsedProvided || newIdentity {
            elapsedBase = snapshot.elapsed
            elapsedStamp = snapshot.timestamp ?? now
        } else {
            // A sparse pause/rate update freezes the current displayed position,
            // rather than jumping back to the last full elapsed-time snapshot.
            elapsedBase = previousElapsed
            elapsedStamp = now
        }
        if let playing = snapshot.playing { isPlaying = playing }
        else if snapshot.rateProvided || newIdentity { isPlaying = snapshot.rate > 0 }

        if let data = snapshot.artwork, !data.isEmpty, data != lastArtwork,
           let image = Self.decodedArtwork(data) {
            // Decode only a changed payload. The displayed image has one stable
            // sRGB representation at the original pixel dimensions.
            lastArtwork = data
            cachedArtwork = image
            cachedAccent = image.accentColor
        }
        // Sparse metadata and artworkUnchanged both retain this identity's image.
        // A genuine identity change already invalidated the cache above.
        if artwork !== cachedArtwork { artwork = cachedArtwork; accent = cachedAccent }
        // Плеер ответил позже, чем мы ждали: жаловаться больше не на что.
        if controlError != nil, changed || isPlaying != wasPlaying { controlError = nil }
        if changed {
            trackWork?.cancel()
            let generation = sourceGeneration
            let work = DispatchWorkItem { [weak self] in Task { @MainActor in
                guard let self, !self.isStopped, self.sourceGeneration == generation else { return }
                self.onTrackChange?()
            } }
            trackWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
        }
    }

    /// Convert the source profile into one standard sRGB representation, rather
    /// than asking AppKit/SwiftUI to select among image representations while
    /// drawing. No thumbnailing: the lock-screen player keeps the source pixels.
    static func decodedArtwork(_ data: Data) -> NSImage? {
        guard let source = NSImage(data: data), source.isValid,
              let image = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                          | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let normalized = context.makeImage() else { return nil }
        return NSImage(cgImage: normalized, size: NSSize(width: image.width, height: image.height))
    }

    private func scheduleEmpty() {
        guard emptyWork == nil, hasInfo || artwork != nil else { return }
        let token = UUID()
        emptyToken = token
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, !self.isStopped, self.emptyToken == token else { return }
                self.emptyWork = nil; self.emptyToken = nil
                self.trackWork?.cancel(); self.trackWork = nil
                self.hasInfo = false; self.isPlaying = false
                self.title = ""; self.artist = ""; self.album = ""; self.duration = 0
                self.elapsedBase = 0; self.elapsedStamp = Date()
                self.artwork = nil; self.accent = nil
                // A single identity-scoped decoded image may be restored if the
                // same paused track resumes with an artworkUnchanged update.
            }
        }
        emptyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + emptyGrace, execute: work)
    }

    private func startBridge() {
        guard !isStopped, let url = PerlMediaBridge.dylibURL() else { return }
        bridge?.stop()
        let session = UUID()
        updateGate.beginBridge(session: session)
        let bridge = PerlMediaBridge(dylib: url, targetBundleID: commandTargetBundleID)
        bridge.onUpdate = { [weak self] snapshot, sequence in
            Task { @MainActor in
                guard let self, !self.isStopped, self.updateGate.acceptBridge(session: session, sequence: sequence) else { return }
                self.bridgeRestarts = 0
                self.applySnapshot(snapshot)
            }
        }
        bridge.onExit = { [weak self] in
            Task { @MainActor in self?.bridgeExited(session: session) }
        }
        self.bridge = bridge
        bridge.start()
    }

    private func bridgeExited(session: UUID) {
        guard !isStopped, updateGate.endBridge(session: session) else { return }
        bridgeRestarts += 1
        Log.write("Мост MediaRemote упал, перезапуск \(bridgeRestarts)")
        let delay: Double = bridgeRestarts <= 3 ? 2 : 30
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { @MainActor in
                guard let self, !self.isStopped, self.updateGate.bridgeSession == nil else { return }
                self.startBridge()
            }
        }
        refreshDirect()
    }

    // MARK: Управление

    enum Command: UInt32 {
        case play = 0, togglePlayPause = 2, next = 4, previous = 5
        var mediaKey: Int32 {
            switch self {
            case .play, .togglePlayPause: return 16
            case .next: return 17
            case .previous: return 18
            }
        }
    }

    func togglePlayPause() {
        guard !isStopped else { return }
        send(.togglePlayPause)
        if hasInfo, allowsGlobalCommands {
            elapsedBase = elapsed(at: Date()); elapsedStamp = Date()
            isPlaying.toggle()
        }
    }
    func next() { send(.next) }
    func previous() { send(.previous) }

    func seek(to t: Double) {
        guard !isStopped else { return }
        guard t.isFinite else { return }
        if !allowsGlobalCommands {
            sendPinned(.seek(seconds: t, duration: duration))
            return
        }
        elapsedBase = t; elapsedStamp = Date()
        objectWillChange.send()
        let generation = sourceGeneration
        if let b = bridge {
            b.send("seek:\(t)") { [weak self] ok in
                if !ok { Task { @MainActor in
                    guard let self, self.sourceGeneration == generation, self.allowsGlobalCommands else { return }
                    self.direct.setElapsed(t)
                } }
            }
        } else if allowsGlobalCommands {
            direct.setElapsed(t)
        }
    }

    /// Основной путь — perl-мост: работает в фоне и без разрешений, какой бы плеер ни играл.
    /// Если он недоступен — прямой MediaRemote, и лишь в крайнем случае медиаклавиши (им нужен Accessibility).
    private func send(_ c: Command) {
        guard !isStopped else { return }
        if !allowsGlobalCommands {
            let action: YandexPlaybackAction
            switch c {
            case .play: action = .play
            case .togglePlayPause: action = isPlaying ? .pause : .play
            case .next: action = .next
            case .previous: action = .previous
            }
            sendPinned(action)
            return
        }
        let generation = sourceGeneration
        if let b = bridge {
            b.send("\(c.rawValue)") { [weak self] ok in
                if !ok { Task { @MainActor in
                    guard let self, self.sourceGeneration == generation else { return }
                    self.sendFallback(c)
                } }
            }
        } else {
            sendFallback(c)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            Task { @MainActor in
                guard let self, self.sourceGeneration == generation else { return }
                self.refresh()
            }
        }
    }

    /// A background system command requires a fresh selected-owner check.
    /// Delivery still needs a fresh selected-source snapshot before success.
    private func sendPinned(_ action: YandexPlaybackAction) {
        guard !isStopped, source == .yandex, pinnedCommandTask == nil else { return }
        let generation = sourceGeneration
        let request = UUID()
        pinnedRequestID = request
        isControllingPlayback = true
        controlError = nil
        pinnedCommandTask = Task { @MainActor [weak self] in
            guard let self, !self.isStopped, self.sourceGeneration == generation, self.source == .yandex else { return }
            let began = ProcessInfo.processInfo.systemUptime
            var outcome = "cancelled"
            let actionName: String
            switch action {
            case .play: actionName = "play"
            case .pause: actionName = "pause"
            case .toggle: actionName = "toggle"
            case .previous: actionName = "previous"
            case .next: actionName = "next"
            case .seek: actionName = "seek"
            }
            if self.automaticallyStart { Log.write("Music: pinned action=\(actionName) start") }
            defer {
                if self.automaticallyStart {
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - began) * 1_000)
                    Log.write("Music: pinned action=\(actionName) result=\(outcome) elapsedMs=\(elapsed)")
                }
                if self.pinnedRequestID == request {
                    self.pinnedRequestID = nil
                    self.pinnedCommandTask = nil
                    self.isControllingPlayback = false
                    self.controlStage = nil
                }
            }
            let opening = tr("Открываю Яндекс Музыку…", "Opening Yandex Music…")
            let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
                guard let self else { return false }
                return !Task.isCancelled && !self.isStopped && self.sourceGeneration == generation
                    && self.source == .yandex && self.pinnedRequestID == request
            }
            // Play is pressed in Yandex's own window. A window Kladovka showed
            // for it is hidden again once music starts; if music does not
            // start, the window stays in front and the reason is logged.
            let windowFlow = action == .play
            var shownByKladovka = false
            let giveUp: @MainActor (String) -> Void = { reason in
                if self.automaticallyStart { Log.write("Music: pinned play did not start — \(reason)") }
                if windowFlow { self.pinnedPlayback.revealWindow() }
            }
            if !self.pinnedPlayback.isRunning() {
                guard action == .play else {
                    outcome = "notRunning"
                    self.controlError = tr("Яндекс Музыка не запущена", "Yandex Music is not running")
                    return
                }
                self.controlStage = opening
                let launched = await self.pinnedPlayback.launchInBackground()
                guard isCurrent() else { return }
                guard launched else {
                    outcome = "launchFailed"
                    self.controlError = tr("Не удалось запустить Яндекс Музыку", "Could not start Yandex Music")
                    return
                }
                shownByKladovka = true
            }
            guard isCurrent() else { return }

            if windowFlow {
                if !self.pinnedPlayback.isWindowVisible() {
                    self.controlStage = opening
                    await self.pinnedPlayback.showWindow()
                    guard isCurrent() else { return }
                    shownByKladovka = true
                }
                if shownByKladovka {
                    let step: UInt64 = 250_000_000
                    var waited: UInt64 = 0
                    while !self.pinnedPlayback.isWindowVisible() && waited < 5_000_000_000 {
                        do { try await self.pinnedPlayback.sleep(step) } catch { return }
                        guard isCurrent() else { return }
                        waited += step
                    }
                    guard self.pinnedPlayback.isWindowVisible() else {
                        outcome = "windowMissing"
                        giveUp("окно Яндекс Музыки не появилось за 5 с, нажать «Воспроизведение» негде")
                        self.controlError = tr("Окно Яндекс Музыки не открылось — нажми ▶︎ в нём", "Yandex Music window did not open — press ▶︎ in it")
                        return
                    }
                    self.controlStage = tr("Жду, пока загрузится плеер…", "Waiting for the player to load…")
                }
            }

            // Only .notReady means no native playback action was dispatched.
            // Readiness can be retried for every button; an accepted or
            // ambiguous commit must never be repeated, including Next.
            // A window that has just opened loads its player for seconds, and a
            // cold start on a slow network takes longer than the 12 s once given.
            let extendedReadiness = windowFlow && shownByKladovka
            let attempts = extendedReadiness ? 26 : 3
            let delays: [UInt64] = [150_000_000, 350_000_000]
            var lastResult: YandexPlaybackResult = .notReady
            for attempt in 0..<attempts {
                guard isCurrent() else { return }
                let revision = self.snapshotRevision
                let previousTitle = self.title
                let previousArtist = self.artist
                let previousDuration = self.duration
                let previousPosition = self.elapsed(at: Date())
                let previousPlaying = self.isPlaying
                let result = await self.pinnedPlayback.send(action, isCurrent)
                guard isCurrent() else { return }
                lastResult = result
                var confirmed = false
                let needsAcknowledgement = result.succeeded || result == .unconfirmed
                if needsAcknowledgement {
                    // Delivery alone does not confirm a changed track or
                    // playback state. Observe the selected session's effect.
                    self.refreshPinnedMetadata()
                    let confirms: @MainActor () -> Bool = {
                        guard self.snapshotRevision > revision, self.hasInfo else { return false }
                        switch action {
                        case .play:
                            return self.playbackObservationRevision > revision && self.isPlaying
                        case .pause:
                            return self.playbackObservationRevision > revision && !self.isPlaying
                        case .toggle:
                            return self.playbackObservationRevision > revision && self.isPlaying != previousPlaying
                        case .next, .previous:
                            if self.title != previousTitle || self.artist != previousArtist { return true }
                            guard self.positionObservationRevision > revision else { return false }
                            let position = self.elapsed(at: Date())
                            // Previous may restart this same track. Repeat-one
                            // can likewise keep Next's text/cover unchanged.
                            return previousPosition > 2 && position < 1.5
                                || abs(self.duration - previousDuration) > 0.5 && position < 2
                        case let .seek(seconds, _):
                            return self.positionObservationRevision > revision && abs(self.elapsed(at: Date()) - seconds) < 2
                        }
                    }
                    // A Yandex track change may briefly clear its media
                    // session while the next stream loads. Wait for its real
                    // acknowledgement without resending the accepted command.
                    for (step, delay) in [UInt64(100_000_000), 150_000_000, 250_000_000, 350_000_000, 450_000_000, 600_000_000, 800_000_000, 900_000_000, 1_000_000_000].enumerated() {
                        confirmed = confirms()
                        if confirmed { break }
                        // Быстрый ответ подписью не мигает.
                        if step == 3 {
                            self.controlStage = action == .play ? tr("Включаю…", "Starting…") : tr("Жду ответа Яндекс Музыки…", "Waiting for Yandex Music…")
                        }
                        do { try await self.pinnedPlayback.sleep(delay) }
                        catch { return }
                        guard isCurrent() else { return }
                        self.refreshPinnedMetadata()
                    }
                    // Include metadata delivered during the final awaited tick.
                    if !confirmed { confirmed = confirms() }
                }
                if confirmed {
                    outcome = result == .unchanged ? "unchangedConfirmed" : "snapshotConfirmed"
                    self.controlError = nil
                    let now = Date()
                    let position = self.elapsed(at: now)
                    switch action {
                    case .play:
                        self.elapsedBase = position; self.elapsedStamp = now; self.isPlaying = true
                    case .pause:
                        self.elapsedBase = position; self.elapsedStamp = now; self.isPlaying = false
                    case let .seek(seconds, duration):
                        self.elapsedBase = min(max(0, seconds), max(0, duration)); self.elapsedStamp = now
                    case .toggle, .next, .previous: break
                    }
                    if windowFlow && shownByKladovka { self.pinnedPlayback.hideWindow() }
                    // Keep one persistent reader rather than stopping/spawning
                    // a Perl process on the UI thread after every button press.
                    self.refreshPinnedMetadata()
                    return
                }
                if needsAcknowledgement {
                    outcome = "notConfirmed"
                    if windowFlow { giveUp("«Воспроизведение» нажато, но Яндекс Музыка не сообщила о старте музыки") }
                    self.controlError = tr("Яндекс Музыка не подтвердила команду", "Yandex Music did not confirm the command")
                    return
                }
                outcome = String(describing: result)
                if result == .cancelled { return }
                if result == .notAuthorized {
                    if windowFlow { giveUp("у Кладовки нет Универсального доступа, кнопку в окне нажать нельзя") }
                    self.controlError = tr("Для управления нужен Универсальный доступ", "Accessibility access is needed for playback controls")
                    return
                }
                if result == .notCurrent {
                    if windowFlow { giveUp("системой «Сейчас играет» управляет другой плеер") }
                    self.controlError = tr("Запусти трек в Яндекс Музыке — сейчас системой управляет другой плеер", "Start a track in Yandex Music — another player currently owns system controls")
                    return
                }
                // Retry only preparation; never reopen a running app or
                // repeat a command that may already have reached its player.
                guard result.canRetry, attempt + 1 < attempts else { break }
                do { try await self.pinnedPlayback.sleep(extendedReadiness ? 250_000_000 : delays[attempt]) }
                catch { return }
            }
            guard isCurrent() else { return }
            if windowFlow {
                giveUp(lastResult == .failed
                       ? "нажатие «Воспроизведение» в окне не удалось (ошибка Accessibility)"
                       : "в окне Яндекс Музыки не найдена кнопка «Воспроизведение» — плеер не загрузился")
                self.controlError = tr("Яндекс Музыка не начала играть — нажми ▶︎ в её окне", "Yandex Music did not start — press ▶︎ in its window")
                return
            }
            self.controlError = tr("Яндекс Музыка ещё не готова. Повтори запуск", "Yandex Music is not ready yet. Try again")
        }
    }

    private func cancelPinnedRequest() {
        pinnedCommandTask?.cancel()
        pinnedCommandTask = nil
        pinnedRequestID = nil
        isControllingPlayback = false
        controlStage = nil
    }

    private func sendFallback(_ c: Command) {
        guard !isStopped, allowsGlobalCommands else { return }
        if direct.send(c.rawValue) { return }
        if Prefs.bool(Prefs.mediaKeys) { MediaKeys.post(c.mediaKey) }
    }

    // MARK: Плеер

    /// Открыть то, что играет, или последний плеер. Пока музыка ни разу не играла — плеера нет,
    /// и ▶︎ работает как клавиша «Играть» на клавиатуре.
    func openPlayer() {
        guard !isStopped else { return }
        guard let id = playerToOpenBundleID else { togglePlayPause(); return }
        let ws = NSWorkspace.shared
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate()
        } else if let url = ws.urlForApplication(withBundleIdentifier: id) {
            ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// ▶︎ без трека: запускает запомненный плеер и просит его играть. Плеер появляется в «Сейчас играет»
    /// не сразу, поэтому «Играть» повторяем, пока ничего не заиграло. Окно плеера не открываем.
    func playOrOpen() {
        guard !isStopped else { return }
        if !allowsGlobalCommands {
            sendPinned(.play)
            return
        }
        if hasTrack { togglePlayPause(); return }
        guard let id = playerToOpenBundleID else { togglePlayPause(); return }
        let ws = NSWorkspace.shared
        if let url = ws.urlForApplication(withBundleIdentifier: id) {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false
            ws.openApplication(at: url, configuration: c)
        }
        let generation = sourceGeneration
        for delay in [1.5, 3.0, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { @MainActor in
                    guard let self, self.sourceGeneration == generation, !self.isPlaying else { return }
                    self.send(.play)
                }
            }
        }
    }

    private func notePlayer(_ pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid), let id = app.bundleIdentifier,
              id != player?.bundleID else { return }
        player = PlayerApp(bundleID: id, name: app.localizedName ?? id, icon: app.icon?.flattened(side: 64))
        UserDefaults.standard.set(id, forKey: Prefs.lastPlayer)
    }

    private func sourcePlayer() -> PlayerApp? {
        if let id = source.bundleID {
            return PlayerApp.installed(id) ?? PlayerApp(bundleID: id, name: source.title, icon: nil)
        }
        return Self.savedPlayer()
    }

    /// Electron helpers are accepted only when their actual enclosing app is
    /// the installed Yandex application, not by an untrusted bundle-ID prefix.
    private static func normalizedBundleID(_ pid: pid_t) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let identifier = app.bundleIdentifier
        guard let selected = MusicSource.yandex.bundleID, identifier != selected,
              let location = app.bundleURL?.resolvingSymlinksInPath(),
              let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: selected)?.resolvingSymlinksInPath()
        else { return identifier }
        if location.path.hasPrefix(installed.path + "/Contents/") { return selected }
        return identifier
    }

    /// Плеер, в котором музыка играла в прошлый раз. При первом запуске — никакого.
    private static func savedPlayer() -> PlayerApp? {
        UserDefaults.standard.string(forKey: Prefs.lastPlayer).flatMap(PlayerApp.installed)
    }
}

// MARK: - Прямой MediaRemote (до macOS 15.4 читает всё; команды работают и позже)

final class DirectMediaRemote {
    private typealias GetInfoFn = @convention(c) (DispatchQueue, @escaping @convention(block) (NSDictionary?) -> Void) -> Void
    private typealias IsPlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
    private typealias RegisterFn = @convention(c) (DispatchQueue) -> Void
    private typealias SendFn = @convention(c) (UInt32, NSDictionary?) -> Bool
    private typealias SetElapsedFn = @convention(c) (Double) -> Void
    private typealias GetPIDFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> Void

    private var getInfo: GetInfoFn?
    private var isPlaying: IsPlayingFn?
    private var registerFn: RegisterFn?
    private var sendFn: SendFn?
    private var setElapsedFn: SetElapsedFn?
    private var getPID: GetPIDFn?

    init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW) else { return }
        if let s = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") { getInfo = unsafeBitCast(s, to: GetInfoFn.self) }
        if let s = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") { isPlaying = unsafeBitCast(s, to: IsPlayingFn.self) }
        if let s = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications") { registerFn = unsafeBitCast(s, to: RegisterFn.self) }
        if let s = dlsym(h, "MRMediaRemoteSendCommand") { sendFn = unsafeBitCast(s, to: SendFn.self) }
        if let s = dlsym(h, "MRMediaRemoteSetElapsedTime") { setElapsedFn = unsafeBitCast(s, to: SetElapsedFn.self) }
        if let s = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID") { getPID = unsafeBitCast(s, to: GetPIDFn.self) }
    }

    func register() { registerFn?(DispatchQueue.main) }

    func fetch(_ completion: @escaping (NowPlaying?) -> Void) {
        guard let getInfo = getInfo else { completion(nil); return }
        let playingFn = isPlaying
        let pidFn = getPID
        getInfo(DispatchQueue.main) { dict in
            guard let d = dict as? [String: Any], !d.isEmpty else { completion(nil); return }
            var np = NowPlaying.from(mediaRemote: d)
            let finish = {
                if let playingFn {
                    playingFn(DispatchQueue.main) { p in
                        np.playing = p
                        completion(np)
                    }
                } else {
                    completion(np)
                }
            }
            if let pidFn {
                pidFn(DispatchQueue.main) { pid in
                    if pid > 0 { np.pid = pid }
                    finish()
                }
            } else {
                finish()
            }
        }
    }

    @discardableResult
    func send(_ cmd: UInt32) -> Bool { sendFn?(cmd, nil) ?? false }

    func setElapsed(_ t: Double) { setElapsedFn?(t) }
}

// MARK: - Perl-мост (macOS 15.4+)
// /usr/bin/perl — системный бинарник Apple, ему MediaRemote всё ещё отдаёт «Сейчас играет».
// Он загружает нашу libMediaRemoteBridge.dylib и печатает JSON-строки при каждом изменении.

final class PerlMediaBridge {
    let dylib: URL
    let targetBundleID: String?
    var onUpdate: ((NowPlaying?, UInt64?) -> Void)?
    var onExit: (() -> Void)?

    private var process: Process?
    private var buffer = Data()
    private var streamID: UUID?
    private let queue = DispatchQueue(label: "notchhub.media-bridge")

    private static let script = """
    use strict; use warnings; use DynaLoader;
    my ($path, $sym) = @ARGV;
    my $h = DynaLoader::dl_load_file($path, 0) or die "load failed: " . DynaLoader::dl_error();
    my $f = DynaLoader::dl_find_symbol($h, $sym) or die "symbol not found";
    DynaLoader::dl_install_xsub("main::bridge_entry", $f);
    bridge_entry();
    """

    init(dylib: URL, targetBundleID: String? = nil) {
        self.dylib = dylib
        self.targetBundleID = targetBundleID
    }

    static func dylibURL() -> URL? {
        var candidates: [URL] = []
        if let f = Bundle.main.privateFrameworksURL { candidates.append(f.appendingPathComponent("libMediaRemoteBridge.dylib")) }
        if let exe = Bundle.main.executableURL {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("libMediaRemoteBridge.dylib"))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func start() {
        stop()
        let stream = UUID()
        queue.sync { streamID = stream; buffer = Data() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", Self.script, dylib.path, "notchhub_stream"]
        var environment = ProcessInfo.processInfo.environment
        if let targetBundleID { environment["NOTCHHUB_TARGET_BUNDLE"] = targetBundleID }
        else { environment.removeValue(forKey: "NOTCHHUB_TARGET_BUNDLE") }
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.queue.async { self?.consume(d, stream: stream) }
        }
        p.terminationHandler = { [weak self] _ in
            self?.queue.async {
                guard let self, self.streamID == stream else { return }
                self.streamID = nil
                self.onExit?()
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            onExit?()
        }
    }

    func stop() {
        queue.sync { streamID = nil; buffer = Data() }
        if let p = process {
            p.terminationHandler = nil
            if p.isRunning { p.terminate() }
        }
        process = nil
    }

    private func consume(_ d: Data, stream: UUID) {
        guard streamID == stream else { return }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            onUpdate?(NowPlaying.from(json: obj), (obj["sequence"] as? NSNumber)?.uint64Value)
        }
    }

    /// Request a fresh snapshot without replacing the process or artwork cache.
    /// MediaService calls this only after accepting this helper's first payload.
    func refresh() {
        guard let process, process.isRunning else { return }
        _ = kill(process.processIdentifier, SIGUSR1)
    }

    func send(_ cmd: String, completion: @escaping (Bool) -> Void) {
        let path = dylib.path
        let target = targetBundleID
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            p.arguments = ["-e", Self.script, path, "notchhub_command"]
            var env = ProcessInfo.processInfo.environment
            env["NOTCHHUB_CMD"] = cmd
            if let target { env["NOTCHHUB_TARGET_BUNDLE"] = target }
            else { env.removeValue(forKey: "NOTCHHUB_TARGET_BUNDLE") }
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                p.waitUntilExit()
                completion(p.terminationStatus == 0)
            } catch {
                completion(false)
            }
        }
    }
}

// MARK: - Медиаклавиши (запасной вариант, нужен «Универсальный доступ»)

enum MediaKeys {
    static func post(_ key: Int32) {
        func event(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let state: Int32 = down ? 0xA : 0xB
            let data1 = Int((key << 16) | (state << 8))
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                               timestamp: 0, windowNumber: 0, context: nil,
                               subtype: 8, data1: data1, data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
        event(down: true)
        event(down: false)
    }
}
