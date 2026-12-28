import AppKit
import Combine
import SwiftUI

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Окно поверх чёлки. Размер окна постоянный: анимируется только чёрная форма внутри,
/// поэтому раскрытие идёт из самой чёлки без рывков. Вне видимой формы окно пропускает клики насквозь.
@MainActor
final class NotchController {
    private let model: AppModel
    private let panel: NotchPanel
    private var activityObservation: AnyCancellable?
    private var screen: NSScreen?
    private var monitors: [Any] = []
    private var spaceObservation: AnyCancellable?
    private var keyObservation: AnyCancellable?
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    private var peekWork: DispatchWorkItem?
    private var alertObservation: AnyCancellable?
    private var alertHoverWork: DispatchWorkItem?
    /// Звук напоминания придержан: шла запись или показ.
    private var alertSoundWaits = false
    private var pinned = false
    private var sessionLocked = false
    /// Программа во весь экран на экране с чёлкой: на курсор не отзываемся, срочные карточки показываем.
    private var quiet = false
    private var fullscreenTimer: Timer?
    private var appObservation: AnyCancellable?
    private var lastFullscreenCheck = Date.distantPast
    private let isCovered: @MainActor (NSScreen) -> Bool
    private let cursor: @MainActor () -> NSPoint
    private let buttons: @MainActor () -> Int
    private var normalSurfaceHidden: Bool { sessionLocked || model.captureOverlaysHidden }
    private var surfaceHidden: Bool { sessionLocked || (model.captureOverlaysHidden && !model.showsCompactRecording) }
    private var draggingFiles = false
    /// Мышь нажата вне чёлки при открытом переводчике: вдруг сейчас потащат снимок. Закроемся, когда отпустят.
    private var pressedOutside = false
    private var dragRouting = FileDragRouting(changeCount: NSPasteboard(name: .drag).changeCount)

    // Пружины в духе Dynamic Island: раскрытие с лёгким отскоком, сворачивание — мягко и без отскока.
    static let open = Animation.spring(response: 0.5, dampingFraction: 0.8)
    static let close = Animation.spring(response: 0.4, dampingFraction: 1.0)
    static let peekIn = Animation.spring(response: 0.5, dampingFraction: 0.78)

    init(model: AppModel, isCovered: @escaping @MainActor (NSScreen) -> Bool = { FullscreenCheck.isCovered($0) },
         cursor: @escaping @MainActor () -> NSPoint = { NSEvent.mouseLocation },
         buttons: @escaping @MainActor () -> Int = { NSEvent.pressedMouseButtons }) {
        self.model = model
        self.isCovered = isCovered
        self.cursor = cursor
        self.buttons = buttons
        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 260),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true

        let host = NotchHostingView(rootView: NotchView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        activityObservation = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            Task { @MainActor in self?.updateMouseThrough() }
        }

