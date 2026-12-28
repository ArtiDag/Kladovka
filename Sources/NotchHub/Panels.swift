import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing

// MARK: - Раскрытая панель

struct ExpandedView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ExpandedHeader(model: model).frame(height: model.geometry.notchHeight)
            Group {
                if model.tab == .shelf, model.showsExternalDropZones {
                    DropZonesView(model: model)
                } else if model.shelfReveal == nil, !model.composeFiles.isEmpty {
                    ComposeView(model: model)
                } else if model.shelfReveal == nil, model.isChoosingPDFCompression, let request = model.pdfCompression {
                    PDFCompressionView(request: request, choose: model.compressPDF, close: { model.pdfCompression = nil })
                } else {
                    switch model.tab {
                    case .home: HomeView(model: model)
                    case .shelf:
                        ShelfView(shelf: model.shelf, targeted: model.dropTargeted, reveal: model.shelfReveal,
                                  sourceBegan: { model.beginShelfDrag() }, compose: { model.startCompose($0) }) { model.converter.run($0, $1) }
                    case .monitor: MonitorView()
                    case .calendar: CalendarPanel(service: model.calendar, settings: { model.onOpenSettings?() })
                    case .quick, .notes: QuickPanel(quick: model.quick, close: { model.onToggleRequest?(false) },
                                            requestFocus: { model.focusQuickInput() },
                                            dropped: { model.onNativeFileDrop?(); model.clearIncomingDrag() })
                    }
                }
            }
            .padding(.horizontal, PanelLayout.horizontalInset)
            .padding(.top, PanelLayout.topInset)
            .padding(.bottom, PanelLayout.bottomInset)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .modifier(NotchFileDrop(model: model, enabled: !model.showsExternalDropZones))
    }
}

struct NotchFileDrop: ViewModifier {
    let model: AppModel
    let enabled: Bool

    func body(content: Content) -> some View {
        content.onDrop(of: enabled && !model.isShelfDragInProgress ? [UTType.fileURL] : [],
                       isTargeted: Binding(get: { model.dropTargeted }, set: { targeted in
            model.dropTargeted = targeted && !model.isShelfDragInProgress
            if model.dropTargeted {
                DispatchQueue.main.async { model.onNativeFileDragEntered?() }
            }
        })) { providers in
            guard enabled, !providers.isEmpty, !model.isShelfDragInProgress else { return false }
            model.onNativeFileDrop?()
            model.clearIncomingDrag()
            Task { @MainActor in
                let urls = await droppedFileURLs(providers)
                guard !urls.isEmpty else { return }
                model.shelf.add(urls)
                model.tab = .shelf
                if !model.isExpanded { model.onToggleRequest?(true) }
            }
            return true
        }
    }
}

@MainActor
func droppedFileURLs(_ providers: [NSItemProvider]) async -> [URL] {
    var urls: [URL] = []
    for provider in providers {
        let url: URL? = await withCheckedContinuation { reply in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in reply.resume(returning: url) }
        }
        if let url, url.isFileURL { urls.append(url) }
    }
    return urls
}

struct TabButton: View {
    let symbol: String
    let title: String
    let active: Bool
    var badge = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PanelHeaderIcon(symbol, selected: active)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.system(size: TextSize.mini, weight: .bold)).foregroundStyle(.black)
                            .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                            .background(Capsule().fill(Color.white))
                            .offset(x: 3, y: -3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(active ? tr("Выбрано", "Selected") : "")
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

// MARK: - Главная

struct HomeView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HomePanelContent(showsWeather: Prefs.bool(Prefs.weatherEnabled), showsMeeting: model.calendar.next != nil,
                         musicHeight: model.homeMusicHeight,
                         music: HomeMusic(model: model, media: model.media, notes: model.quick.notes), weather: WeatherStrip(weather: model.weather),
                         meeting: MeetingBar(calendar: model.calendar, open: {
                             withAnimation(NotchController.open) { model.tab = .calendar }
                         }))
    }
}

// MARK: - Погода под навигацией

struct WeatherStrip: View {
    @ObservedObject var weather: WeatherService
    @AppStorage(Prefs.atmosphere) private var atmosphere = Atmosphere.auto

    var body: some View {
        WeatherStripContent(snapshot: WeatherStripSnapshot(temperature: weather.temp, city: weather.city,
            condition: weather.condition, low: weather.dayLo, high: weather.dayHi,
            loading: weather.loading, stale: weather.forecastIsStale, error: weather.forecastError,
            lastUpdated: weather.lastUpdated, precipitation: weather.precip, isDay: weather.isDay, fahrenheit: weather.fahrenheit),
            atmosphere: atmosphere, refresh: { weather.refresh() })
    }
}

// MARK: - Музыка

