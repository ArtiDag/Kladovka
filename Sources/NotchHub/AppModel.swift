import AppKit
import Combine
import SwiftUI

struct NotchGeometry: Equatable {
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var hasNotch: Bool

    static let fallback = NotchGeometry(notchWidth: 185, notchHeight: 32, hasNotch: false)

    static func from(_ screen: NSScreen) -> NotchGeometry {
        let top = screen.safeAreaInsets.top
        if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let w = screen.frame.width - l.width - r.width
            return NotchGeometry(notchWidth: w, notchHeight: top, hasNotch: true)
        }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        return NotchGeometry(notchWidth: 185, notchHeight: max(24, menuBar), hasNotch: false)
    }
}

struct PeekButton: Identifiable {
    let title: String
    let action: @MainActor () -> Void
    var id: String { title }
}

/// «Живое событие»: чёлка ненадолго выезжает вниз и показывает одну строку.
struct Peek: Identifiable, Equatable {
    enum Style { case warning, track, meeting, timer, headphones, download, mail, recording, screenshot, update }

    var id = UUID()
    var style: Style
    var title: String
    var subtitle: String
    var icon: String
    var tint: Color
    var image: NSImage?
    var percent: Double?
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    var duration: Double = 5
    var sound: String?
    var battery: HeadphonesBattery?   // данные компактной карточки наушников
    var extra: [PeekButton] = []      // дополнительные кнопки слева от основной
    var alertID: String?              // карточка ждёт ответа
    var open: (@MainActor () -> Void)?   // нажатие на саму карточку, если оно не равно основной кнопке
    var letters = 0                   // сколько писем на карточке
    var waits = false                 // дождётся сворачивания панели и входа в систему, а не пропадёт

    /// Ширина, в которой видно весь текст и все кнопки: отступы и шрифты те же, что в PeekView.
    var naturalWidth: CGFloat {
        func width(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width.rounded(.up)
        }
        var parts = [image == nil ? 34 : 38,
                     max(width(title, TextSize.regular, .semibold), width(subtitle, TextSize.small, .regular)) + 2,
                     12]   // воздух между текстом и кнопками
        parts += extra.map { width($0.title, TextSize.small, .semibold) + 22 }
        if let actionTitle { parts.append(width(actionTitle, TextSize.body, .medium) + 24) }
        else if style == .screenshot || percent != nil { parts.append(28) }
        else if style == .track { parts.append(18) }
        if action != nil || style == .screenshot { parts.append(18) }
        return parts.reduce(0, +) + CGFloat(parts.count - 1) * 12 + 32
    }

    static func == (a: Peek, b: Peek) -> Bool {
        a.id == b.id && a.subtitle == b.subtitle && a.percent == b.percent
    }
}

enum NotchMode { case collapsed, peek, expanded }
enum PanelTab { case home, shelf, monitor, calendar, notes, quick }