        model.onToggleRequest = { [weak self] expand in self?.setExpanded(expand, pinned: true) }
        model.onPresent = { [weak self] p in self?.present(p) }
        model.onPeekTap = { [weak self] in self?.tapPeek() }
        model.onQuickInputFocus = { [weak self] in
            guard let self, self.model.isExpanded, !self.surfaceHidden else { return }
            self.panel.makeKey()   // окно не активирует приложение: открытая программа остаётся на месте
        }
        // Ввод закончен (клавиатуру забрало другое окно) — чёлка снова сворачивается, когда уводишь мышь.
        keyObservation = NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in Task { @MainActor in self?.mouseMoved(dragging: false) } }
        model.onPeekClose = { [weak self] in
            guard let self else { return }
            if let id = self.model.peek?.alertID { self.model.alerts.answer(id) }
            self.hidePeek(answered: self.model.peek?.alertID != nil)
        }
        model.alerts.onArrive = { [weak self] in self?.alertArrived() }
        model.onShowAlert = { [weak self] in self?.showAlert(after: 20) }
        // Встреча отменена, напоминание выполнено на телефоне — карточка уходит сама.
        alertObservation = model.alerts.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            Task { @MainActor in
                guard let self, let id = self.model.peek?.alertID, !self.model.alerts.contains(id) else { return }
                self.hidePeek()
            }
        }
        model.onNativeFileDragEntered = { [weak self] in
            guard let self, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            self.dragMoved(NSEvent.mouseLocation, nativeEntry: true)
        }
        model.onNativeFileDrop = { [weak self] in self?.dragEnded() }
        model.shelf.onDragEnded = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                Task { @MainActor in self?.mouseMoved(dragging: false) }
            }
        }
    }

    func show() {
        reposition()
        panel.orderFrontRegardless()
        startMonitoring()
        presentNextDeferredPeek()   // не ответили до перезапуска
        model.mailPause.start()     // карточку уже есть кому показать
        // Reassert the overlay after macOS moves to another Space, including
        // fullscreen Spaces. A cursor already over the notch can stay still.
        spaceObservation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.checkFullscreen()
                    guard !self.surfaceHidden else { return }
                    self.reposition()
                    self.panel.orderFrontRegardless()
                    if NSEvent.pressedMouseButtons == 0 { self.mouseMoved(dragging: false) }
                }
            }
        appObservation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in Task { @MainActor in self?.checkFullscreen() } }
        // Игра может занять экран и без смены стола или программы.
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkFullscreen() } }
        timer.tolerance = 1
        fullscreenTimer = timer; RunLoop.main.add(timer, forMode: .common)
        checkFullscreen()
    }

    /// Во весь экран чёлка не раскрывается от курсора и пропускает клики. Напоминания, встречи и таймер
    /// появляются сразу, остальные карточки ждут.
    func checkFullscreen() {
        lastFullscreenCheck = Date()
        guard !sessionLocked else { return }
        let covered = Prefs.bool(Prefs.quietInFullscreen) && (screen.map(isCovered) ?? false)
        guard covered != quiet else { return }
        quiet = covered
        if covered {
            expandWork?.cancel(); expandWork = nil
            alertHoverWork?.cancel(); alertHoverWork = nil
            // Панель закрываем, если ею сейчас не пользуются.
            if model.isExpanded, !isTyping, !draggingFiles, !expandedRect().contains(cursor()) { setExpanded(false, pinned: false) }
            if let peek = model.peek, peek.alertID == nil, !DeferredPeekQueue.isUrgent(peek.style) {
                model.deferredPeeks.append(peek)
                hidePeek()
            }
        } else {
            presentNextDeferredPeek()
        }
        updateMouseThrough()
    }

    /// Игре сочетания нужнее.
    var ignoresShortcuts: Bool { quiet && !model.isExpanded && FullscreenCheck.gameInFront }

    func setSessionLocked(_ locked: Bool) {
        sessionLocked = locked
        defer { model.sessionLocked = locked }
        refreshSurfaceVisibility()
    }

    func refreshSurfaceVisibility() {
        if normalSurfaceHidden {
            alertHoverWork?.cancel(); alertHoverWork = nil
            if let id = model.peek?.alertID { model.alerts.showAgain(id); model.peek = nil }
            if model.presentationActive {
                model.deferredPeeks = DeferredPeekQueue()
            } else if model.captureOverlaysHidden, let peek = model.peek {
                model.deferredPeeks.append(peek)
            }
            if model.captureOverlaysHidden {
                draggingFiles = false
                model.clearIncomingDrag()
            }
            setExpanded(false, pinned: false)
            peekWork?.cancel(); peekWork = nil
            model.peek = nil
        }
        if surfaceHidden {
            panel.orderOut(nil)
            panel.ignoresMouseEvents = true
        } else {
            reposition()
            panel.orderFrontRegardless()
            presentNextDeferredPeek()
        }
    }

    func reposition() {
        let scr = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let scr else { return }
        screen = scr
        let g = NotchGeometry.from(scr)
        if g != model.geometry { model.geometry = g }
        panel.setFrame(rect(for: model.windowSize), display: true)
        updateMouseThrough()
    }

    private func rect(for size: CGSize) -> NSRect {
        guard let scr = screen else { return .zero }
        return NSRect(x: (scr.frame.midX - size.width / 2).rounded(),
                      y: scr.frame.maxY - size.height,
                      width: size.width, height: size.height)
    }

    private func visibleRect() -> NSRect {
        rect(for: model.currentSize)
    }

    /// Окно ловит мышь только над видимой формой — остальное (строка меню и т.п.) работает как обычно.
    private func updateMouseThrough() {
        guard !surfaceHidden else { panel.ignoresMouseEvents = true; return }
        let mouse = cursor()
        if model.showsCompactRecording {
            let size = model.size(for: .collapsed)
            let core = rect(for: size)
            let local = CGPoint(x: mouse.x - core.midX, y: core.maxY - mouse.y)
            panel.ignoresMouseEvents = !RecordingControlsLayout(coreSize: size).containsStop(local)
            return
        }
        if quiet, model.mode == .collapsed { panel.ignoresMouseEvents = true; return }
        let core = visibleRect()
        var inside = core.insetBy(dx: -2, dy: -2).contains(mouse)
        if model.mode == .collapsed {
            let local = CGPoint(x: mouse.x - core.midX, y: core.maxY - mouse.y)
            inside = inside || ActivityLayout(coreSize: model.currentSize, slots: model.activitySlots).contains(local)
        }
        panel.ignoresMouseEvents = !(inside || model.isShelfDragInProgress || draggingFiles && model.isExpanded)
    }

    /// Пока курсор стоит в строке быстрого ввода, уход мыши чёлку не сворачивает.
    /// То же с системным окном загрузки языков, прикреплённым к чёлке.
    private var isTyping: Bool { [.quick, .notes].contains(model.tab) && model.isExpanded && (panel.isKeyWindow || panel.attachedSheet != nil || model.quick.voice.isActive) }

    /// Отдаём клавиатуру обратно: само окно остаётся на экране, поэтому система этого не сделает.
    private func releaseKeyboard() {
        guard panel.isKeyWindow, panel.attachedSheet == nil else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        if !surfaceHidden { panel.orderFrontRegardless() }
    }

    // MARK: Раскрытие

    func setExpanded(_ expand: Bool, pinned: Bool, tab: PanelTab? = nil) {
        guard !normalSurfaceHidden || !expand else { return }
        guard expand || normalSurfaceHidden || !model.isShelfDragInProgress else { return }
        expandWork?.cancel(); expandWork = nil
        collapseWork?.cancel(); collapseWork = nil
        self.pinned = expand && pinned
        if let tab, tab != model.tab { model.tab = tab }
        guard expand != model.isExpanded else { return }

        if expand {
            peekWork?.cancel(); peekWork = nil
            withAnimation(Self.open) {
                model.isExpanded = true
                model.peek = nil
            }
            if #available(macOS 15.0, *) { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
            model.media.onExpand()
        } else {
            model.clearShelfReveal()
            releaseKeyboard()
            model.quick.voice.cancel()
            withAnimation(Self.close) {
                model.isExpanded = false
                model.dropTargeted = false
            }
            if model.tab == .shelf, model.shelf.items.isEmpty, !model.isChoosingPDFCompression { model.tab = .home }
        }
        updateMouseThrough()
        if !expand { presentNextDeferredPeek() }
    }

    // MARK: «Выезд»

    func present(_ p: Peek) {
        guard !model.presentationActive else { return }
        if model.recording.isRecording || quiet && !DeferredPeekQueue.isUrgent(p.style) {
            model.deferredPeeks.append(p)
            return
        }
        if p.waits, sessionLocked {   // и звук тоже — после входа
            model.deferredPeeks.append(p)
            return
        }
        if model.isExpanded, !model.recording.isPreparingCapture, p.waits || DeferredPeekQueue.waitsForCollapse(p.style) {
            // Звук — сразу, карточка — после сворачивания и уже без повторного звука.
            if let s = p.sound, Prefs.bool(Prefs.notifySound) { NSSound(named: s)?.play() }
            var waiting = p
            waiting.sound = nil
            model.deferredPeeks.append(waiting)
            return
        }
        guard !model.isExpanded, !model.recording.isPreparingCapture else { return }
        if let id = model.peek?.alertID {
            // Напоминание не перебиваем; снимок показываем сразу, а напоминание вернётся после него.
            guard p.style == .screenshot else { model.deferredPeeks.append(p); return }
            model.alerts.showAgain(id)
        }
        if let s = p.sound, Prefs.bool(Prefs.notifySound) { NSSound(named: s)?.play() }
        guard !sessionLocked else {
            // «Время вышло» дождётся входа.
            if p.style == .timer { var waiting = p; waiting.sound = nil; model.deferredPeeks.append(waiting) }
            return
        }
        let animation = p.style == .screenshot ? Animation.easeOut(duration: 0.12)
            : (model.peek == nil ? Self.peekIn : .easeInOut(duration: 0.25))
        withAnimation(animation) { model.peek = p }
        schedulePeekHide(after: p.duration)
        updateMouseThrough()
    }

    // MARK: Напоминания и встречи: ждут ответа

    private func alertArrived() {
        alertSoundWaits = true
        if !model.presentationActive, !model.recording.isRecording { playAlertSound() }
        showAlert(after: 20)
    }

    private func playAlertSound() {
        guard alertSoundWaits else { return }
        alertSoundWaits = false
        if Prefs.bool(Prefs.notifySound) { NSSound(named: "Glass")?.play() }
    }

    /// Через `seconds` карточка сожмётся в колокольчик, если курсор не на ней.
    @discardableResult private func showAlert(after seconds: Double) -> Bool {
        alertHoverWork?.cancel(); alertHoverWork = nil
        guard !normalSurfaceHidden, !model.isExpanded, let alert = model.alerts.next else { return false }
        let card = model.card(for: alert)
        withAnimation(model.peek == nil ? Self.peekIn : .easeInOut(duration: 0.25)) { model.peek = card }
        model.alerts.shown()
        playAlertSound()
        schedulePeekHide(after: seconds)
        updateMouseThrough()
        return true
    }

    /// Навели на колокольчик — карточка возвращается, пока курсор на ней.
    private func hoverAlert(_ p: NSPoint) {
        let core = rect(for: model.size(for: .collapsed))
        func over(_ p: NSPoint) -> Bool {
            model.mode == .collapsed && ActivityLayout(coreSize: core.size, slots: model.activitySlots).containsAlert(CGPoint(x: p.x - core.midX, y: core.maxY - p.y))
        }
        guard over(p), NSEvent.pressedMouseButtons == 0 else { alertHoverWork?.cancel(); alertHoverWork = nil; return }
        guard alertHoverWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.alertHoverWork = nil
                if over(self.cursor()) { self.showAlert(after: 1.5) }
            }
        }
        alertHoverWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }

    func tapPeek() {
        // Сначала действие, потом скрытие: иначе при быстром автоскрытии колбэк мог потеряться.
        let action = model.peek?.action, answered = model.peek?.alertID != nil
        if let action { action() }
        hidePeek(answered: answered)
    }

    private func schedulePeekHide(after seconds: Double) {
        peekWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Пока курсор на уведомлении — не прячем.
                if self.model.peek != nil, self.visibleRect().contains(self.cursor()) {
                    self.schedulePeekHide(after: 1.5)
                } else {
                    if let id = self.model.peek?.alertID, !Prefs.bool(Prefs.keepAlerts) { self.model.alerts.expire(id) }
                    self.hidePeek()
                }
            }
        }
        peekWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// answered — на карточку ответили: следом показываем то, что ещё ждёт.
    private func hidePeek(answered: Bool = false) {
        peekWork?.cancel(); peekWork = nil
        guard model.peek != nil else { return }
        withAnimation(Self.close) { model.peek = nil }
        updateMouseThrough()
        presentNextDeferredPeek(anyAlert: answered)
    }

    private func presentNextDeferredPeek(anyAlert: Bool = false) {
        guard !model.isExpanded, model.peek == nil else { return }
        if anyAlert || model.alerts.hasUnshown, showAlert(after: 20) { return }
        guard !model.recording.isRecording, !surfaceHidden, let next = model.deferredPeeks.next(urgentOnly: quiet) else { return }
        present(next)
    }

    // MARK: Мышь и перетаскивание файлов

    private func startMonitoring() {
        let move: (NSEvent) -> Void = { [weak self] e in
            Task { @MainActor in self?.mouseMoved(dragging: e.type == .leftMouseDragged) }
        }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: move) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { e in move(e); return e }) { monitors.append(m) }
        let key: (NSEvent) -> Void = { [weak self] e in Task { @MainActor in self?.screenshotKeyDown(e) } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: key) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { e in key(e); return e }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            let changeCount = NSPasteboard(name: .drag).changeCount
            let point = NSEvent.mouseLocation
            let primary = event.type == .leftMouseDown
            Task { @MainActor in
                if primary { self?.model.screenshots.beginSelection(at: point) }
                self?.mouseDown(changeCount: changeCount)
            }
        }) { monitors.append(m) }
        // Global monitors exclude our own windows. Snapshot synchronously before
        // a shelf tile receives mouseDown and before any sub-threshold drag.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown { self?.model.screenshots.beginSelection(at: NSEvent.mouseLocation) }
                self?.mouseDown(changeCount: NSPasteboard(name: .drag).changeCount)
            }
            return event
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] event in
            let point = NSEvent.mouseLocation
            let clipboard = event.modifierFlags.contains(.control)
            Task { @MainActor in self?.mouseUp(at: point, copiesToClipboard: clipboard) }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.mouseUp(at: NSEvent.mouseLocation, copiesToClipboard: event.modifierFlags.contains(.control))
            }
            return event
        }) { monitors.append(m) }
    }

    /// Системные снимки: рамка ⇧⌘4, запись ⇧⌘5, отмена Esc, окно по пробелу.
    private func screenshotKeyDown(_ e: NSEvent) {
        guard !sessionLocked, !e.isARepeat else { return }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if mods == [.command, .shift] {
            switch e.keyCode {
            case 20: model.screenshots.prepareCapture(entireScreen: true)
            case 21: model.screenshots.prepareCapture(entireScreen: false)
            case 23: model.screenshots.cancelSelection(); model.recording.prepareNativeCapture()
            default: break
            }
        } else if mods.isEmpty {
            if e.keyCode == 53 { model.screenshots.cancelSelection() }
            if e.keyCode == 49 { model.screenshots.toggleWindowSelection() }
        }
    }

    /// Сочетание «Развернуть чёлку» из любой программы.
    func hotkeyPressed() {
        guard !sessionLocked, !model.captureOverlaysHidden else { return }
        setExpanded(!model.isExpanded, pinned: !model.isExpanded)
    }

    private func mouseUp(at point: CGPoint, copiesToClipboard: Bool) {
        model.screenshots.endSelection(at: point, copiesToClipboard: copiesToClipboard)
        dragEnded()
    }

    private func hotRect() -> NSRect {
        rect(for: model.size(for: .collapsed))
            .insetBy(dx: 0, dy: -3)
    }
    private func expandedRect() -> NSRect { rect(for: model.size(for: .expanded)).insetBy(dx: -12, dy: -12) }

    func mouseMoved(dragging: Bool) {
        // У самой чёлки решаем по свежим данным, а не по прошлой проверке.
        if !model.isExpanded, hotRect().insetBy(dx: -40, dy: -30).contains(cursor()), Date().timeIntervalSince(lastFullscreenCheck) > 0.5 { checkFullscreen() }
        guard !surfaceHidden else { return }
        if model.showsCompactRecording { updateMouseThrough(); return }
        let p = cursor()
        if model.isShelfDragInProgress {
            draggingFiles = false
            expandWork?.cancel(); expandWork = nil
            collapseWork?.cancel(); collapseWork = nil
            updateMouseThrough()
            return
        }
        if dragging { dragMoved(p) }
        updateMouseThrough()

        if model.isExpanded {
            if expandedRect().contains(p) {
                pinned = false
                collapseWork?.cancel(); collapseWork = nil
            } else if !pinned, !isTyping, !pressedOutside, !draggingFiles, !model.shelf.isDraggingOut, collapseWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        guard !self.isTyping, !self.pressedOutside else { self.collapseWork = nil; return }
                        self.setExpanded(false, pinned: false)
                    }
                }
                collapseWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
            }
            return
        }
        guard !quiet else { expandWork?.cancel(); expandWork = nil; return }
        hoverAlert(p)
        guard Prefs.bool(Prefs.expandOnHover), !dragging, buttons() == 0, !model.recording.isRecording else {
            expandWork?.cancel(); expandWork = nil
            return
        }
        // Раскрываем только над самой чёлкой: по «выезду» можно спокойно кликнуть.
        if hotRect().contains(p) {
            guard expandWork == nil else { return }
            let w = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.expandWork = nil
                    guard !self.surfaceHidden, !self.quiet, !self.model.isExpanded, !self.model.recording.isRecording,
                          Prefs.bool(Prefs.expandOnHover), self.buttons() == 0,
                          self.hotRect().contains(self.cursor()) else { return }
                    self.setExpanded(true, pinned: false)
                }
            }
            expandWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: w)
        } else {
            expandWork?.cancel(); expandWork = nil
        }
    }

    private func mouseDown(changeCount: Int) {
        dragRouting.mouseDown(changeCount: changeCount)
        // AppKit may consume mouse-up when finishing the previous native drop.
        // Every new press starts with fresh state, even for the same file URL.
        if draggingFiles || model.incomingDragID != nil {
            draggingFiles = false
            model.clearIncomingDrag()
        }
        guard model.isExpanded, !model.isShelfDragInProgress, panel.attachedSheet == nil else { return }
        if !expandedRect().contains(NSEvent.mouseLocation) {
            if model.translatorIsOpen { pressedOutside = true } else { setExpanded(false, pinned: false) }
        }
    }

    /// Тащат файл к чёлке — раскрываемся сразу на полке.
    private func dragMoved(_ p: NSPoint, nativeEntry: Bool = false) {
        guard !normalSurfaceHidden else { return }
        let pb = NSPasteboard(name: .drag)
        guard dragRouting.acceptsExternalDrag(changeCount: pb.changeCount,
                                             containsFiles: pb.types?.contains(.fileURL) == true,
                                             ownSourceActive: model.isShelfDragInProgress,
                                             mouseIsDown: NSEvent.pressedMouseButtons & 1 != 0,
                                             nativeEntry: nativeEntry) else { return }
        let near = hotRect().insetBy(dx: -40, dy: -30)
        if !model.isExpanded, near.contains(p) {
            draggingFiles = true
            setExpanded(true, pinned: false, tab: .shelf)
        } else if model.isExpanded, expandedRect().contains(p) {
            draggingFiles = true
            if model.translatorIsOpen, FileKind.of((pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []) == .image { return }
            if model.tab != .shelf { withAnimation(.easeInOut(duration: 0.25)) { model.tab = .shelf } }
        }
        if draggingFiles, model.dragFiles.isEmpty {
            model.beginDrag((pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [])
        }
    }

    private func dragEnded() {
        if pressedOutside {
            pressedOutside = false
            if model.isExpanded, !expandedRect().contains(NSEvent.mouseLocation) { setExpanded(false, pinned: false) }
        }
        guard draggingFiles else { return }
        draggingFiles = false
        let token = model.incomingDragID
        // зоны не убираем сразу: отпускание мыши приходит раньше, чем файл доставлен в зону
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            Task { @MainActor in
                guard let token else { return }
                self?.model.clearIncomingDrag(expected: token)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            Task { @MainActor in self?.mouseMoved(dragging: false) }
        }
    }
}
