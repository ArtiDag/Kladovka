import Foundation

private struct PlaybackFailure: Error { let message: String }

private func playbackRequire(_ value: Bool, _ message: String) throws {
    if !value { throw PlaybackFailure(message: message) }
}

@MainActor private func playbackEventually(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    throw PlaybackFailure(message: "Pinned playback operation did not settle")
}

private func playbackActionName(_ action: YandexPlaybackAction) -> String {
    switch action {
    case .play: return "play"
    case .pause: return "pause"
    case .toggle: return "toggle"
    case .previous: return "previous"
    case .next: return "next"
    case .seek: return "seek"
    }
}

/// The actual MediaService orchestration runs against delayed application and
/// controller replies. Nothing here launches an app, sends a key or uses AX.
@MainActor private final class PinnedPlaybackStub {
    struct PendingSend {
        let action: YandexPlaybackAction
        let canCommit: @MainActor () -> Bool
        let reply: CheckedContinuation<YandexPlaybackResult, Never>
    }
    var running: Bool
    var launchResult = true
    var launchCount = 0
    var holdLaunch = false
    var holdSend = false
    var pendingLaunches: [CheckedContinuation<Bool, Never>] = []
    var pendingSends: [PendingSend] = []
    var sent: [YandexPlaybackAction] = []
    var committed: [YandexPlaybackAction] = []
    var outcomes: [YandexPlaybackResult] = []
    var sleeps: [UInt64] = []
    var onSleep: (@MainActor () -> Void)?
    var autoAcknowledge = true
    var onPerformed: (@MainActor (YandexPlaybackAction) -> Void)?
    var events: [String] = []

    init(running: Bool = true) { self.running = running }

    var operations: PinnedPlaybackOperations {
        PinnedPlaybackOperations(isRunning: { self.running }, launchInBackground: {
            self.events.append("launch")
            self.launchCount += 1
            let ok: Bool
            if self.holdLaunch {
                ok = await withCheckedContinuation { self.pendingLaunches.append($0) }
            } else { ok = self.launchResult }
            if ok { self.running = true }
            return ok
        }, send: { action, canCommit in
            self.events.append("send:" + playbackActionName(action))
            self.sent.append(action)
            let result: YandexPlaybackResult
            if self.holdSend {
                result = await withCheckedContinuation {
                    self.pendingSends.append(PendingSend(action: action, canCommit: canCommit, reply: $0))
                }
            } else { result = self.outcomes.isEmpty ? (self.running ? .performed : .notReady) : self.outcomes.removeFirst() }
            guard canCommit() else { return .cancelled }
            if result.succeeded { self.committed.append(action) }
            if result == .performed && self.autoAcknowledge { self.onPerformed?(action) }
            return result
        }, sleep: { delay in
            try Task.checkCancellation()
            self.sleeps.append(delay)
            self.onSleep?()
            await Task.yield()
            try Task.checkCancellation()
        })
    }

    func finishLaunch(_ result: Bool) {
        let replies = pendingLaunches; pendingLaunches.removeAll()
        replies.forEach { $0.resume(returning: result) }
    }
    func finishSend(_ result: YandexPlaybackResult) {
        let replies = pendingSends; pendingSends.removeAll()
        replies.forEach { $0.reply.resume(returning: result) }
    }
    func finishOneSend(at index: Int, _ result: YandexPlaybackResult) {
        pendingSends.remove(at: index).reply.resume(returning: result)
    }
    func finishAll() { finishLaunch(false); finishSend(.cancelled) }

}

@MainActor enum PlaybackRegressionChecks {
    private static func snapshot(playing: Bool = false) -> NowPlaying {
        var snapshot = NowPlaying()
        snapshot.title = "Retained selected track"
        snapshot.artist = "Selected artist"
        snapshot.sourceBundleID = MusicSource.yandex.bundleID
        snapshot.playing = playing; snapshot.rate = playing ? 1 : 0
        snapshot.duration = 240; snapshot.elapsed = 30
        return snapshot
    }