struct MusicCard: View {
    @ObservedObject var media: MediaService

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let needsAccess = media.source == .yandex && media.controlError != nil && !YandexPlaybackController.authorized
            MusicCardContent(snapshot: LockScreenSnapshot(title: media.displayTitle, subtitle: media.displaySubtitle,
                                                         artwork: media.artwork, playing: media.isPlaying,
                                                         duration: media.duration, elapsed: media.elapsed(at: context.date)),
                             hasTrack: media.hasTrack, playerIcon: media.player?.icon, playerName: media.player?.name ?? "",
                             isControllingPlayback: media.isControllingPlayback,
                             subtitleAction: needsAccess ? { YandexPlaybackController.requestAuthorization() } : nil,
                             openPlayer: { media.openPlayer() },
                             previous: { media.previous() }, togglePlayback: {
                                 if media.hasTrack { media.togglePlayPause() } else { media.playOrOpen() }
                             }, next: { media.next() }, seek: { media.seek(to: $0) })
        }
    }
}

/// The live player and visual checks use the same layout, without starting
/// playback services to render empty, long-title and missing-artwork states.
struct MusicCardContent: View {
    let snapshot: LockScreenSnapshot
    var hasTrack = true
    var playerIcon: NSImage?
    var playerName = ""
    var isControllingPlayback = false
    var subtitleAction: (() -> Void)?
    var openPlayer: () -> Void = {}
    var previous: () -> Void = {}
    var togglePlayback: () -> Void = {}
    var next: () -> Void = {}
    var seek: (Double) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Button(action: openPlayer) {
                artwork
                    .overlay(alignment: .bottomTrailing) {
                        if let icon = playerIcon, showsArtwork {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                                .padding(2)
                                .background(RoundedRectangle(cornerRadius: Radius.small).fill(.black.opacity(0.65)))
                                .padding(5)
                        }
                    }
            }
            .buttonStyle(.plain)
            .disabled(playerName.isEmpty)
            .help(playerName.isEmpty ? snapshot.title : tr("Открыть \(playerName)", "Open \(playerName)"))
            .accessibilityLabel(playerName.isEmpty ? snapshot.title : tr("Открыть \(playerName)", "Open \(playerName)"))

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(snapshot.title).font(.system(size: TextSize.regular, weight: .semibold)).foregroundStyle(.white)
                        .help(snapshot.title)
                    if let subtitleAction {
                        Button(action: subtitleAction) {
                            Text(tr("Разрешить управление…", "Allow playback controls…"))
                                .font(.system(size: TextSize.body)).foregroundStyle(Theme.text)
                        }
                        .buttonStyle(.plain).help(snapshot.subtitle)
                    } else {
                        Text(snapshot.subtitle).font(.system(size: TextSize.body)).foregroundStyle(Theme.secondary)
                            .help(snapshot.subtitle)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 8)
                if !hasTrack {
                    // Полоса остаётся на месте и без песни: плеер выглядит одинаково всегда.
                    HStack(spacing: 8) {
                        Text(Fmt.clock(0))
                        Capsule().fill(Theme.fillStrong).frame(height: 4)
                        Text("-" + Fmt.clock(0))
                    }
                    .font(.system(size: TextSize.small).monospacedDigit()).foregroundStyle(Theme.disabled)
                    .frame(height: 20).accessibilityHidden(true)
                } else if snapshot.duration > 0 {
                    HStack(spacing: 8) {
                        Text(Fmt.clock(snapshot.elapsed))
                        SeekBar(fraction: snapshot.elapsed / snapshot.duration, tint: .white) { seek($0 * snapshot.duration) }
                            .allowsHitTesting(!isControllingPlayback)
                        Text("-" + Fmt.clock(max(0, snapshot.duration - snapshot.elapsed)))
                    }
                    .font(.system(size: TextSize.small).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
                }
                HStack(spacing: 24) {
                    control("backward.fill", TextSize.large, enabled: hasTrack && !isControllingPlayback, action: previous)
                    if isControllingPlayback {
                        ProgressView().controlSize(.small).frame(width: 34, height: 28)
                            .accessibilityLabel(tr("Выполняется команда плеера", "Sending playback command"))
                    } else {
                        control(snapshot.playing ? "pause.fill" : "play.fill", TextSize.display, action: togglePlayback)
                    }
                    control("forward.fill", TextSize.large, enabled: hasTrack && !isControllingPlayback, action: next)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            }
            .frame(height: PanelLayout.musicHeight)
        }
        .frame(height: PanelLayout.musicHeight)
    }

    private var showsArtwork: Bool { snapshot.artwork != nil && hasTrack }

    private var artwork: some View {
        ZStack {
            if let image = snapshot.artwork, hasTrack {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                // Значок программы занимает всю обложку: у него своя подложка, вторая рамка вокруг не нужна.
                // Вокруг рисунка в самом файле значка есть прозрачные поля, поэтому он чуть крупнее места.
                if let playerIcon { Image(nsImage: playerIcon).resizable().interpolation(.high).scaleEffect(1.22) }
                else { Theme.fillFaint; Image(systemName: "music.note").font(.system(size: TextSize.hero, weight: .medium))
                    .foregroundStyle(Theme.disabled) }
            }
        }
        .frame(width: PanelLayout.musicHeight, height: PanelLayout.musicHeight)
        .clipShape(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
        // Keep the artwork's edge independent of incoming accent-color updates.
        .shadow(color: .black.opacity(hasTrack ? 0.18 : 0), radius: 10, y: 2)
    }

    private func control(_ symbol: String, _ size: CGFloat, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        let label = symbol == "backward.fill" ? tr("Предыдущий трек", "Previous track") :
                    symbol == "forward.fill" ? tr("Следующий трек", "Next track") :
                    symbol == "pause.fill" ? tr("Пауза", "Pause") : tr("Играть", "Play")
        return Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: max(32, size + 14), height: 28).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).disabled(!enabled)
        .help(label).accessibilityLabel(label)
        .accessibilityAction(named: Text(label), action)
    }
}