/// Active capture owns the compact card; actionable notifications wait their turn.
struct DeferredPeekQueue {
    private(set) var items: [Peek] = []
    mutating func append(_ peek: Peek) {
        guard peek.style != .track, peek.style != .screenshot else { return }
        if let index = items.firstIndex(where: { $0.id == peek.id }) { items[index] = peek; return }
        if items.count >= 10 { items.removeFirst() }
        items.append(peek)
    }
    /// Панель раскрыта: эти события нельзя терять — покажем их, когда она свернётся.
    static func waitsForCollapse(_ style: Peek.Style) -> Bool { [.timer, .meeting, .warning, .update].contains(style) }
    /// Поверх полного экрана показываем только то, что нельзя пропустить.
    static func isUrgent(_ style: Peek.Style) -> Bool { [.timer, .meeting].contains(style) }
    mutating func next(urgentOnly: Bool = false) -> Peek? {
        items.firstIndex { !urgentOnly || Self.isUrgent($0.style) }.map { items.remove(at: $0) }
    }
    /// Письма уходят на паузу: убираем их карточки и отдаём, сколько в них было писем.
    mutating func removeLetters() -> Int {
        defer { items.removeAll { $0.style == .mail } }
        return items.filter { $0.style == .mail }.reduce(0) { $0 + $1.letters }
    }
    mutating func updateHeadphones(_ battery: HeadphonesBattery) {
        for index in items.indices where items[index].style == .headphones && items[index].title == battery.name {
            items[index].battery = battery
            items[index].subtitle = battery.summary
            items[index].percent = battery.minLevel.map(Double.init)
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var isExpanded = false
    @Published var presentationActive = false
    var captureOverlaysHidden: Bool { presentationActive || recording.isPreparingCapture || recording.isRecording }
    var showsCompactRecording: Bool { recording.isRecording && !presentationActive && !recording.isPreparingCapture }
    @Published var peek: Peek?
    @Published var tab: PanelTab = .home {
        didSet {
            // Заметки и инструменты — одна панель: раздел следует за значком.
            if tab == .notes, quick.section != .notes { quick.section = .notes }
            else if tab == .quick, quick.section == .notes { quick.section = quick.tool }
        }
    }
    @Published private(set) var shelfReveal: ShelfReveal?
    struct ShelfReveal: Equatable {
        let url: URL
        let id = UUID()
    }
    @Published var geometry = NotchGeometry.fallback
    @Published var dropTargeted = false
    /// Файлы, которые сейчас тащат к чёлке, — для зон «сжать / в JPG / …».
    @Published var dragFiles: [URL] = []
    /// Действия, которые для перетаскиваемых файлов не сработают (проверка содержимого — в фоне).
    @Published var dragBlocked: Set<String> = []
    private var incomingDrag = ExternalDragSession()
    private var dragInspectionTask: Task<Void, Never>?
    var incomingDragID: UUID? { incomingDrag.id }
    var isShelfDragInProgress: Bool { shelf.isDraggingOut || FileDragView.ownsCurrentShelfDrag }
    var showsExternalDropZones: Bool {
        FileDragRouting.showsExternalDropZones(incomingFiles: !dragFiles.isEmpty, ownSourceActive: isShelfDragInProgress)
    }
    /// Файлы для «Один PDF» в выбранном порядке; пока не пусто — в чёлке окно сборки.
    @Published var composeFiles: [URL] = []
    @Published var pdfCompression: PDFCompressionRequest?

    struct PDFCompressionRequest {
        let id = UUID()
        let files: [URL]
        var running = false
        var result: ConverterService.PDFResult?
    }

    var isChoosingPDFCompression: Bool { tab == .shelf && pdfCompression != nil }
    @Published var lockScreenError: String?
    private var screenshotDuringPreparation: URL?

    let media = MediaService()
    let calendar = CalendarService()
    let recording = SystemRecordingMonitor()
    let timer: FocusTimer
    let stayAwake = StayAwakeService()
    let shelf: ShelfStore
    let quick: QuickInputModel
    /// Высота вкладки «Быстрый ввод»: растёт и уменьшается вместе с содержимым.
    var quickHeight: CGFloat { quick.contentHeight }
    var homeMusicHeight: CGFloat {
        media.showsCard ? PanelLayout.musicHeight : PanelLayout.startHeight(reminder: HomeStart.reminder(quick.notes.notes) != nil)
    }
    private var lastQuickHeight: CGFloat = 0
    /// Экран заблокирован: напоминание придержим до входа.
    let alerts: AlertCenter
    /// Показать карточку того, что ждёт ответа.
    var onShowAlert: (@MainActor () -> Void)?
    var sessionLocked = false { didSet { if oldValue, !sessionLocked { quick.notes.check() } } }
    let screenshots = ScreenshotMonitor()
    let converter = ConverterService()
    let downloads = DownloadsMonitor()
    let mail = MailService()
    let mailCache = MailNotificationCache()
    let mailPause: MailPause
    let weather = WeatherService()
    private let headphones = HeadphonesMonitor()
    let reminders = RemindersService()
    private let power = PowerMonitor()

    var onPresent: (@MainActor (Peek) -> Void)?
    var onToggleRequest: (@MainActor (Bool) -> Void)?
    var onPeekTap: (@MainActor () -> Void)?
    var onPeekClose: (@MainActor () -> Void)?
    var onOpenSettings: (@MainActor () -> Void)?
    var onTogglePresentation: (@MainActor () -> Void)?
    var onPreviewLockScreen: (@MainActor () -> Void)?
    var onNativeFileDragEntered: (@MainActor () -> Void)?
    var onNativeFileDrop: (@MainActor () -> Void)?
    var onCaptureVisibilityChanged: (@MainActor () -> Void)?
    var onQuickInputFocus: (@MainActor () -> Void)?
    var deferredPeeks = DeferredPeekQueue()

    private var bag: [AnyCancellable] = []

    // Размеры
    static let earWidth: CGFloat = 78
    static let expandedWidth = PanelLayout.width
    static let peekContent: CGFloat = 58
    static let headphonesPeekContent: CGFloat = 62
    /// Запас окна под тень: тень должна погаснуть внутри окна, иначе её обрежет ровной линией.
    static let shadowPad = CGSize(width: 150, height: 90)

    init(shelf: ShelfStore? = nil, quick: QuickInputModel? = nil, alertDefaults: UserDefaults = .standard) {
        self.shelf = shelf ?? ShelfStore()
        let input = quick ?? QuickInputModel()
        self.quick = input
        alerts = AlertCenter(notes: input.notes, defaults: alertDefaults)
        timer = FocusTimer(defaults: alertDefaults)
        mailPause = MailPause(defaults: alertDefaults)
        // Состояние «ушек» зависит от сервисов — пересчитываем размеры при их изменениях.
        let pubs: [ObservableObjectPublisher] = [media.objectWillChange,
                                                 timer.objectWillChange, stayAwake.objectWillChange, downloads.objectWillChange, calendar.objectWillChange, recording.objectWillChange,
                                                 self.shelf.objectWillChange, mail.objectWillChange, mailPause.objectWillChange, weather.objectWillChange, alerts.objectWillChange]
        for p in pubs {
            p.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        }
        // Значок с числом у вкладки; остальное состояние быстрого ввода панель слушает сама.
        self.quick.notes.$notes.map { $0.filter { !$0.seen }.count }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        lastQuickHeight = quickHeight
        self.quick.objectWillChange.merge(with: self.quick.notes.objectWillChange, self.quick.translator.objectWillChange).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Сама форма следит за вводом напрямую (NotchView); здесь — область мыши и прочие зависимые от размера.
                guard let self, self.lastQuickHeight != self.quickHeight else { return }
                self.lastQuickHeight = self.quickHeight
                self.objectWillChange.send()
            }.store(in: &bag)
        wireEvents()
        reminders.start()   // если включено в настройках
    }

    // MARK: Состояние и размеры

    var mode: NotchMode { isExpanded ? .expanded : (peek != nil ? .peek : .collapsed) }

    var activitySlots: ActivitySlots {
        .select(timer: timer.isRunning, download: !downloads.items.isEmpty || downloads.completedURL != nil,
                awake: stayAwake.isActive, alert: !alerts.pending.isEmpty)
    }

    func radii(for mode: NotchMode) -> (top: CGFloat, bottom: CGFloat) {
        switch mode {
        case .collapsed: return (6, 10)
        case .peek: return (8, 22)
        case .expanded: return (12, 30)
        }
    }

    func size(for mode: NotchMode) -> CGSize {
        let g = geometry
        switch mode {
        case .collapsed:
            return CGSize(width: g.notchWidth + 2 * radii(for: .collapsed).top,
                          height: g.notchHeight)
        case .peek:
            if peek?.style == .headphones || peek?.style == .recording {
                return CGSize(width: max(g.notchWidth + 2 * radii(for: .peek).top, 360),
                              height: g.notchHeight + peekContentHeight)
            }
            // По содержимому: короткая карточка не растягивается, длинный текст обрезается на прежней ширине.
            // Карточке с несколькими кнопками нужно больше места для текста.
            let extra: CGFloat = CGFloat(min(peek?.extra.count ?? 0, 3)) * 60, ears = 2 * radii(for: .peek).top
            // У письма «Пауза на час» длиннее прочих кнопок: места для темы остаётся столько же, сколько было без неё.
            let widest = g.notchWidth + 2 * Self.earWidth + ears + 110 + (peek?.style == .mail ? extra * 1.8 : extra)
            return CGSize(width: min(max((peek?.naturalWidth ?? 0) + ears, g.notchWidth + ears + 100), widest),
                          height: g.notchHeight + peekContentHeight)
        case .expanded:
            let composing = shelfReveal == nil && (!composeFiles.isEmpty || isChoosingPDFCompression)
            let content = PanelLayout.contentHeight(tab: tab, weather: Prefs.bool(Prefs.weatherEnabled),
                                                    meeting: calendar.next != nil, composing: composing, quick: quickHeight, music: homeMusicHeight)
            return CGSize(width: PanelLayout.expandedWidth(tab: tab, notchWidth: g.notchWidth,
                                                         composing: composing), height: g.notchHeight + content)
        }
    }

    var currentSize: CGSize { size(for: mode) }

    /// Подключение наушников — компактная строка с кольцом заряда.
    var peekContentHeight: CGFloat {
        peek?.battery != nil ? Self.headphonesPeekContent : Self.peekContent
    }

    /// Окно не меняет размер — меняется только форма внутри, поэтому анимация плавная.
    var windowSize: CGSize {
        let e = size(for: .expanded), p = size(for: .peek)
        let h = geometry.notchHeight + max(PanelLayout.dataContentHeight, QuickInputModel.maxHeight)
        return CGSize(width: max(e.width, p.width, Self.expandedWidth) + Self.shadowPad.width, height: h + Self.shadowPad.height)
    }

    func present(_ p: Peek) {
        guard !presentationActive else { return }
        onPresent?(p)
    }

    /// Вышла новая версия. false — идёт показ или запись экрана, сейчас не время.
    func announceUpdate(_ version: String, open: @escaping @MainActor () -> Void) -> Bool {
        guard !captureOverlaysHidden else { return false }
        present(Peek(style: .update, title: tr("Вышла Кладовка \(version)", "Kladovka \(version) is out"), subtitle: tr("Откроется страница загрузки", "Opens the download page"),
                     icon: "arrow.down.circle.fill", tint: Theme.silver, actionTitle: tr("Скачать", "Download"), action: open, duration: 12))
        return true
    }

    // MARK: События → «выезд»

    private func wireEvents() {
        wireConverter()

        screenshots.onCapture = { [weak self] url in self?.screenshotSaved(url) }
        screenshots.onCaptureStarted = { [weak self] in self?.screenshotSaving() }

        recording.onChange = { [weak self] _ in
            self?.onCaptureVisibilityChanged?()
        }
        recording.onPreparationChange = { [weak self] in
            guard let self else { return }
            self.onCaptureVisibilityChanged?()
            guard !self.recording.isPreparingCapture, let url = self.screenshotDuringPreparation else { return }
            self.screenshotDuringPreparation = nil
            self.announceScreenshot(url)
        }
        recording.onFile = { [weak self] url in
            guard let self else { return }
            self.shelf.add([url])
            self.present(Peek(style: .recording, title: tr("Запись сохранена", "Recording saved"),
                              subtitle: url.lastPathComponent, icon: "video.fill", tint: Theme.green,
                              actionTitle: tr("Показать", "Show"), action: { NSWorkspace.shared.activateFileViewerSelecting([url]) }, duration: 8))
        }

        media.onTrackChange = { [weak self] in
            guard let self, Prefs.bool(Prefs.musicPeek), !self.isExpanded, self.media.isPlaying else { return }
            if let p = self.peek, p.style != .track { return }   // не перебиваем важное
            self.present(Peek(style: .track, title: self.media.title, subtitle: self.media.artist,
                              icon: "music.note", tint: self.media.accent ?? Theme.music,
                              image: self.media.artwork, duration: 3))
        }

        calendar.onSoon = { [weak self] in self?.alerts.arrived(.meeting($0)) }
        calendar.onReload = { [weak self] in self?.alerts.keep(.meeting, ids: Set($0.map { PendingAlert.meeting($0).id })) }

        timer.onStart = { [weak self] in self?.alerts.answer(PendingAlert.timerID) }
        timer.onFinish = { [weak self] in self?.timerFinished($0) }
        timer.restore()

        headphones.onConnect = { [weak self] b in self?.headphonesConnected(b) }
        headphones.onBatteryUpdate = { [weak self] battery in
            guard let self else { return }
            self.deferredPeeks.updateHeadphones(battery)
            guard var current = self.peek, current.style == .headphones,
                  current.title == battery.name else { return }
            current.battery = battery
            current.subtitle = battery.summary
            current.percent = battery.minLevel.map(Double.init)
            // Сохраняем id и срок скрытия: обновление заряда не открывает карточку заново.
            self.peek = current
        }

        reminders.onDue = { [weak self] in self?.alerts.arrived($0) }
        reminders.onActive = { [weak self] in self?.alerts.keep(.reminder, ids: $0) }

        quick.notes.onDue = { _ in true }   // показать сейчас нельзя — дождётся в списке ожидающих
        quick.notes.onFired = { [weak self] in self?.alerts.arrived(notes: $0) }
        quick.notes.start()

        power.onLow = { [weak self] percent in
            self?.present(Peek(style: .warning, title: tr("Батарея \(percent) %", "Battery \(percent)%"),
                               subtitle: tr("Подключи зарядное устройство", "Plug in the charger"),
                               icon: "battery.25", tint: Theme.red, duration: 10, sound: "Glass"))
        }

        mail.onNewMail = { [weak self] batch in self?.newMail(batch) }
        mailCache.onMail = { [weak self] items in self?.mailNotices(items) }
        mailPause.onEnd = { [weak self] missed, newest, byHand in self?.mailPauseEnded(missed, newest, byHand: byHand) }

        // Завершение загрузки кратко показывается галочкой в боковом кружке.
    }

    /// Кладёт снимок в буфер картинкой, как ⌃⇧⌘4: ⌘V вставит его в письмо или чат. Файл остаётся на месте.
    var copyScreenshot: @MainActor (URL) -> Void = { url in
        let board = NSPasteboard.general, before = board.changeCount
        Task {
            guard let image = await Shell.background({ AppModel.imageData(url) }), board.changeCount == before else { return }   // успели скопировать другое
            board.clearContents()
            board.writeObjects([image.item])
        }
    }
    struct ImageData: Sendable {
        let png: Data
        let tiff: Data?   // для старых программ
        var item: NSPasteboardItem {
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            if let tiff { item.setData(tiff, forType: .tiff) }
            return item
        }
    }
    nonisolated static func imageData(_ url: URL) -> ImageData? {
        guard let data = try? Data(contentsOf: url), let image = NSBitmapImageRep(data: data),
              let png = url.pathExtension.lowercased() == "png" ? data : image.representation(using: .png, properties: [:]) else { return nil }
        return ImageData(png: png, tiff: image.tiffRepresentation(using: .lzw, factor: 0))
    }

    func screenshotSaved(_ url: URL) {
        if Prefs.bool(Prefs.screenshotsCopied) { copyScreenshot(url) }
        guard Prefs.bool(Prefs.screenshotsOnShelf) else { return }
        shelf.add([url], atFront: true)
        if recording.isPreparingCapture, !presentationActive {
            screenshotDuringPreparation = url
            return
        }
        announceScreenshot(url)
    }

    func screenshotSaving() {
        guard Prefs.bool(Prefs.screenshotsOnShelf), !captureOverlaysHidden, !isExpanded else { return }
        present(Peek(style: .screenshot, title: tr("Снимок сделан", "Screenshot taken"),
                     subtitle: Prefs.bool(Prefs.screenshotsCopied) ? tr("Скопирую, когда исчезнет миниатюра", "Copies once the thumbnail disappears") : tr("Сохраняю на полку…", "Saving to shelf…"),
                     icon: "viewfinder", tint: Theme.silver, duration: 10))
    }

    private func announceScreenshot(_ url: URL) {
        guard !captureOverlaysHidden else { return }
        if isExpanded {
            if tab == .shelf, composeFiles.isEmpty, pdfCompression == nil, !isShelfDragInProgress, !showsExternalDropZones {
                shelfReveal = ShelfReveal(url: url)
            }
            return
        }
        var notice = Peek(style: .screenshot, title: tr("Снимок на полке", "Screenshot on shelf"),
                          subtitle: Prefs.bool(Prefs.screenshotsCopied) ? tr("Скопирован, можно вставить", "Copied, ready to paste") : url.lastPathComponent, icon: "viewfinder", tint: Theme.silver,
                          actionTitle: tr("Показать", "Show"), action: { [weak self] in self?.revealScreenshot(url) }, duration: 4)
        if let peek, peek.style == .screenshot, peek.action == nil { notice.id = peek.id }
        present(notice)
    }

    // MARK: Быстрый ввод

    func openQuickInput(_ section: QuickSection? = nil) {
        guard !captureOverlaysHidden, !sessionLocked else { return }
        if let section, QuickSection.tools.contains(section) { quick.section = section }
        tab = section == .notes ? .notes : .quick
        onToggleRequest?(true)
        focusQuickInput()
    }

    /// Снимок можно бросить прямо в открытый переводчик.
    var translatorIsOpen: Bool { isExpanded && tab == .quick && quick.section == .translator }

    func focusQuickInput() {
        onQuickInputFocus?()
        quick.focus()
    }

    /// Помодоро: перерыв начинается сам, а следующий круг — по кнопке: человек мог отойти.
    private func timerFinished(_ done: FocusTimer.Finished) {
        guard done.phase == .work, Date().timeIntervalSince(done.date) < 60 else { return alerts.arrived(.timer(done)) }
        let rest = timer.breakMinutes
        timer.start(minutes: rest, phase: .rest)
        present(Peek(style: .timer, title: tr("Перерыв \(rest) мин", "\(rest)-minute break"),
                     subtitle: rest > 5 ? tr("Четыре круга позади, отдохни подольше", "Four rounds done, take a longer rest") : tr("Помодоро: работа закончена", "Pomodoro: work is done"),
                     icon: "cup.and.saucer.fill", tint: Theme.green, duration: 8, sound: "Glass"))
    }

    /// Карточка собирается заново при каждом показе: «через 5 мин» не должно устаревать.
    func card(for alert: PendingAlert) -> Peek {
        let id = alert.id, others = alerts.pending.count - 1
        var card = Peek(style: alert.source == .meeting ? .meeting : alert.source == .timer ? .timer : .warning, title: alert.title,
                        subtitle: alert.subtitle(at: Date()) + (others > 0 ? tr(" · ещё \(others)", " · \(others) more") : ""),
                        icon: alert.icon, tint: alert.tint, duration: 20)
        card.alertID = id
        if let link = alert.link {
            card.actionTitle = tr("Подключиться", "Join")
            card.action = { [weak self] in self?.alerts.answer(id); NSWorkspace.shared.open(link) }
            return card
        }
        if alert.source == .timer {
            let nextRound = alert.afterBreak == true
            card.actionTitle = nextRound ? tr("Начать 25 мин", "Start 25 min") : tr("Готово", "Done")
            card.action = { [weak self] in
                self?.alerts.answer(id)
                if nextRound { self?.timer.start(minutes: FocusTimer.pomodoroWork, phase: .work) }
            }
            card.extra = [PeekButton(title: nextRound ? tr("Хватит", "That's all") : tr("Ещё 5 мин", "5 more min")) { [weak self] in
                self?.alerts.answer(id)
                if !nextRound { self?.timer.start(minutes: 5) }
            }]
            card.open = { [weak self] in self?.onToggleRequest?(true) }
            return card
        }
        card.actionTitle = alert.source == .meeting ? tr("Понятно", "OK") : tr("Готово", "Done")
        card.action = { [weak self] in
            self?.alerts.answer(id)
            if alert.source == .reminder { self?.reminders.complete(alert) }
        }
        guard alert.source != .meeting else { return card }
        card.open = { [weak self] in
            if alert.source == .note { self?.openQuickInput(.notes) }
            else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") { NSWorkspace.shared.open(app) }
        }
        func later(_ title: String, _ date: @escaping () -> Date) -> PeekButton { PeekButton(title: title) { [weak self] in self?.alerts.snooze(alert, until: date()) } }
        card.extra = [later(tr("10 мин", "10 min")) { Date().addingTimeInterval(600) }, later(tr("1 час", "1 hour")) { Date().addingTimeInterval(3600) },
                      later(tr("Завтра", "Tomorrow")) { NotesStore.tomorrowMorning() }]
        return card
    }

    private func revealScreenshot(_ url: URL) {
        guard !captureOverlaysHidden, shelf.items.contains(url) else { return }
        shelfReveal = ShelfReveal(url: url)
        tab = .shelf
        onToggleRequest?(true)
    }

    func clearShelfReveal() { if shelfReveal != nil { shelfReveal = nil } }

    func showDownloads() {
        if downloads.items.isEmpty, let url = downloads.completedURL {
            Self.reveal([url])
        } else if !downloads.items.isEmpty {
            present(Peek(style: .download,
                         title: tr("Загрузки: \(downloads.items.count)", "Downloads: \(downloads.items.count)"),
                         subtitle: downloads.items.map(\.name).joined(separator: " · "), icon: "arrow.down.circle.fill",
                         tint: Theme.silver, percent: downloads.fraction.map { $0 * 100 }, duration: 5))
        }
    }

    /// Показать файл в Finder: классический selectFile надёжнее activateFileViewerSelecting
    /// из фонового (неактивирующего) приложения; файла нет — открываем его папку.
    static func reveal(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let root = first.deletingLastPathComponent().path
        if FileManager.default.fileExists(atPath: first.path) {
            NSWorkspace.shared.selectFile(first.path, inFileViewerRootedAtPath: root)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([first.deletingLastPathComponent()])
        }
    }

    func headphonesConnected(_ b: HeadphonesBattery) {
        present(Peek(style: .headphones, title: b.name, subtitle: b.summary,
                     icon: b.symbol, tint: .white, percent: b.minLevel.map(Double.init),
                     duration: 5.5, battery: b))
    }

    /// Новые письма из ящиков.
    func newMail(_ batch: [(MailAccount, [MailMessage])]) {
        guard let (account, msgs) = batch.first, let top = msgs.first else { return }
        let total = batch.reduce(0) { $0 + $1.1.count }
        showMail(MailNote(count: total, from: top.from, subject: top.subject, boxes: batch.map(\.0.name).joined(separator: ", "),
                          tint: account.tint, canOpen: mail.canOpen(account)) { [weak self] in
            if total == 1, let link = top.link { NSWorkspace.shared.open(link) } else { self?.mail.open(account) }
        })
    }

    /// Письма из кэша уведомлений macOS: отправитель и тема, по клику — «Почта».
    func mailNotices(_ items: [NotificationCache.Entry]) {
        guard let newest = items.last else { return }
        showMail(MailNote(count: items.count, from: newest.title, subject: newest.subtitle.isEmpty ? newest.body : newest.subtitle,
                          boxes: tr("Почта", "Mail"), tint: Theme.silver) { AppleMail.openApp() })
    }

    private func showMail(_ note: MailNote) {
        guard mailPause.until == nil else {
            mailPause.collect(note)
            mailPause.check()   // срок мог только что выйти: письмо попадёт в сводку, а не перебьёт её
            return
        }
        var card = mailCard(note)
        card.extra = [PeekButton(title: tr("Пауза на час", "Pause 1 hour")) { [weak self] in self?.pauseMail(until: Date().addingTimeInterval(3600)) }]
        present(card)
    }

    /// Одно письмо — отправитель и тема; несколько — сколько всего и самое свежее.
    private func mailCard(_ note: MailNote) -> Peek {
        let one = note.count == 1
        return Peek(style: .mail, title: one ? note.from : Self.lettersTitle(note.count) + (note.boxes.isEmpty ? "" : " · " + note.boxes),
                    subtitle: one || note.from.isEmpty ? note.subject : "\(note.from): \(note.subject)", icon: "envelope.fill", tint: note.tint,
                    actionTitle: note.canOpen ? tr("Открыть", "Open") : nil, action: note.open, duration: 7, sound: "Tink", letters: note.count)
    }

    func pauseMail(until date: Date) {
        mailPause.pause(until: date)
        // Нажатая карточка уже закрыта. Письма, которые ждали очереди или выехали ей на смену, ещё не видели — их в сводку.
        mailPause.collect(waiting: deferredPeeks.removeLetters())
        if let next = peek, next.style == .mail {
            mailPause.collect(waiting: next.letters)
            onPeekClose?()
        }
    }

    /// Пауза кончилась: всё пропущенное одной карточкой. Прочитанное за это время не считаем.
    func mailPauseEnded(_ missed: Int, _ newest: MailNote?, byHand: Bool) {
        guard Prefs.bool(Prefs.mailEnabled), Prefs.bool(Prefs.mailNotify) else { return }
        let count = min(missed, mail.unread(since: newest?.at) ?? missed)
        guard count > 0 else { return }
        // Самое свежее письмо могли уже прочитать — тогда не называем его.
        var note = newest ?? MailNote(count: count, from: "", subject: "", boxes: "", tint: Theme.silver) { [weak self] in self?.openMail() }
        if newest == nil || count < missed { note.from = ""; note.subject = tr("Во время паузы", "While paused"); note.open = { [weak self] in self?.openMail() } }
        note.count = count
        note.boxes = ""
        var card = mailCard(note)
        if note.from.isEmpty { card.title = Self.lettersTitle(count) }
        card.waits = true
        if byHand { card.sound = nil }
        if presentationActive { deferredPeeks.append(card) } else { present(card) }   // после показа, а не вместо него
    }

    /// Ящик с непрочитанными, иначе первый; «Почта» закрыта и ящиков пока не видно — сама «Почта».
    func openMail() {
        if let target = mail.mainAccount { mail.open(target) } else { AppleMail.openApp() }
    }

    static func lettersTitle(_ n: Int) -> String { tr("\(n) \(lettersRu(n))", n == 1 ? "1 new email" : "\(n) new emails") }

    /// «Один PDF»: показываем файлы в чёлке, порядок меняют перетаскиванием, потом «Создать PDF».
    func startCompose(_ urls: [URL]) {
        guard Converter.canCombinePDF(urls) else {
            present(Peek(style: .warning, title: tr("Нужны изображения или PDF", "Choose images or PDFs"),
                         subtitle: tr("Документы и папки сначала преобразуй отдельно.", "Convert documents and folders separately first."),
                         icon: "exclamationmark.triangle", tint: Theme.orange, duration: 6))
            return
        }
        clearShelfReveal()
        pdfCompression = nil
        composeFiles = urls
        clearIncomingDrag()
        tab = .shelf
        onToggleRequest?(true)
    }

    func cancelCompose() { composeFiles = [] }

    func finishCompose() {
        let files = composeFiles
        composeFiles = []
        converter.run(ConvertAction(id: "multi.pdf.keep", title: tr("Один PDF", "One PDF"), symbol: "doc.on.doc"), files)
    }

    private func choosePDFCompression(_ files: [URL]) {
        clearShelfReveal()
        composeFiles = []
        pdfCompression = PDFCompressionRequest(files: files)
        clearIncomingDrag()
        tab = .shelf
        onToggleRequest?(true)
    }

    func compressPDF(_ level: PDFCompressionLevel) {
        guard let request = pdfCompression, !request.running else { return }
        pdfCompression?.running = true
        pdfCompression?.result = nil
        let action = ConvertAction(id: "pdf.compress", title: tr("Сжать PDF", "Compress PDF"),
                                   symbol: "arrow.down.right.and.arrow.up.left")
        converter.run(action, request.files, pdfLevel: level) { [weak self] result in
            guard let self, self.pdfCompression?.id == request.id else { return false }
            self.pdfCompression?.result = result
            self.pdfCompression?.running = false
            return self.isExpanded && self.isChoosingPDFCompression
        }
    }

    /// Файлы потащили к чёлке: зоны показываем сразу, а ограничения по содержимому подставляем, когда посчитаем.
    func beginShelfDrag() {
        clearIncomingDrag()
        shelf.dragBegan()
    }

    @discardableResult func clearIncomingDrag(expected token: UUID? = nil) -> Bool {
        guard incomingDrag.clear(expected: token) else { return false }
        dragInspectionTask?.cancel()
        dragInspectionTask = nil
        dragFiles = []
        dragBlocked = []
        dropTargeted = false
        return true
    }

    func beginDrag(_ input: [URL]) {
        guard !isShelfDragInProgress else { return }
        let urls = Converter.ordered("multi.pdf", input.filter(\.isFileURL))
        guard !urls.isEmpty else { return }
        dragInspectionTask?.cancel()
        let token = incomingDrag.begin()
        dragFiles = urls
        dragBlocked = []
        dragInspectionTask = Task { [weak self] in
            let b = await Shell.background { Converter.blockedActions(urls) }
            guard !Task.isCancelled, let self, self.incomingDrag.isCurrent(token), !self.isShelfDragInProgress else { return }
            self.dragBlocked = b
        }
    }

    /// Кольцо прогресса для «Конвертирую…». Пока выезд не показывает конвертацию, ничего не делает.
    private func converting(_ fraction: Double) {
        guard var p = peek, p.style == .download, p.percent != nil || p.title.hasPrefix(tr("Конвертирую", "Converting")) else { return }
        let pct = min(max(fraction, 0), 1) * 100
        guard p.percent == nil || abs((p.percent ?? 0) - pct) >= 1 else { return }
        p.percent = pct
        present(p)   // та же карточка (тот же id): продлевает показ и обновляет кольцо
    }

    /// Конвертер: «Конвертирую…» → «Готово · Показать», результат сразу на полке.
    private func wireConverter() {
        converter.onChoosePDFCompression = { [weak self] in self?.choosePDFCompression($0) }
        converter.onAnchoredResults = { [weak self] in self?.shelf.add($0) }
        converter.onStart = { [weak self] action, urls in
            self?.present(Peek(style: .download, title: tr("Конвертирую · \(action.title)", "Converting · \(action.title)"),
                               subtitle: urls.count == 1 ? urls[0].lastPathComponent : tr("\(urls.count) \(Cleanup.filesRu(urls.count))", "\(urls.count) files"),
                               icon: "wand.and.stars", tint: Theme.silver, duration: 30))
        }
        // Прогресс: кольцо в «выезде» обновляется, пока идёт конвертация, и выезд не гаснет.
        converter.onProgress = { [weak self] fraction in self?.converting(fraction) }
        converter.onDone = { [weak self] action, results, note in
            guard let self else { return }
            shelf.add(results)
            let names = results.count == 1 ? results[0].lastPathComponent : tr("\(results.count) \(Cleanup.filesRu(results.count))", "\(results.count) files")
            present(Peek(style: .download, title: tr("Готово · \(action.title)", "Done · \(action.title)"),
                         subtitle: note.map { action.id == "pdf.compress" ? $0 : "\(names) · \($0)" } ?? names,
                         icon: "checkmark.circle.fill", tint: Theme.green,
                         actionTitle: tr("Показать", "Show"), action: { Self.reveal(results) },
                         duration: 6, sound: "Pop"))
        }
        converter.onNoPDFReduction = { [weak self] count in
            let title = count == 1 ? tr("PDF не стал меньше", "PDF size unchanged")
                : tr("Ни один PDF не стал меньше", "No PDF became smaller")
            self?.present(Peek(style: .download, title: title,
                               subtitle: tr("У этого PDF нет запаса для выбранного сжатия", "The selected level did not reduce this PDF"),
                               icon: "doc", tint: Theme.silver, duration: 7))
        }
        converter.onFail = { [weak self] action, message in
            self?.present(Peek(style: .warning, title: tr("\(action.title): не получилось", "\(action.title) failed"), subtitle: message.capitalizedFirst,
                               icon: "exclamationmark.triangle.fill", tint: Theme.orange, duration: 7))
        }
        converter.onShelf = { [weak self] urls in self?.shelf.add(urls) }
        converter.onCompose = { [weak self] urls in self?.startCompose(urls) }
    }

    /// «1 новое письмо», «3 новых письма», «5 новых писем».
    nonisolated static func lettersRu(_ n: Int) -> String {
        let d = n % 10, dd = n % 100
        if d == 1 && dd != 11 { return "новое письмо" }
        if (2...4).contains(d) && !(12...14).contains(dd) { return "новых письма" }
        return "новых писем"
    }

    /// Для кнопки «Показать пример» в настройках.
    func demoHeadphones() {
        headphonesConnected(HeadphonesBattery(name: "AirPods Pro", left: 84, right: 81, caseLevel: 62))
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
