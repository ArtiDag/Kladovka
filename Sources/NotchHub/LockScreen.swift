import AppKit
import Combine
import SwiftUI

struct LockScreenVisibility {
    var locked: Bool
    var sessionActive: Bool
    var displayAwake: Bool
    var enabled: Bool
    var hasContent: Bool
    var shouldShow: Bool { locked && sessionActive && displayAwake && enabled && hasContent }
}

struct LockScreenLayout {
    let screen: CGRect
    var compact: Bool { screen.height < 700 }
    var playerHeight: CGFloat { compact ? 136 : 164 }

    /// Нижняя область — для аватара, пароля и Touch ID.
    private var loginSpace: CGFloat { max(160, min(240, screen.height * 0.23)) }

    /// Сколько напоминаний поместится, не задев ни вход, ни часы.
    func alertRows(_ count: Int, player: Bool, timer: Bool, awake: Bool) -> Int {
        var rows = min(count, 3)
        while rows > 0, size(player: player, timer: timer, awake: awake, alerts: rows).height > screen.height - loginSpace - 100 { rows -= 1 }
        return rows
    }

    func size(player: Bool, timer: Bool, awake: Bool, alerts: Int = 0, preview: Bool = false) -> CGSize {
        let heights: [CGFloat] = (Array(repeating: 52, count: alerts) + [player ? playerHeight : 0, timer ? 52 : 0, awake ? 44 : 0]).filter { $0 > 0 }
        let content = heights.reduce(0, +) + CGFloat(max(heights.count - 1, 0)) * 10
        return CGSize(width: min(360, max(screen.width - 40, 240)), height: content + 24 + (preview ? 28 : 0))
    }

    func frame(size: CGSize) -> CGRect {
        return CGRect(x: screen.midX - size.width / 2, y: screen.minY + loginSpace,
                      width: size.width, height: size.height)
    }
}

struct LockScreenSnapshot {
    var title = ""
    var subtitle = ""
    var artwork: NSImage?
    var playing = false
    var duration: Double = 0
    var elapsed: Double = 0
    var timerRemaining: Double?
    var timerFraction: Double = 1
    var timerPaused = false
    var awake = false
    var alerts: [Alert] = []
    var hasPlayer: Bool { !title.isEmpty }
    var hasContent: Bool { hasPlayer || timerRemaining != nil || awake || !alerts.isEmpty }

    struct Alert: Identifiable, Equatable {
        var id: String
        var title: String
        var subtitle: String
        var meeting = false
    }
    /// Экран видят все, кто рядом: текст можно скрыть, тогда остаётся только «Напоминание».
    static func alerts(_ pending: [PendingAlert], rows: Int, showsText: Bool, now: Date) -> [Alert] {
        guard rows > 0 else { return [] }
        var list = pending.prefix(rows).map { a in
            let kind = a.source == .meeting ? tr("Встреча", "Meeting") : tr("Напоминание", "Reminder")
            return Alert(id: a.id, title: showsText || a.source == .timer ? a.title : kind, subtitle: a.source == .meeting || a.source == .timer ? a.subtitle(at: now) : a.allDay ? tr("Сегодня", "Today") : ReminderParser.label(a.date), meeting: a.source == .meeting)
        }
        if pending.count > rows { list[rows - 1].subtitle += tr(" · ещё \(pending.count - rows)", " · \(pending.count - rows) more") }
        return list
    }

    static var demo: Self {
        Self(title: tr("Название трека", "Track title"), subtitle: tr("Исполнитель", "Artist"),
             playing: true, duration: 210, elapsed: 45, timerRemaining: 25 * 60,
             alerts: [Alert(id: "demo", title: tr("Позвонить в сервис", "Call the service"), subtitle: tr("сегодня в 15:00", "today at 3:00 PM"))])
    }
}

struct LockScreenActions {
    var previous: () -> Void = {}
    var togglePlayback: () -> Void = {}
    var next: () -> Void = {}
    var seek: (Double) -> Void = { _ in }
    var toggleTimer: () -> Void = {}
    var stopTimer: () -> Void = {}
    var stopAwake: () -> Void = {}
    var expandArtwork: () -> Void = {}
}

struct LockScreenCards: View {
    let snapshot: LockScreenSnapshot
    var compact = false
    var canExpandArtwork = false
    var actions = LockScreenActions()