struct SeekBar: View {
    let fraction: Double
    var tint: Color = .white
    let onSeek: (Double) -> Void
    @StateObject private var drag = Box<Double?>(nil)
    @StateObject private var hover = Box(false)
    private var value: Double { min(max(fraction.isFinite ? fraction : 0, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            let f = drag.value ?? value
            let h: CGFloat = hover.value || drag.value != nil ? 6 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fillStrong)
                Capsule().fill(tint.opacity(0.9)).frame(width: max(h, geo.size.width * f))
            }
            .frame(height: h)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hover.value = $0 }
            .animation(.easeOut(duration: 0.15), value: h)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in drag.value = min(max(v.location.x / max(geo.size.width, 1), 0), 1) }
                .onEnded { v in
                    let nf = min(max(v.location.x / max(geo.size.width, 1), 0), 1)
                    drag.value = nil
                    onSeek(nf)
                })
        }
        .frame(height: 20)
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: onSeek(max(0, value - 0.02))
            case .right, .up: onSeek(min(1, value + 0.02))
            default: break
            }
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { onSeek($0) }), in: 0...1, step: 0.02) {
                Text(tr("Позиция трека", "Track position"))
            }
            .accessibilityValue(Text("\(Int(value * 100))%"))
        }
    }
}

// MARK: - Встреча

struct MeetingBar: View {
    @ObservedObject var calendar: CalendarService
    var open: () -> Void = {}

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            if let m = calendar.next { MeetingBarContent(meeting: m, now: ctx.date, join: { calendar.join() }, open: open) }
        }
    }
}

struct MeetingBarContent: View {
    let meeting: Meeting
    let now: Date
    var join: () -> Void = {}
    var open: () -> Void = {}

    var body: some View {
        let m = meeting
        let live = m.start <= now
        return HStack(spacing: 8) {
            Button(action: open) { HStack(spacing: 8) {
            Image(systemName: "calendar").font(.system(size: TextSize.small, weight: .semibold))
                .foregroundStyle(live ? Theme.green : Theme.silver)
            Text(m.title).font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(.white).lineLimit(1)
            Text(live ? tr("идёт · до \(Fmt.time(m.end))", "now · until \(Fmt.time(m.end))") : "\(Fmt.time(m.start)) · \(Fmt.until(m.start, now: now))")
                .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary).lineLimit(1)
            Spacer(minLength: 4)
            }.frame(maxHeight: .infinity).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(tr("Все встречи дня", "All meetings for the day"))
            if m.link != nil {
                Button(action: join) {
                    Text(tr("Подключиться", "Join"))
                }
                .buttonStyle(SilverButtonStyle())
                .help(m.link?.host ?? "")
                .accessibilityLabel(tr("Подключиться ко встрече", "Join meeting"))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Theme.fillFaint))
    }
}

// MARK: - Почта в верхней строке

/// Конверт: по клику меню — приходят ли письма, открыть почту, пауза. Письма молчат — конверт перечёркнут.
/// Значок непрочитанных настраивается: точка (по умолчанию), число или скрыть — красного нет нигде.
struct MailButton: View {
    let model: AppModel
    @ObservedObject var mail: MailService
    @ObservedObject var pause: MailPause
    @AppStorage(Prefs.mailBadge) private var badge = "dot"
    @AppStorage(Prefs.mailEnabled) private var enabled = true
    @AppStorage(Prefs.mailNotify) private var notify = true
    @AppStorage(Prefs.mailFromApple) private var fromApple = false
    @AppStorage(Prefs.mailFromCache) private var fromCache = false

    /// «Почта» закрыта — ящиков не видно, но конверт нужен: он и объясняет, почему тихо.
    static func isNeeded(_ mail: MailService) -> Bool {
        !mail.allAccounts.isEmpty || Prefs.bool(Prefs.mailEnabled) && (Prefs.bool(Prefs.mailFromApple) || Prefs.bool(Prefs.mailFromCache))
    }

    private var state: MailState {
        .of(enabled: enabled, notify: notify, pausedUntil: pause.isActive ? pause.until : nil,
            own: mail.accounts.map { mail.status[$0.id]?.error == nil }, fromMail: fromApple, mailRunning: mail.appleIsRunning,
            mailError: mail.appleError, fromCache: fromCache,
            cacheDenied: model.mailCache.access == .denied)
    }