    private static func model(_ stub: PinnedPlaybackStub, playing: Bool = false) -> MediaService {
        let media = MediaService(automaticallyStart: false, source: .yandex, pinnedPlayback: stub.operations)
        media.applySnapshot(snapshot(playing: playing))
        stub.onPerformed = { [weak media] action in
            guard let media else { return }
            var observed = snapshot(playing: media.isPlaying)
            observed.title = media.title.isEmpty ? observed.title : media.title
            observed.artist = media.artist.isEmpty ? observed.artist : media.artist
            observed.elapsed = media.elapsed(at: Date())
            switch action {
            case .play: observed.playing = true; observed.rate = 1
            case .pause: observed.playing = false; observed.rate = 0
            case .toggle: observed.playing = !media.isPlaying; observed.rate = media.isPlaying ? 0 : 1
            case .next: observed.title = "Acknowledged next track"; observed.elapsed = 0
            case .previous: observed.title = "Acknowledged previous track"; observed.elapsed = 0
            case let .seek(seconds, _): observed.elapsed = seconds
            }
            // Simulate the selected player's actual published state, not merely
            // a successful AX delivery. The service must observe this change.
            media.applySnapshot(observed)
        }
        return media
    }

    static func pinnedLifecycle() async throws {
        // A cached track must not make Play skip application launch.
        do {
            let stub = PinnedPlaybackStub(running: false)
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            try playbackRequire(media.hasTrack, "Cold-launch fixture has no retained track")
            media.togglePlayPause()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.launchCount == 1 && stub.running,
                                "Play with a retained track did not open the missing selected app")
            try playbackRequire(stub.sent.map(playbackActionName) == ["play"]
                                && stub.committed.count == 1,
                                "Starting playback used a toggle or duplicated the accepted Play")
            try playbackRequire(!media.allowsGlobalCommands, "Cold launch enabled global playback commands")
        }

        do {
            let stub = PinnedPlaybackStub(running: false)
            stub.launchResult = false
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { stub.launchCount > 0 && !media.isControllingPlayback }
            try playbackRequire(stub.sent.isEmpty && media.controlError != nil,
                                "A failed application launch still sent control commands or hid its failure")
        }

        // A running player may be temporarily absent from MediaRemote. This
        // can be retried without opening or activating its window.
        do {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [.notReady, .performed]
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { stub.sent.count >= 2 && !media.isControllingPlayback }
            try playbackRequire(stub.launchCount == 0 && stub.sent.count == 2,
                                "A running player was opened or activated during a background readiness retry")
            try playbackRequire(stub.sent.allSatisfy { playbackActionName($0) == "play" },
                                "Background readiness retried a non-idempotent Toggle")
        }