    var body: some View {
        VStack(spacing: 10) {
            ForEach(snapshot.alerts) { alert in
                HStack(spacing: 10) {
                    Image(systemName: alert.meeting ? "calendar" : "bell.fill").font(.system(size: TextSize.regular, weight: .semibold))
                        .foregroundStyle(alert.meeting ? Color.white : Theme.orange).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title).font(.system(size: TextSize.regular, weight: .semibold))
                        Text(alert.subtitle).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).frame(height: 52)
                .modifier(LockCardGlass())
                .accessibilityElement(children: .combine)
            }
            if snapshot.hasPlayer { player }
            if snapshot.awake {
                HStack {
                    Image(systemName: "cup.and.saucer.fill").foregroundStyle(.white)
                    Text(tr("Не выключать экран", "Keep display awake")).font(.system(size: TextSize.body, weight: .medium))
                    Spacer()
                    control("xmark", label: tr("Выключить режим", "Turn off"), action: actions.stopAwake)
                }
                .padding(.horizontal, 14).frame(height: 44)
                .modifier(LockCardGlass())
            }
            if let remaining = snapshot.timerRemaining {
                HStack(spacing: 10) {
                    MiniRing(fraction: snapshot.timerFraction, color: Theme.orange).frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tr("Таймер", "Timer")).font(.system(size: TextSize.small, weight: .medium))
                        if snapshot.timerPaused {
                            Text(tr("На паузе", "Paused")).font(.system(size: TextSize.small)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Text(Fmt.clock(remaining)).font(.system(size: TextSize.display, weight: .medium, design: .rounded))
                        .monospacedDigit().foregroundStyle(.white)
                    control(snapshot.timerPaused ? "play.fill" : "pause.fill",
                            label: snapshot.timerPaused ? tr("Продолжить таймер", "Resume timer") : tr("Пауза таймера", "Pause timer"),
                            action: actions.toggleTimer)
                    control("xmark", label: tr("Остановить таймер", "Stop timer"), action: actions.stopTimer)
                }
                .padding(.horizontal, 14).frame(height: 52)
                .modifier(LockCardGlass())
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var player: some View {
        VStack(spacing: compact ? 8 : 12) {
            HStack(spacing: 12) {
                Button(action: actions.expandArtwork) {
                    Group {
                        if let art = snapshot.artwork {
                            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Theme.fill.overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
                        }
                    }
                    .frame(width: compact ? 38 : 46, height: compact ? 38 : 46)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.medium))
                }
                .buttonStyle(.plain)
                .disabled(!canExpandArtwork)
                .help(tr("Развернуть обложку", "Expand artwork"))
                .accessibilityLabel(tr("Развернуть обложку", "Expand artwork"))
                VStack(alignment: .leading, spacing: 3) {
                    Text(snapshot.title).font(.system(size: TextSize.regular, weight: .semibold)).lineLimit(1)
                    Text(snapshot.subtitle).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if snapshot.playing { EqualizerBars(color: Theme.music).frame(width: 16, height: 12) }
            }
            if snapshot.duration > 0 {
                HStack(spacing: 8) {
                    Text(Fmt.clock(snapshot.elapsed))
                    SeekBar(fraction: snapshot.elapsed / snapshot.duration, tint: .white) { fraction in
                        actions.seek(fraction * snapshot.duration)
                    }
                    .frame(height: 12)
                    Text("-" + Fmt.clock(max(snapshot.duration - snapshot.elapsed, 0)))
                }
                .font(.system(size: TextSize.small)).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 24) {
                control("backward.fill", label: tr("Предыдущий трек", "Previous track"), action: actions.previous)
                control(snapshot.playing ? "pause.fill" : "play.fill", label: snapshot.playing ? tr("Пауза", "Pause") : tr("Играть", "Play"),
                        size: TextSize.display, action: actions.togglePlayback)
                control("forward.fill", label: tr("Следующий трек", "Next track"), action: actions.next)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: compact ? 136 : 164)
        .modifier(LockCardGlass())
    }

    private func control(_ symbol: String, label: String, size: CGFloat = TextSize.body, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
    }
}

/// A separate listening view. Returning to the cards also reveals the system login controls.
struct LockScreenArtworkView: View {
    let snapshot: LockScreenSnapshot
    let date: Date
    var actions = LockScreenActions()
    var close: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Button(action: close) {
                ZStack {
                Color.black
                if let artwork = snapshot.artwork {
                    Image(nsImage: artwork).resizable().interpolation(.high).scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped().blur(radius: 48, opaque: true).scaleEffect(1.08)
                }
                Color.black.opacity(0.15)
                LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0),
                                       .init(color: .black.opacity(0.2), location: 0.22),
                                       .init(color: .black.opacity(0.1), location: 0.4),
                                       .init(color: .black.opacity(0.65), location: 0.65),
                                       .init(color: .black.opacity(0.88), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                }
                .frame(width: geometry.size.width, height: geometry.size.height).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Вернуться к экрану блокировки", "Return to the lock screen"))
                VStack(spacing: 8) {
                    Text(date, format: .dateTime.weekday(.wide).day().month(.wide).locale(Lang.locale))
                        .font(.system(size: TextSize.large, weight: .medium))
                        .onTapGesture(perform: close)
                    Text(date, style: .time)
                        .font(.system(size: geometry.size.height < 700 ? 42 : 64, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .onTapGesture(perform: close)
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 14) {
                        Text(snapshot.title).font(.system(size: TextSize.display, weight: .semibold)).lineLimit(2).onTapGesture(perform: close)
                        Text(snapshot.subtitle).font(.system(size: TextSize.large)).foregroundStyle(Theme.text).lineLimit(1).onTapGesture(perform: close)
                        if snapshot.duration > 0 {
                            HStack(spacing: 12) {
                                Text(Fmt.clock(snapshot.elapsed)).onTapGesture(perform: close)
                                SeekBar(fraction: snapshot.elapsed / snapshot.duration, tint: .white) {
                                    actions.seek($0 * snapshot.duration)
                                }.frame(height: 20)
                                Text("-" + Fmt.clock(max(0, snapshot.duration - snapshot.elapsed))).onTapGesture(perform: close)
                            }.font(.system(size: TextSize.small)).monospacedDigit()
                        }
                        HStack(spacing: 40) {
                            Spacer()
                            playbackButton("backward.fill", label: tr("Предыдущий трек", "Previous track"), action: actions.previous)
                            playbackButton(snapshot.playing ? "pause.fill" : "play.fill",
                                           label: snapshot.playing ? tr("Пауза", "Pause") : tr("Играть", "Play"),
                                           size: 34, action: actions.togglePlayback)
                            playbackButton("forward.fill", label: tr("Следующий трек", "Next track"), action: actions.next)
                            Spacer()
                        }
                    }
                    .frame(maxWidth: 540)
                    Button(action: close) {
                        Label(tr("К экрану блокировки", "Back to lock screen"), systemImage: "chevron.down")
                            .font(.system(size: TextSize.body, weight: .medium))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(.top, 18)
                }
                .padding(.horizontal, 32).padding(.top, 30).padding(.bottom, 40)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped().foregroundStyle(.white)
        }
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Lang.locale)
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    private func playbackButton(_ symbol: String, label: String, size: CGFloat = TextSize.display,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .frame(width: 52, height: 52).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
    }
}

/// Clear Liquid Glass retains the wallpaper instead of adding a dark frosted fill.
/// Apply to each card separately so the effect stays behind its artwork and controls.
private struct LockCardGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.clear, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        } else {
            content.background {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Theme.fillStrong, lineWidth: 0.7))
            }
        }
    }
}