    var body: some View {
        let state = state
        // Система оставляет от значка меню одну картинку, без черты и точки непрочитанных.
        // Поэтому значок рисуем сами, а меню лежит поверх с пустой картинкой.
        PanelHeaderIcon("envelope")
            .modifier(SlashedIcon(on: state.isSilent))
            .overlay(alignment: .topTrailing) { unreadBadge }
            .accessibilityHidden(true)
            .overlay {
                Menu {
                    Text(state.title())
                    Divider()
                    Button(openTitle) { model.openMail() }
                    Divider()
                    actions(state)
                } label: {
                    Image(nsImage: Self.blank)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .help(help(state))
                .accessibilityLabel(tr("Почта", "Mail"))
                .accessibilityValue(state.title() + ". " + tr("Непрочитанных: \(mail.totalUnread)", "Unread: \(mail.totalUnread)"))
            }
    }

    private static let blank = NSImage(size: NSSize(width: PanelHeaderMetrics.compactSlot, height: PanelHeaderMetrics.height))

    private func help(_ state: MailState) -> String {
        ([state.title()] + mail.allAccounts.map { "\($0.email): \(mail.status[$0.id]?.unread.map(String.init) ?? "—")" }).joined(separator: "\n")
    }

    private var openTitle: String {
        mail.mainAccount.map { mail.isFromMailApp($0) } ?? true ? tr("Открыть «Почту»", "Open Mail") : tr("Открыть почту", "Open mailbox")
    }

    @ViewBuilder private func actions(_ state: MailState) -> some View {
        switch state {
        case .paused:
            Button(tr("Включить сейчас", "Resume now")) { pause.resume() }
        case .off:
            Button(tr("Включить уведомления", "Turn on notifications")) {
                pause.cancel()   // просили включить — значит, сейчас
                enabled = true
                notify = true
                Task { await mail.checkAll() }
            }
        case .denied:
            Button(tr("Разрешить…", "Allow…")) { AppleMail.openAutomationPrivacy() }
        case .noDiskAccess:
            Button(tr("Разрешить…", "Allow…")) { NotificationCache.openPrivacy() }
        case .closed:
            EmptyView()
        case .arriving, .failing:
            Button(tr("Пауза на час", "Pause for an hour")) { model.pauseMail(until: Date().addingTimeInterval(3600)) }
            Button(MailPause.isNight(Date()) ? tr("Пауза до утра", "Pause until morning") : tr("Пауза до завтра", "Pause until tomorrow")) {
                model.pauseMail(until: MailPause.morning())
            }
            Button(tr("Выключить уведомления", "Turn off notifications")) { notify = false }
        }
    }

    @ViewBuilder private var unreadBadge: some View {
        if mail.totalUnread > 0, badge != "hidden" {
            if badge == "number" {
                Text(mail.totalUnread > 99 ? "99+" : "\(mail.totalUnread)")
                    .font(.system(size: TextSize.mini, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                    .background(Capsule().fill(Theme.disabled))
                    .offset(x: 4, y: -3)
            } else {
                // точка: «есть непрочитанные» — без цифры и без красного
                Circle().fill(Theme.text)
                    .frame(width: 6, height: 6)
                    .offset(x: 3, y: -3)
            }
        }
    }
}

/// Перечёркнутый значок: вокруг черты просвет, как в системных «…slash».
struct SlashedIcon: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on {
            content
                .overlay { line(4.5).blendMode(.destinationOut) }
                .compositingGroup()
                .overlay { line(1.4).foregroundStyle(.white.opacity(0.78)) }
        } else {
            content
        }
    }
    private func line(_ width: CGFloat) -> some View { Capsule().frame(width: 18, height: width).rotationEffect(.degrees(45)) }
}

// MARK: - Таймер в верхней строке

/// A fixed-width timer keeps neighboring controls outside the physical notch.
/// Running controls live in its menu instead of expanding the entire header.
struct HeaderTimer: View {
    @ObservedObject var timer: FocusTimer
    @AppStorage(Prefs.pomodoro) private var pomodoro = false

    var body: some View {
        Menu {
            if timer.isRunning {
                if let phase = timer.phaseTitle { Text(phase) }
                Button(timer.isPaused ? tr("Продолжить таймер", "Resume timer") : tr("Пауза таймера", "Pause timer")) {
                    timer.togglePause()
                }
                Divider()
                Button(tr("Добавить 5 минут", "Add 5 minutes")) { timer.extend(by: 300) }
                Button(tr("Добавить минуту", "Add a minute")) { timer.extend(by: 60) }
                Button(tr("Убрать минуту", "Subtract a minute")) { timer.extend(by: -60) }
                Divider()
                Button(tr("Остановить таймер", "Stop timer")) { timer.stop() }
            } else {
                ForEach(FocusTimer.presets, id: \.self) { minutes in
                    Button(Fmt.minutes(minutes) + (minutes == FocusTimer.pomodoroWork && pomodoro ? tr(" · помодоро", " · Pomodoro") : "")) { timer.start(preset: minutes) }
                }
            }
        } label: {
            Group {
                if timer.isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        HStack(spacing: 4) {
                            MiniRing(fraction: 1 - timer.progress(at: context.date), color: Theme.orange)
                                .frame(width: 10, height: 10)
                            Text(Fmt.clock(timer.remaining(at: context.date)))
                                .font(.system(size: TextSize.small, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(.white)
                        }
                    }
                } else {
                    PanelHeaderIcon("timer")
                }
            }
            .frame(width: timer.isRunning ? PanelHeaderMetrics.runningTimerWidth : nil, height: PanelHeaderMetrics.height)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(timer.isRunning ? tr("Управление таймером", "Timer controls") : tr("Запустить таймер", "Start a timer"))
        .accessibilityLabel(timer.isRunning ? tr("Управление таймером", "Timer controls") : tr("Запустить таймер", "Start a timer"))
        .accessibilityValue(timer.isRunning ? Fmt.clock(timer.remaining(at: Date())) : tr("Выключен", "Off"))
    }
}

// MARK: - Полка

struct ShelfView: View {
    @ObservedObject var shelf: ShelfStore
    let targeted: Bool
    var reveal: AppModel.ShelfReveal? = nil
    let sourceBegan: () -> Void
    let compose: ([URL]) -> Void
    let run: (ConvertAction, [URL]) -> Void
    @StateObject private var highlighted = Box<URL?>(nil)
    @StateObject private var insertion = Box<Int?>(nil)