        // An unready app must settle instead of polling forever or freezing UI.
        do {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [.notReady, .notReady, .notReady, .notReady]
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count <= 3 && stub.sleeps.count <= 2 && stub.launchCount == 0,
                                "Background player readiness was unbounded or launched a running app")
            try playbackRequire(stub.committed.isEmpty && media.controlError != nil,
                                "Failed readiness was reported as successful playback")
        }

        // Playback intent is explicit even if system metadata updates slowly.
        do {
            let stub = PinnedPlaybackStub()
            let media = model(stub, playing: true)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.map(playbackActionName) == ["pause"],
                                "Pause from the card used a stale-state-sensitive Toggle")
        }

        // Rapid clicks cannot create concurrent searches or flip playback twice.
        do {
            let stub = PinnedPlaybackStub()
            stub.holdSend = true
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            for _ in 0..<6 { media.togglePlayPause() }
            try await playbackEventually { !stub.pendingSends.isEmpty }
            for _ in 0..<5 { await Task.yield() }
            try playbackRequire(media.isControllingPlayback && stub.sent.count == 1,
                                "Rapid Play presses spawned concurrent native control searches")
            stub.finishSend(.performed)
            try await playbackEventually { !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && stub.committed.count == 1 && stub.launchCount == 0,
                                "A duplicate Play remained queued after the first completed")
        }

        // A mode change revokes an already prepared native action before commit.
        do {
            let stub = PinnedPlaybackStub()
            stub.holdSend = true
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { !stub.pendingSends.isEmpty }
            media.setSource(.automatic)
            try playbackRequire(!stub.pendingSends[0].canCommit(),
                                "A source switch left the previous prepared action authorized")
            stub.finishSend(.performed)
            try await playbackEventually { !media.isControllingPlayback }
            try playbackRequire(stub.committed.isEmpty && media.controlError == nil && media.source == .automatic,
                                "A previous-source action committed or overwrote current UI state")
        }

        do {
            let stub = PinnedPlaybackStub()
            stub.holdSend = true
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { stub.pendingSends.count == 1 }
            media.setSource(.automatic)
            media.setSource(.yandex)
            media.togglePlayPause()
            try await playbackEventually { stub.pendingSends.count == 2 }
            stub.finishOneSend(at: 0, .performed)
            for _ in 0..<8 { await Task.yield() }
            try playbackRequire(media.isControllingPlayback && stub.pendingSends.count == 1
                                && stub.committed.isEmpty,
                                "An old operation cleared the new generation's busy state or committed after returning to Yandex")
            stub.finishSend(.performed)
            try await playbackEventually { !media.isControllingPlayback }
            try playbackRequire(stub.committed.count == 1,
                                "The current operation was lost when the cancelled operation completed")
        }

        // Stopping or switching while application launch is delayed cannot play later.
        for stop in [false, true] {
            let stub = PinnedPlaybackStub(running: false)
            stub.holdLaunch = true
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { !stub.pendingLaunches.isEmpty }
            if stop { media.stop() } else { media.setSource(.automatic) }
            stub.finishLaunch(true)
            for _ in 0..<8 { await Task.yield() }
            try playbackRequire(stub.sent.isEmpty && !media.isControllingPlayback,
                                "A cancelled application launch sent delayed playback commands")
        }

        // A failed step action must never be repeated and skip multiple tracks.
        do {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [.failed]
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.next()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.map(playbackActionName) == ["next"] && stub.launchCount == 0,
                                "Next was implicitly retried or opened an unrelated recovery flow")
        }

        // A transport error may arrive after the application received a click.
        // Repeating that ambiguous operation could pause or skip unexpectedly.
        for result in [YandexPlaybackResult.failed, .unconfirmed, .notAuthorized, .notCurrent] {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [result]
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            media.togglePlayPause()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && stub.launchCount == 0,
                                "An ambiguous/failed control commit was repeated as a readiness retry")
            if result == .unconfirmed {
                try playbackRequire(stub.sleeps.reduce(UInt64(0), +) <= 4_600_000_000,
                                    "An unconfirmed native action waited without a bounded metadata acknowledgement")
            } else {
                try playbackRequire(stub.sleeps.isEmpty,
                                    "A definite native failure entered the readiness retry loop")
            }
            try playbackRequire(media.controlError != nil,
                                "An unconfirmed native action was presented as successful playback")
        }

        do {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [.unconfirmed]
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            stub.onSleep = { [weak media] in media?.applySnapshot(snapshot(playing: true)) }
            media.togglePlayPause()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && media.isPlaying && media.controlError == nil,
                                "Fresh selected-source metadata did not acknowledge the one dispatched Play")
        }

        do {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [.unconfirmed]
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            // This position already matches before the attempted seek. Without
            // a newer snapshot it cannot prove that an ambiguous commit worked.
            media.seek(to: 30)
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && media.controlError != nil,
                                "Unchanged stale position falsely confirmed an ambiguous native seek")
        }

    }

    static func pinnedBackgroundAndAcknowledgement() async throws {
        // A closed, hidden, covered or off-space window is irrelevant to the
        // dedicated background transport. A running app must never be opened
        // or activated by any transport button, including a paused Play.
        let runningActions: [YandexPlaybackAction] = [.play, .pause, .next, .previous,
            .seek(seconds: 90, duration: 240)]
        for action in runningActions {
            let stub = PinnedPlaybackStub()
            let media = model(stub, playing: action == .pause)
            defer { media.stop(); stub.finishAll() }
            request(action, on: media)
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.launchCount == 0 && stub.sent == [action]
                                && media.controlError == nil,
                                "A running hidden player's transport action opened its window or failed to observe playback")
            try playbackRequire(stub.events.allSatisfy { $0.hasPrefix("send:") },
                                "Background playback consulted or changed a foreground window")
        }

        // NotReady guarantees that no native command has been dispatched. Even
        // Next/Previous may retry this readiness state without opening a window;
        // accepted or ambiguous actions below must never be repeated.
        for action in runningActions {
            let stub = PinnedPlaybackStub()
            stub.outcomes = [.notReady, .performed]
            let media = model(stub, playing: action == .pause)
            defer { media.stop(); stub.finishAll() }
            request(action, on: media)
            try await playbackEventually { stub.sent.count >= 2 && !media.isControllingPlayback }
            try playbackRequire(stub.launchCount == 0 && stub.sent == [action, action]
                                && stub.committed.count == 1 && media.controlError == nil,
                                "A background readiness retry activated the app or committed more than one action")
        }

        // A native reply says that a message was accepted, not that the music
        // actually changed. All accepted result types need a fresh effect.
        for result in [YandexPlaybackResult.performed, .unconfirmed, .unchanged] {
            for action in [YandexPlaybackAction.next, .previous, .seek(seconds: 30, duration: 240), .play] {
                let stub = PinnedPlaybackStub()
                stub.autoAcknowledge = false
                stub.outcomes = [result]
                let media = model(stub)
                defer { media.stop(); stub.finishAll() }
                switch action {
                case .next: media.next()
                case .previous: media.previous()
                case let .seek(seconds, _): media.seek(to: seconds)
                default: media.togglePlayPause()
                }
                try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
                try playbackRequire(stub.sent.count == 1 && stub.launchCount == 0 && stub.sleeps.reduce(UInt64(0), +) <= 4_600_000_000,
                                    "Accepted-but-ineffective playback was dispatched again or waited without a bound")
                try playbackRequire(media.controlError != nil && !media.isPlaying,
                                    "A delivery reply without observed playback was presented as successful music control")
            }
        }

        // Even a fresh packet cannot confirm Next when its actual track and
        // position are unchanged. A failed step must not silently skip twice.
        do {
            let stub = PinnedPlaybackStub()
            stub.autoAcknowledge = false
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            stub.onSleep = { [weak media] in media?.applySnapshot(snapshot()) }
            media.next()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && media.controlError != nil,
                                "A fresh but unchanged player packet falsely acknowledged a track change")
        }

        // Previous legitimately restarts this same song. This is observable
        // through a fresh elapsed-time reset even when the title is unchanged.
        do {
            let stub = PinnedPlaybackStub()
            stub.autoAcknowledge = false
            let media = model(stub)
            defer { media.stop(); stub.finishAll() }
            stub.onSleep = { [weak media] in
                var restarted = snapshot()
                restarted.elapsed = 0
                media?.applySnapshot(restarted)
            }
            media.previous()
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && media.controlError == nil && media.elapsed(at: Date()) < 1.5,
                                "A confirmed restart of the same track was rejected or repeated")
        }

        // A sparse fresh packet can retain old state, but cannot prove that
        // Play/Pause or Seek produced it. Their own fields must be observed.
        for seek in [false, true] {
            let stub = PinnedPlaybackStub()
            stub.autoAcknowledge = false
            let media = model(stub, playing: !seek)
            defer { media.stop(); stub.finishAll() }
            stub.onSleep = { [weak media] in
                var sparse = snapshot(playing: false)
                sparse.playing = nil; sparse.rateProvided = false; sparse.elapsedProvided = false
                media?.applySnapshot(sparse)
            }
            if seek { media.seek(to: 30) } else { media.playOrOpen() }
            try await playbackEventually { !stub.sent.isEmpty && !media.isControllingPlayback }
            try playbackRequire(stub.sent.count == 1 && media.controlError != nil,
                                "Sparse metadata falsely acknowledged retained playback or position fields")
        }
    }

    static func coldBackgroundLaunchPolicy() async throws {
        // Cold transport keys are not implicit application launches. Only an
        // explicit Play request is allowed to start Yandex in the background.
        for action in [YandexPlaybackAction.pause, .next, .previous, .seek(seconds: 90, duration: 240)] {
            let stub = PinnedPlaybackStub(running: false)
            let media = model(stub, playing: action == .pause)
            defer { media.stop(); stub.finishAll() }
            request(action, on: media)
            try await playbackEventually { media.controlError != nil && !media.isControllingPlayback }
            try playbackRequire(stub.launchCount == 0 && stub.sent.isEmpty && stub.committed.isEmpty,
                                "A cold non-Play transport action launched or controlled an unrelated/global player")
            try playbackRequire(!media.allowsGlobalCommands && media.commandTargetBundleID == MusicSource.yandex.bundleID,
                                "A cold selected-player action enabled a global fallback")
        }

        let stub = PinnedPlaybackStub(running: false)
        stub.holdLaunch = true
        let media = model(stub)
        defer { media.stop(); stub.finishAll() }
        for _ in 0..<6 { media.playOrOpen() }
        try await playbackEventually { !stub.pendingLaunches.isEmpty }
        try playbackRequire(stub.launchCount == 1 && stub.sent.isEmpty && media.isControllingPlayback,
                            "Rapid explicit Play requests launched the selected app multiple times")
        stub.finishLaunch(true)
        try await playbackEventually { !media.isControllingPlayback }
        try playbackRequire(stub.launchCount == 1 && stub.sent == [.play] && stub.committed.count == 1
                            && media.controlError == nil,
                            "Cold explicit Play did not launch once and observe one selected-player playback change")
    }

    private static func request(_ action: YandexPlaybackAction, on media: MediaService) {
        switch action {
        case .play: media.playOrOpen()
        case .pause, .toggle: media.togglePlayPause()
        case .previous: media.previous()
        case .next: media.next()
        case let .seek(seconds, _): media.seek(to: seconds)
        }
    }
}