struct LiveLockScreenView: View {
    @ObservedObject var media: MediaService
    @ObservedObject var timer: FocusTimer
    @ObservedObject var awake: StayAwakeService
    @ObservedObject var alerts: AlertCenter
    var alertRows = 0
    let compact: Bool
    var preview = false
    var close: () -> Void = {}
    var artworkExpanded = false
    var expandArtwork: () -> Void = {}
    var collapseArtwork: () -> Void = {}
    @AppStorage(Prefs.lockScreenPlayer) private var showPlayer = true
    @AppStorage(Prefs.lockScreenTimer) private var showTimer = true
    @AppStorage(Prefs.lockScreenAlertText) private var showText = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let live = LockScreenSnapshot(
                title: showPlayer && media.hasTrack ? media.title : "", subtitle: media.displaySubtitle,
                artwork: media.artwork, playing: media.isPlaying, duration: media.duration, elapsed: media.elapsed(at: context.date),
                timerRemaining: showTimer && timer.isRunning ? timer.remaining(at: context.date) : nil,
                timerFraction: 1 - timer.progress(at: context.date), timerPaused: timer.isPaused, awake: awake.isActive,
                alerts: LockScreenSnapshot.alerts(alerts.pending, rows: alertRows, showsText: showText, now: context.date))
            let demo = preview && !live.hasContent
            let actions = LockScreenActions(previous: { media.previous() }, togglePlayback: { media.togglePlayPause() },
                                           next: { media.next() }, seek: { media.seek(to: $0) },
                                           toggleTimer: { timer.togglePause() }, stopTimer: { timer.stop() },
                                           stopAwake: { awake.stop() }, expandArtwork: expandArtwork)
            if artworkExpanded && live.hasPlayer {
                LockScreenArtworkView(snapshot: live, date: context.date, actions: actions, close: collapseArtwork)
            } else {
            VStack(spacing: 8) {
                if preview {
                    HStack {
                        Text(demo ? tr("Предпросмотр · пример", "Preview · sample") : tr("Предпросмотр", "Preview"))
                            .font(.system(size: TextSize.small)).foregroundStyle(.secondary)
                        Spacer()
                        Button(action: close) { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(tr("Закрыть предпросмотр", "Close preview"))
                    }.frame(height: 20)
                }
                LockScreenCards(snapshot: demo ? .demo : live, compact: compact,
                                canExpandArtwork: !demo && live.artwork != nil, actions: actions)
                    .disabled(demo)
            }
            .padding(12)
            }
        }
        // The NSPanel changes bounds at the same time. Animating the outgoing
        // compact layout in full-screen bounds causes a visible jump.
        .transaction { $0.animation = nil }
        .environment(\.colorScheme, .dark)
    }
}