    var body: some View {
        if shelf.items.isEmpty {
            RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(.white.opacity(targeted ? 0.6 : 0.2))
                .background(RoundedRectangle(cornerRadius: Radius.large, style: .continuous).fill(Color.white.opacity(targeted ? 0.08 : 0.03)))
                .overlay(VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: TextSize.display)).foregroundStyle(Theme.tertiary)
                    Text(tr("Перетащи файлы на чёлку", "Drop files on the notch")).font(.system(size: TextSize.body, weight: .medium)).foregroundStyle(Theme.tertiary)
                    Text(tr("Они полежат здесь, потом перетащи их куда нужно или отправь по AirDrop", "They'll wait here — drag them anywhere later or send via AirDrop"))
                        .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                })
                .animation(.easeOut(duration: 0.15), value: targeted)
        } else {
            HStack(alignment: .top, spacing: 14) {
                ShelfScrollView(shelf: shelf, count: shelf.items.count, reveal: reveal,
                                onInsertionChanged: { insertion.value = $0 }) {
                    HStack(spacing: ShelfRowLayout.gap) {
                        ForEach(Array(shelf.items.enumerated()), id: \.element) { index, url in
                            ShelfTile(url: url, shelf: shelf, highlighted: highlighted.value == url,
                                      sourceBegan: sourceBegan, compose: compose, run: run)
                                .overlay(alignment: .leading) {
                                    if insertion.value == index { insertionMarker.offset(x: -ShelfRowLayout.gap / 2) }
                                }
                                .overlay(alignment: .trailing) {
                                    if index == shelf.items.count - 1, insertion.value == shelf.items.count {
                                        insertionMarker.offset(x: ShelfRowLayout.gap / 2)
                                    }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, ShelfRowLayout.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(height: ShelfRowLayout.tileHeight + 10)
                .task(id: reveal) {
                    highlighted.value = reveal?.url
                    guard reveal != nil else { return }
                    do { try await Task.sleep(nanoseconds: 1_800_000_000) } catch { return }
                    highlighted.value = nil
                }
                .background(RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
                    .fill(Color.white.opacity(targeted ? 0.08 : 0)))
                VStack(spacing: 8) {
                    shelfButton("AirDrop", symbol: "airplayaudio") { shelf.airDrop(shelf.items) }
                    shelfButton(tr("Очистить", "Clear"), symbol: "trash") { withAnimation(.easeOut(duration: 0.2)) { shelf.clear() } }
                }
                .frame(width: 104)
            }
        }
    }

    private var insertionMarker: some View {
        Capsule().fill(Theme.silver).frame(width: 2, height: 82)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func shelfButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity).padding(.vertical, 7)
                .background(SilverGlass())
        }
        .buttonStyle(PressStyle())
    }
}

/// Имя файла в две строки: переносится только между словами, длинное сокращается в середине, и расширение видно всегда.
enum ShelfName {
    static func width(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: TextSize.small, weight: .medium)]).width
    }
    @MainActor static func lines(_ name: String, width: CGFloat) -> [String] {
        func fits(_ s: String) -> Bool { Self.width(s) <= width }
        if fits(name) { return [name] }
        let words = name.components(separatedBy: " ")
        var first = 0
        while first < words.count - 1, fits(words[...first].joined(separator: " ")) { first += 1 }
        guard first > 0 else { return [name] }
        return [words[..<first].joined(separator: " "), words[first...].joined(separator: " ")]
    }
}

struct ShelfTile: View {
    let url: URL
    let shelf: ShelfStore
    var highlighted = false
    let sourceBegan: () -> Void
    let compose: ([URL]) -> Void
    let run: (ConvertAction, [URL]) -> Void
    @StateObject private var hover = Box(false)
    @StateObject private var thumbnail = Box<CGImage?>(nil)
    @StateObject private var copiedAt = Box<Date?>(nil)

    private var copied: Bool { copiedAt.value != nil }

    var body: some View {
        VStack(spacing: 5) {
            Group {
                if let image = thumbnail.value { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                else { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit() }
            }
            .frame(width: 52, height: 44)
            VStack(spacing: 0) {
                ForEach(Array(ShelfName.lines(url.lastPathComponent, width: 78).enumerated()), id: \.offset) { _, line in
                    Text(line).lineLimit(1).truncationMode(.middle)
                        .minimumScaleFactor(ShelfName.width(line) <= 78 * 1.14 ? 0.87 : 1)   // почти влезло — чуть мельче, а не с многоточием
                }
            }
            .font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.text)
            .frame(width: 79).accessibilityElement(children: .ignore).accessibilityLabel(url.lastPathComponent)
        }
        .padding(.vertical, 8)
        .frame(width: ShelfRowLayout.tileWidth, height: ShelfRowLayout.tileHeight, alignment: .top)
        .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Color.white.opacity(hover.value ? 0.1 : 0.05)))
        .overlay(
            // выделенные ⌘-кликом — рамкой; тащатся все разом
            RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
                .stroke(Theme.silver, lineWidth: 2)
                .opacity(shelf.selection.contains(url) || highlighted ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: shelf.selection.contains(url))
                .allowsHitTesting(false)
        )
        .overlay(
            FileDragSource(urls: shelf.dragURLs(url),
                           shelf: shelf,
                           onSelect: { shelf.toggleSelection(url) },
                           onBegin: sourceBegan,
                           onEnd: { urls, op in withAnimation(.easeOut(duration: 0.2)) { shelf.dragEnded(urls, operation: op) } },
                           onOpen: { shelf.open(url) },
                           onHover: { hover.value = $0 },
                           menu: { menu })
                .frame(width: ShelfRowLayout.tileWidth, height: ShelfRowLayout.tileHeight)
        )
        .overlay(alignment: .topTrailing) {
            if hover.value, !shelf.isDraggingOut {
                Button { withAnimation(.easeOut(duration: 0.2)) { shelf.remove(url) } } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: TextSize.regular))
                        .foregroundStyle(Theme.text, Color.black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
            }
        }
        .overlay(alignment: .topLeading) {
            if ShelfImage.supports(url), !shelf.isDraggingOut, hover.value || copied {
                Button(action: copyImage) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: TextSize.mini, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 21, height: 21)
                        .background(Circle().fill(.black.opacity(0.8)))
                }
                .buttonStyle(.plain)
                .padding(3)
                .help(tr("Скопировать изображение", "Copy image"))
                .accessibilityLabel(copied ? tr("Скопировано", "Copied") : tr("Скопировать изображение", "Copy image"))
            }
        }
        .task {
            guard ShelfImage.supports(url) else { return }
            let file = url
            let image = await Task.detached(priority: .utility) { ShelfImage.thumbnail(file) }.value
            if !Task.isCancelled { thumbnail.value = image }
        }
        .task(id: copiedAt.value) {
            guard copied else { return }
            do { try await Task.sleep(nanoseconds: 1_400_000_000) } catch { return }
            copiedAt.value = nil
        }
        .help(tr("Перетащи, чтобы переставить или отправить файл · ⌘-клик — выделить", "Drag to reorder or send · ⌘-click to select"))
    }

    private func copyImage() {
        guard ShelfImage.copy(url) else { NSSound.beep(); return }
        copiedAt.value = Date()
    }

    private var menu: NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(tr("Открыть", "Open")) { shelf.open(url) })
        if ShelfImage.supports(url) {
            m.addItem(ClosureMenuItem(tr("Скопировать изображение", "Copy image")) { copyImage() })
        }
        m.addItem(ClosureMenuItem(tr("Показать в Finder", "Show in Finder")) { shelf.reveal(url) })
        m.addItem(ClosureMenuItem(tr("Отправить по AirDrop", "Send via AirDrop")) { shelf.airDrop([url]) })
        m.addItem(.separator())
        let kind = FileKind.of(url)
        let blocked = Converter.blockedActions([url])
        addSubmenu(m, tr("Конвертировать", "Convert"), Catalog.filtered(Catalog.actions(kind, count: 1, mode: .formats), for: [url], blocked: blocked), [url])
        addSubmenu(m, tr("Инструменты", "Tools"), Catalog.filtered(Catalog.actions(kind, count: 1, mode: .tools), for: [url], blocked: blocked), [url])
        if shelf.items.count > 1 {
            let all = shelf.items
            if Converter.canCombinePDF(all) {
                m.addItem(ClosureMenuItem(tr("Один PDF из файлов полки…", "One PDF from shelf files…")) { [compose] in compose(all) })
            }
            addSubmenu(m, tr("Все файлы полки", "All shelf files"),
                       Catalog.actions(FileKind.of(all), count: all.count, mode: .tools).filter { $0.id == "zip" }, all)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(tr("Убрать с полки", "Remove from shelf")) { shelf.remove(url) })
        return m
    }

    private func addSubmenu(_ m: NSMenu, _ title: String, _ actions: [ConvertAction], _ urls: [URL]) {
        guard !actions.isEmpty else { return }
        let sub = NSMenu()
        sub.autoenablesItems = false
        for a in actions {
            let item = ClosureMenuItem(a.title + (a.hint.map { " — \($0)" } ?? "")) { run(a, urls) }
            item.isEnabled = a.available
            item.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
            sub.addItem(item)
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = sub
        m.addItem(parent)
    }
}

// MARK: - Зоны при перетаскивании к чёлке