final class LockScreenPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class LockScreenController {
    private struct ViewConfiguration: Equatable {
        var compact: Bool
        var preview: Bool
        var expanded: Bool
        var alertRows: Int
        var language: String
    }
    private let model: AppModel
    private var panel: LockScreenPanel?
    private var previewPanel: LockScreenPanel?
    private var panelConfiguration: ViewConfiguration?
    private var previewConfiguration: ViewConfiguration?
    private var previewWork: DispatchWorkItem?
    private var distributedObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var changes: AnyCancellable?
    private var reconcileTimer: Timer?
    private var repairWork: [DispatchWorkItem] = []
    private let space = LockScreenSpace()
    private var lastPresentationError: String?
    private var nextReassert = Date.distantPast
    private var artworkExpanded = false
    private var previewArtworkExpanded = false
    private(set) var isLocked = false
    private var sessionActive = true
    private var displayAwake = true
    var onLockChanged: ((Bool) -> Void)?

    init(model: AppModel) { self.model = model }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributedObservers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.setLocked(locked)
                    if locked { self?.scheduleRepairs() }
                }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    // Потеря активности бывает и при блокировке, не только при смене пользователя.
                    // Решаем по принадлежности консольной сессии, а не по самому уведомлению.
                    self.reconcileSession()
                }
            })
        }
        for (name, awake) in [(NSWorkspace.screensDidSleepNotification, false), (NSWorkspace.screensDidWakeNotification, true)] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.displayAwake = awake
                    self?.reconcileSession()
                    if awake { self?.scheduleRepairs() }
                }
            })
        }
        changes = Publishers.MergeMany([model.media.objectWillChange, model.timer.objectWillChange, model.stayAwake.objectWillChange, model.alerts.objectWillChange])
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.refresh() } }
        if !space.isAvailable {
            model.lockScreenError = tr("Эта версия macOS не поддерживает карточки на экране блокировки.",
                                       "Lock screen cards are not supported on this version of macOS.")
            Log.write("LockScreen: SkyLight symbols unavailable")
        }
        Log.write("LockScreen: started, backendAvailable=\(space.isAvailable)")
        // Distributed notifications are hints. Poll the actual session too: a missed event
        // must not leave cards invisible (or visible on the desktop after unlocking).
        reconcileSession()
        let poll = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reconcileSession() }
        }
        reconcileTimer = poll
        RunLoop.main.add(poll, forMode: .common)
    }

    func stop() {
        distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        distributedObservers = []; workspaceObservers = []
        changes?.cancel(); changes = nil
        reconcileTimer?.invalidate(); reconcileTimer = nil
        hideLockSurface(); hidePreview()
    }

    private func setLocked(_ locked: Bool) {
        let changed = isLocked != locked
        isLocked = locked
        if changed && locked { hidePreview() }
        if changed {
            Log.write("LockScreen: locked=\(locked), console=\(sessionActive), displayAwake=\(displayAwake)")
            onLockChanged?(locked)
        }
        refresh()
        if changed && locked { scheduleRepairs() }
    }

    private func reconcileSession() {
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            sessionActive = session[kCGSessionOnConsoleKey as String] as? Bool ?? sessionActive
            // The lock key is absent in an unlocked session.
            setLocked(session["CGSSessionScreenIsLocked"] as? Bool ?? false)
        } else {
            refresh()
        }
        // Keep the five-second backstop for a hidden/failed surface, not for an
        // already visible one. Successful lock/wake repairs are bounded below.
        if isLocked, let panel, (!panel.isVisible || lastPresentationError != nil), Date() >= nextReassert {
            nextReassert = Date().addingTimeInterval(5)
            reassertSpace()
        }
    }

    private func scheduleRepairs() {
        repairWork.forEach { $0.cancel() }
        repairWork = []
        guard isLocked else { return }
        // loginwindow rebuilds Spaces shortly after sending lock/wake notifications.
        for delay in [0.12, 0.35, 0.8, 1.5, 2.0] {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.reassertSpace() }
            }
            repairWork.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func reassertSpace() {
        guard isLocked, sessionActive, displayAwake, Prefs.bool(Prefs.lockScreenEnabled), let panel else { return }
        presentInLockSpace(panel, force: true)
    }

    private func presentInLockSpace(_ panel: LockScreenPanel, force: Bool = false) {
        let needsOrdering = force || !panel.isVisible || lastPresentationError != nil
        if space.present(windowNumber: panel.windowNumber, force: force) {
            if lastPresentationError != nil { Log.write("LockScreen: Space setup recovered") }
            lastPresentationError = nil
            if model.lockScreenError != nil { model.lockScreenError = nil }
            if needsOrdering { panel.orderFrontRegardless() }
        } else {
            let reason = space.lastError ?? "Unknown Space error"
            if reason != lastPresentationError { Log.write("LockScreen: \(reason)"); lastPresentationError = reason }
            let message = tr("Не удалось показать карточки на экране блокировки. Подробности — в журнале Кладовки.",
                             "Could not show lock screen cards. Details are in the Kladovka log.")
            if model.lockScreenError != message { model.lockScreenError = message }
            panel.orderOut(nil)
        }
    }

    func refresh() {
        guard !model.captureOverlaysHidden else {
            hideLockSurface()
            hidePreview()
            return
        }
        let visibility = LockScreenVisibility(locked: isLocked, sessionActive: sessionActive, displayAwake: displayAwake,
                                              enabled: Prefs.bool(Prefs.lockScreenEnabled),
                                              hasContent: hasPlayer || hasTimer || model.stayAwake.isActive || alertCount > 0)
        guard visibility.shouldShow else {
            hideLockSurface()
            if previewPanel != nil && !isLocked { place(preview: true) }
            return
        }
        place(preview: false)
    }

    private var hasPlayer: Bool { Prefs.bool(Prefs.lockScreenPlayer) && model.media.hasTrack }
    private var alertCount: Int { Prefs.bool(Prefs.lockScreenAlerts) ? model.alerts.pending.count : 0 }
    private var hasTimer: Bool { Prefs.bool(Prefs.lockScreenTimer) && model.timer.isRunning }

    func showPreview() {
        guard !isLocked, !model.captureOverlaysHidden else { return }
        place(preview: true)
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.hidePreview() } }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    private func place(preview: Bool) {
        guard !model.captureOverlaysHidden else { return }
        guard let screen = NSScreen.screens.first ?? NSScreen.main else { return }
        let layout = LockScreenLayout(screen: screen.frame)
        let demo = preview && !hasPlayer && !hasTimer && !model.stayAwake.isActive && alertCount == 0
        let alertRows = layout.alertRows(demo ? 1 : alertCount, player: hasPlayer || demo, timer: hasTimer || demo, awake: model.stayAwake.isActive)
        // Album artwork often arrives after the title at a track transition.
        // That temporary omission must not resize an expanded listening view.
        if !hasPlayer {
            if preview { previewArtworkExpanded = false } else { artworkExpanded = false }
        }
        let expanded = preview ? previewArtworkExpanded : artworkExpanded
        let size = layout.size(player: hasPlayer || demo, timer: hasTimer || demo,
                               awake: model.stayAwake.isActive, alerts: alertRows, preview: preview)
        let frame = expanded ? screen.frame : layout.frame(size: size)
        let configuration = ViewConfiguration(compact: layout.compact, preview: preview, expanded: expanded, alertRows: alertRows,
                                              language: UserDefaults.standard.string(forKey: Prefs.language) ?? "auto")
        var window = preview ? previewPanel : panel
        let content = LiveLockScreenView(media: model.media, timer: model.timer, awake: model.stayAwake, alerts: model.alerts, alertRows: alertRows,
                                        compact: layout.compact, preview: preview, close: { [weak self] in self?.hidePreview() },
                                        artworkExpanded: expanded,
                                        expandArtwork: { [weak self] in self?.setArtworkExpanded(true, preview: preview) },
                                        collapseArtwork: { [weak self] in self?.setArtworkExpanded(false, preview: preview) })
        if window == nil {
            let new = LockScreenPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            new.isOpaque = false; new.backgroundColor = .clear; new.hasShadow = false
            new.isReleasedWhenClosed = false; new.hidesOnDeactivate = false
            new.canBecomeVisibleWithoutLogin = !preview
            new.level = preview ? .floating : NSWindow.Level(rawValue: Int(Int32.max - 2))
            new.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            let host = NotchHostingView(rootView: content)
            host.sizingOptions = []
            new.contentView = host
            if preview {
                previewPanel = new; previewConfiguration = configuration
            } else {
                panel = new; panelConfiguration = configuration
            }
            if !preview {
                Log.write("LockScreen: card window created, player=\(hasPlayer), timer=\(hasTimer), awake=\(model.stayAwake.isActive), alerts=\(alertRows)")
            }
            window = new
        } else if (preview ? previewConfiguration : panelConfiguration) != configuration,
                  let host = window?.contentView as? NotchHostingView<LiveLockScreenView> {
            // Media, timer and awake are already ObservedObjects in the hosted
            // view. Replacing its root for each progress tick restarts SwiftUI
            // transitions and native glass state unnecessarily.
            host.rootView = content
            if preview { previewConfiguration = configuration } else { panelConfiguration = configuration }
        }
        if let window, window.frame != frame {
            window.setFrame(frame, display: true, animate: false)
            if !preview {
                Log.write("LockScreen: frame changed, expanded=\(expanded), size=\(Int(frame.width))x\(Int(frame.height))")
            }
        }
        if preview {
            if window?.isVisible == false { window?.orderFrontRegardless() }
        }
        else if let window { presentInLockSpace(window) }
    }

    private func setArtworkExpanded(_ expanded: Bool, preview: Bool) {
        guard !expanded || (hasPlayer && model.media.artwork != nil) else { return }
        guard (preview ? previewArtworkExpanded : artworkExpanded) != expanded else { return }
        if !preview { Log.write("LockScreen: artwork expanded=\(expanded)") }
        if preview {
            previewArtworkExpanded = expanded
            // Do not make an expanded preview disappear while its controls are in use.
            if expanded { previewWork?.cancel(); previewWork = nil }
        } else { artworkExpanded = expanded }
        if preview && !expanded { showPreview() }
        else { place(preview: preview) }
    }

    private func hideLockSurface() {
        artworkExpanded = false
        repairWork.forEach { $0.cancel() }; repairWork = []
        panel?.close(); panel = nil
        panelConfiguration = nil
        space.hide()
    }
    private func hidePreview() {
        previewArtworkExpanded = false
        previewWork?.cancel(); previewWork = nil
        previewPanel?.close(); previewPanel = nil
        previewConfiguration = nil
    }
}