/// Тащат файлы к чёлке: «На полку» и самые частые действия для этого типа файлов.
struct DropZonesView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let urls = model.dragFiles
        let quick = Array(Catalog.quick(FileKind.of(urls), count: urls.count, urls: urls, blocked: model.dragBlocked).prefix(translates(urls) ? 4 : 5))
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                DropZone(title: tr("На полку", "Shelf"), subtitle: urls.count > 1 ? tr("\(urls.count) \(Cleanup.filesRu(urls.count))", "\(urls.count) files") : nil,
                         symbol: "tray.and.arrow.down", enabled: true) { providers in
                    accept(providers) { model.shelf.add($0) }
                }
                if translates(urls) {
                    DropZone(title: tr("Перевести", "Translate"), subtitle: nil, symbol: "character.bubble", enabled: true) { providers in
                        accept(providers) { model.openQuickInput(.translator); model.quick.translate(images: $0) }
                    }
                }
                ForEach(quick) { a in
                    DropZone(title: a.title, subtitle: a.hint, symbol: a.symbol, enabled: a.available) { providers in
                        accept(providers) { model.converter.run(a, $0) }
                    }
                }
            }
            if Prefs.bool(Prefs.converterWheel) {
                let keys = WheelShortcuts.load()
                Text(tr("Колесо при перетаскивании", "Wheel while dragging")
                     + ConvertMode.allCases.map { " · \(keys[$0].label) \($0.title)" }.joined())
                    .font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func translates(_ urls: [URL]) -> Bool {
        TranslatorModel.isSupported && !urls.isEmpty && urls.count <= 10 && FileKind.of(urls) == .image
    }

    private func accept(_ providers: [NSItemProvider], action: @escaping @MainActor ([URL]) -> Void) {
        model.onNativeFileDrop?()
        model.clearIncomingDrag()
        Task { @MainActor in
            let urls = await droppedFileURLs(providers)
            guard !urls.isEmpty else {
                model.present(Peek(style: .warning, title: tr("Файл не получен", "File couldn't be loaded"),
                                   subtitle: tr("Перетащи файл из Finder ещё раз", "Drag the file from Finder again"),
                                   icon: "doc.badge.exclamationmark", tint: Theme.orange, duration: 6))
                return
            }
            action(urls)
        }
    }
}

struct DropZone: View {
    let title: String
    let subtitle: String?
    let symbol: String
    let enabled: Bool
    let action: ([NSItemProvider]) -> Void
    @StateObject private var targeted = Box(false)

    var body: some View {
        let on = targeted.value && enabled
        let shape = RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.monochrome)
                .fontWeight(.medium)
                .frame(width: 22, height: 22)

            Text(title)
                .font(.system(size: TextSize.small, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: TextSize.small))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white.opacity(enabled ? 0.95 : 0.35))
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help(title)
        .background {
            shape.fill(on
                ? AnyShapeStyle(LinearGradient(colors: [Theme.graphite,
                                               Color(white: 0.11)],
                                      startPoint: .top, endPoint: .bottom))
                : AnyShapeStyle(Theme.fillFaint))
        }
        .overlay {
            // тонкая светлая кромка сверху, как у стеклянных карточек macOS
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(on ? 0.35 : 0.14), Theme.fillFaint],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
        }
        .clipShape(shape)
        .scaleEffect(on ? 1.02 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: on)
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted.value) { providers in
            guard enabled, !providers.isEmpty else { return false }
            FileDragView.preserveCurrentShelfDrag()
            action(providers)
            return true
        }
    }
}

// MARK: - Сжатие PDF

struct PDFCompressionView: View {
    let request: AppModel.PDFCompressionRequest
    let choose: (PDFCompressionLevel) -> Void
    let close: () -> Void

    private var fileLabel: String {
        if let file = request.files.first, request.files.count == 1 { return file.lastPathComponent }
        return "\(request.files.count) PDF"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(tr("Сжать PDF", "Compress PDF"))
                    .font(.system(size: TextSize.regular, weight: .semibold))
                Text(fileLabel)
                    .font(.system(size: TextSize.small))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(fileLabel)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: TextSize.mini, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.fill))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(tr("Закрыть сжатие PDF", "Close PDF compression"))
            }
            HStack(spacing: 8) {
                ForEach(PDFCompressionLevel.allCases) { level in
                    Button { choose(level) } label: {
                        VStack(spacing: 4) {
                            Text(level.title).font(.system(size: TextSize.body, weight: .semibold))
                            Text(level.detail).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 49)
                        .background(.white.opacity(level == .balanced ? 0.13 : 0.07),
                                    in: RoundedRectangle(cornerRadius: Radius.medium))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .disabled(request.running)
                }
            }
            HStack(spacing: 8) {
                if request.running {
                    ProgressView().controlSize(.small)
                    Text(tr("Сжимаю PDF…", "Compressing PDF…"))
                } else if let result = request.result {
                    switch result {
                    case .smaller(let files, let note):
                        Text(note ?? tr("PDF сжат", "PDF compressed"))
                        Spacer(minLength: 4)
                        Button(tr("Показать", "Show")) { NSWorkspace.shared.activateFileViewerSelecting(files) }
                            .buttonStyle(.borderless)
                    case .unchanged(let count):
                        Text(count == 1 ? tr("PDF не стал меньше при этом уровне", "This level did not make the PDF smaller")
                            : tr("Размер не изменился у \(count) PDF", "Size unchanged for \(count) PDFs"))
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(Theme.orange)
                    }
                } else {
                    Text(tr("Выбери уровень. Сильное сжатие может размыть мелкий текст на скане.",
                            "Choose a level. Strong compression can blur small text in scans."))
                }
            }
            .font(.system(size: TextSize.small))
            .lineLimit(2)
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .foregroundStyle(.white)
    }
}

// MARK: - «Один PDF»: порядок перетаскиванием

/// Миниатюры файлов через Quick Look — как в Finder, для PDF и картинок.
@MainActor
final class ThumbCache: ObservableObject {
    @Published private(set) var images: [URL: NSImage] = [:]

    func load(_ urls: [URL]) {
        for u in urls where images[u] == nil {
            let request = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: 70, height: 80), scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
                guard let image = rep?.nsImage else { return }
                Task { @MainActor in self?.images[u] = image }
            }
        }
    }
}

/// Перетаскивание плитки: откуда начали и на сколько пройдено мышью от точки начала.
struct ComposeDrag {
    var url: URL
    var start: Int
    var dx: CGFloat
}

/// Файлы для одного PDF: номер страницы на каждой плитке, порядок меняется перетаскиванием мышкой.
struct ComposeView: View {
    @ObservedObject var model: AppModel
    @StateObject private var thumbs = ThumbCache()
    @StateObject private var drag = Box<ComposeDrag?>(nil)

    static let tileWidth: CGFloat = 70
    static let gap: CGFloat = 10

    var body: some View {
        let files = model.composeFiles
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("PDF").font(.system(size: TextSize.regular, weight: .semibold))
                    Text(tr("\(files.count) \(Cleanup.filesRu(files.count)) · перетаскивай, чтобы задать порядок страниц",
                            "\(files.count) files · drag to set the page order"))
                        .font(.system(size: TextSize.small)).foregroundStyle(Theme.tertiary)
                }
                Spacer()
                Button(tr("Отмена", "Cancel")) { model.cancelCompose() }.buttonStyle(GlassButtonStyle())
                Button(tr("Создать PDF", "Create PDF")) { model.finishCompose() }.buttonStyle(SilverButtonStyle())
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.gap) {
                    ForEach(Array(files.enumerated()), id: \.element) { i, u in tile(u, index: i) }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
                // координаты мыши — относительно ряда, а не самой плитки: иначе плитка сама уезжает из-под курсора и дрожит
                .coordinateSpace(name: "compose")
            }
        }
        .onAppear { thumbs.load(files) }
        .onReceive(model.$composeFiles) { thumbs.load($0) }
    }

    private func tile(_ u: URL, index: Int) -> some View {
        let dragging = drag.value?.url == u
        return VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let image = thumbs.images[u] {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().aspectRatio(contentMode: .fit).padding(10)
                    }
                }
                .frame(width: Self.tileWidth, height: 78)
                .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Theme.fillFaint))
                .clipShape(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
                Text("\(index + 1)")
                    .font(.system(size: TextSize.mini, weight: .bold)).monospacedDigit()
                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 16)
                    .background(Capsule().fill(Theme.graphite))
                    .offset(x: 4, y: 4)
            }
            Text(u.deletingPathExtension().lastPathComponent)
                .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: Self.tileWidth)
        }
        .scaleEffect(dragging ? 1.06 : 1)
        .shadow(color: .black.opacity(dragging ? 0.5 : 0), radius: 10, y: 4)
        .offset(x: dragging ? visualOffset(u) : 0)
        .zIndex(dragging ? 1 : 0)
        .contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("compose"))
            .onChanged { g in reorder(u, dx: g.translation.width) }
            .onEnded { _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag.value = nil } })
    }

    /// Плитку тянут: новое место — ближайшая позиция к точке, где начали тянуть. Шаг — ширина плитки с промежутком.
    private func reorder(_ u: URL, dx: CGFloat) {
        let step = Self.tileWidth + Self.gap
        if drag.value?.url != u {
            drag.value = ComposeDrag(url: u, start: model.composeFiles.firstIndex(of: u) ?? 0, dx: 0)
        }
        guard var d = drag.value else { return }
        d.dx = dx
        let target = min(max(d.start + Int((dx / step).rounded()), 0), model.composeFiles.count - 1)
        if let cur = model.composeFiles.firstIndex(of: u), target != cur {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                let item = model.composeFiles.remove(at: cur)
                model.composeFiles.insert(item, at: target)
            }
        }
        drag.value = d
    }

    /// Плитка идёт за мышью, даже когда уже переставлена: её положение в ряду + остаток смещения.
    private func visualOffset(_ u: URL) -> CGFloat {
        guard let d = drag.value, d.url == u, let cur = model.composeFiles.firstIndex(of: u) else { return 0 }
        return d.dx - CGFloat(cur - d.start) * (Self.tileWidth + Self.gap)
    }
}
