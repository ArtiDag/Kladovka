import AppKit
import SwiftUI

/// Cancellation suppresses the rest of one physical drag, including repeated
/// timer ticks after AppKit has already delivered the drop.
struct WheelGestureState {
    private(set) var isTracking = false
    private(set) var isSuppressed = false
    var canPresent: Bool { isTracking && !isSuppressed }
    mutating func begin() { isTracking = true; isSuppressed = false }
    mutating func cancel() { isSuppressed = true }
    mutating func end() { isTracking = false; isSuppressed = true }

    static func mode(for flags: NSEvent.ModifierFlags, shortcuts: WheelShortcuts = WheelShortcuts()) -> ConvertMode? {
        shortcuts.mode(for: flags)
    }
}

@MainActor
final class WheelModel: ObservableObject {
    enum Target: Equatable { case none, center, sector(Int) }
    typealias DescriptionLoader = @Sendable ([URL]) async -> String
    typealias InspectionLoader = @Sendable ([URL]) async -> Set<String>

    @Published var mode: ConvertMode = .formats
    @Published var urls: [URL] = []
    @Published var actions: [ConvertAction] = []
    @Published var hovered: Target = .none
    @Published var info = ""
    @Published var blocked: Set<String> = []
    @Published private(set) var isValidating = false
    @Published private(set) var isActive = false
    @Published private(set) var isArmed = false
    @Published private(set) var sessionID: UUID?

    private let descriptionLoader: DescriptionLoader
    private let inspectionLoader: InspectionLoader
    private var descriptionTask: Task<Void, Never>?
    private var inspectionTask: Task<Void, Never>?
    private var snapshots: [ConvertMode: [[ConvertAction]]] = [:]
    private var consumed = false
    private var page = 0
    private var armOrigin: CGPoint?
    private var moreSince: TimeInterval?
    private var moreTurned = false

    /// Movement that shows intent when the wheel could not open under the pointer.
    static let armDistance: CGFloat = 8
    static let moreDwell: TimeInterval = 0.35

    init(describe: @escaping DescriptionLoader = { urls in
        await Shell.background { WheelModel.describe(urls) }
    }, inspect: @escaping InspectionLoader = { urls in
        await Shell.background {
            var result = Converter.blockedActions(urls)
            if urls.count > 1, Converter.canCombinePDF(urls),
               !Converter.acceptsContent(actionID: "multi.pdf", urls: urls) {
                result.insert("multi.pdf")
            }
            return result
        }
    }) {
        descriptionLoader = describe
        inspectionLoader = inspect
    }

    var kind: FileKind { FileKind.of(urls) }
    var presentationSize: CGSize { WheelGeometry.size(for: actions.count) }
    var selectionHint: String? {
        isArmed ? nil : tr("Сдвинь курсор", "Move the pointer")
    }

    func load(_ input: [URL], mode: ConvertMode) {
        cancel()
        var seen = Set<String>()
        let files = input.filter { $0.isFileURL && seen.insert($0.standardizedFileURL.path).inserted }
        guard !files.isEmpty else { return }
        urls = Converter.ordered("multi.pdf", files)
        let token = UUID()
        sessionID = token
        isActive = true
        isValidating = true
        consumed = false
        setMode(mode)
        let payload = urls
        let describe = descriptionLoader
        let inspect = inspectionLoader
        descriptionTask = Task { [weak self] in
            let value = await describe(payload)
            guard !Task.isCancelled, let self, self.isActive, self.sessionID == token else { return }
            self.info = value
        }
        inspectionTask = Task { [weak self] in
            let value = await inspect(payload)
            guard !Task.isCancelled, let self, self.isActive, self.sessionID == token else { return }
            // Keep the exact slot IDs, count and hover position. A late check
            // disables a slot rather than moving another command under a cursor.
            self.blocked = value
            self.isValidating = false
        }
    }

    nonisolated static func describe(_ urls: [URL]) -> String {
        if urls.count > 1 { return tr("\(urls.count) \(Cleanup.filesRu(urls.count))", "\(urls.count) files") }
        guard let file = urls.first else { return "" }
        return diskText(Cleanup.size(of: file))
    }

    func setMode(_ value: ConvertMode) {
        if mode == value, snapshots[value] != nil { return }
        mode = value
        if snapshots[value] == nil { snapshots[value] = Catalog.wheelPages(for: urls, mode: value, blocked: blocked) }
        page = 0
        actions = snapshots[value]?.first ?? []
        hovered = .none
        isArmed = false
        armOrigin = nil
        moreSince = nil
        moreTurned = false
    }

    /// «Ещё» keeps its slot on every page, so the pointer stays on it.
    func nextPage() {
        guard isActive, !consumed, let pages = snapshots[mode], pages.count > 1 else { return }
        page = (page + 1) % pages.count
        actions = pages[page]
    }

    func isMore(_ target: Target) -> Bool {
        guard case .sector(let index) = target, actions.indices.contains(index) else { return false }
        return actions[index].id == Catalog.moreID
    }

    /// A drag cannot click, so resting on «Ещё» turns the page — once per visit.
    func advanceDwell(at time: TimeInterval) {
        guard isActive, isArmed, !consumed, isMore(hovered) else { moreSince = nil; moreTurned = false; return }
        guard !moreTurned else { return }
        guard let since = moreSince else { moreSince = time; return }
        if time - since >= Self.moreDwell { moreTurned = true; nextPage() }
    }

    func isEnabled(_ action: ConvertAction) -> Bool {
        action.available && !blocked.contains(action.id)
        && !(isValidating && Converter.requiresContentValidation(actionID: action.id, urls: urls))
    }

    func unavailableReason(_ action: ConvertAction) -> String? {
        if !action.available { return action.hint ?? tr("Недоступно", "Unavailable") }
        if blocked.contains(action.id) { return tr("Не подходит этому файлу", "Unavailable for this file") }
        if isValidating, Converter.requiresContentValidation(actionID: action.id, urls: urls) {
            return tr("Проверяю файл…", "Checking the file…")
        }
        return nil
    }

    /// Normally the wheel opens with the pointer in its center and is armed at
    /// once. Beside a screen edge a short deliberate movement arms it instead.
    func updateHover(_ target: Target, at point: CGPoint? = nil) {
        guard isActive, !consumed else { return }
        if !isArmed {
            if target == .center { isArmed = true }
            else if let point {
                if let armOrigin {
                    if hypot(point.x - armOrigin.x, point.y - armOrigin.y) >= Self.armDistance { isArmed = true }
                } else { armOrigin = point }
            }
        }
        if hovered != target { hovered = target }
    }

    func canAccept(_ target: Target) -> Bool {
        guard isActive, !consumed, isArmed, case .sector(let index) = target,
              actions.indices.contains(index), actions[index].id != Catalog.moreID else { return false }
        return isEnabled(actions[index])
    }

    /// Validate the real drag payload and consume before invoking any callback.
    /// Results are always computed from our original ordered, deduplicated URLs.
    func consumeDrop(_ target: Target, urls payload: [URL]) -> ConvertAction? {
        guard !payload.isEmpty, payload.allSatisfy(\.isFileURL), canAccept(target),
              Self.paths(payload) == Self.paths(urls), case .sector(let index) = target else { return nil }
        consumed = true
        return actions[index]
    }

    private static func paths(_ urls: [URL]) -> Set<String> { Set(urls.map { $0.standardizedFileURL.path }) }

    func cancel() {
        descriptionTask?.cancel(); descriptionTask = nil
        inspectionTask?.cancel(); inspectionTask = nil
        sessionID = nil
        isActive = false
        isValidating = false
        isArmed = false
        consumed = false
        page = 0
        armOrigin = nil
        moreSince = nil
        moreTurned = false
        hovered = .none
        urls = []
        actions = []
        info = ""
        blocked = []
        snapshots.removeAll()
    }

    deinit { descriptionTask?.cancel(); inspectionTask?.cancel() }
}

@MainActor
final class WheelController {
    private let model: WheelModel
    private let panel: NSPanel
    private var shortcuts = WheelShortcuts()
    private let dropView: WheelDropView
    private var monitors: [Any] = []
    private var timer: Timer?
    private var dragCount = 0
    private var hideWork: DispatchWorkItem?
    private var sessionLocked = false
    private var captureHidden = false
    private var suspended: Bool { sessionLocked || captureHidden }
    private var gesture = WheelGestureState()
    private var anchor: NSPoint?
    private let hint = WheelHintPanel()
    private var hintPlan = WheelHintPlan(allowed: false)
    var hintHidden: () -> Bool = { false }
    var onRun: ((ConvertAction, [URL], NSPoint) -> Void)?

    init() {
        let model = WheelModel()
        self.model = model
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: WheelGeometry.panelSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.panel = panel
        let drop = WheelDropView(frame: NSRect(x: 0, y: WheelGeometry.barHeight, width: WheelGeometry.wheelSize.width,
                                               height: WheelGeometry.wheelSize.height), model: model)
        dropView = drop
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // An explicit value also delivers events over fully transparent pixels,
        // which the thin gaps and the rim outside the ring need.
        panel.ignoresMouseEvents = false
        let container = NSView(frame: NSRect(origin: .zero, size: WheelGeometry.panelSize))
        let host = NSHostingView(rootView: WheelPanelView(model: model))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.addSubview(drop)
        panel.contentView = container
        drop.onDrop = { [weak self] target, files in self?.dropped(target, files) ?? false }
        drop.onEnd = { [weak self] in self?.cancelGesture() }
    }

    func start() {
        guard monitors.isEmpty else { return }
        // Keep the mouse monitor independent: key monitoring may be unavailable
        // without Accessibility, while normal file dragging needs no new access.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] _ in
            Task { @MainActor in self?.mouseDown() }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor in self?.cancelGesture() }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown { self?.mouseDown() }
                else if event.keyCode == 53 { self?.cancelGesture() }
            }
            return event
        }) { monitors.append(monitor) }
    }

    func setSessionLocked(_ locked: Bool) {
        sessionLocked = locked
        suspendGestureIfNeeded()
    }

    func setCaptureHidden(_ hidden: Bool) {
        captureHidden = hidden
        suspendGestureIfNeeded()
    }

    private func suspendGestureIfNeeded() {
        if suspended { cancelGesture(); timer?.invalidate(); timer = nil; gesture.end() }
    }

    private func mouseDown() {
        guard !suspended else { return }
        hideImmediately()
        gesture.begin()
        shortcuts = WheelShortcuts.load()
        hintPlan = WheelHintPlan(allowed: WheelHintPlan.isAllowed())
        dragCount = NSPasteboard(name: .drag).changeCount
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard !suspended else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            timer?.invalidate(); timer = nil
            gesture.end()
            hint.hide()
            hideSoon()
            return
        }
        guard gesture.canPresent else { return }
        guard Prefs.bool(Prefs.converterWheel) else { cancelGesture(); return }
        // Modifiers first: a plain drag costs no pasteboard round trips.
        guard let mode = WheelGestureState.mode(for: NSEvent.modifierFlags, shortcuts: shortcuts) else {
            // Hold-to-open: releasing the activation keys restores a normal file
            // drag. A later deliberate press starts a fresh model generation.
            if panel.isVisible { hideImmediately() }
            updateHint()
            return
        }
        hint.hide()
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != dragCount, pasteboard.types?.contains(.fileURL) == true else { return }
        if panel.isVisible {
            if mode != model.mode {
                model.setMode(mode)
                // Reopen under the pointer: the new wheel is ready to use at once.
                anchor = NSEvent.mouseLocation
                show(at: anchor!)
            }
            refreshHover()
            model.advanceDwell(at: ProcessInfo.processInfo.systemUptime)
            return
        }
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !files.isEmpty else { return }
        model.load(files, mode: mode)
        guard !model.actions.isEmpty else { model.cancel(); return }
        anchor = NSEvent.mouseLocation
        show(at: anchor!)
        refreshHover()
    }

    /// Файл тащат без клавиш: в первые разы подсказываем, что с ним можно сделать.
    private func updateHint() {
        let now = ProcessInfo.processInfo.systemUptime
        if hintPlan.needsProbe(at: now) {
            let pasteboard = NSPasteboard(name: .drag)
            hintPlan.probed(at: now, files: pasteboard.changeCount != dragCount && pasteboard.types?.contains(.fileURL) == true)
        }
        guard hintPlan.isVisible(at: now), !hintHidden() else { hint.hide(); return }
        hintPlan.count()
        hint.show(keys: shortcuts.formats.label, at: NSEvent.mouseLocation)
    }

    private func show(at point: NSPoint) {
        if !Prefs.bool(Prefs.wheelUsed) { UserDefaults.standard.set(true, forKey: Prefs.wheelUsed) }
        hideWork?.cancel(); hideWork = nil
        let visible = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame
        panel.setFrame(WheelGeometry.panelFrame(around: point, in: visible), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func refreshHover() {
        let point = NSEvent.mouseLocation
        dropView.updateHover(at: NSPoint(x: point.x - panel.frame.minX - dropView.frame.minX,
                                         y: point.y - panel.frame.minY - dropView.frame.minY))
    }

    private func hideImmediately() {
        hint.hide()
        hideWork?.cancel(); hideWork = nil
        panel.orderOut(nil)
        model.cancel()
        anchor = nil
    }

    private func cancelGesture() { gesture.cancel(); hideImmediately() }

    private func hideSoon() {
        guard panel.isVisible else { model.cancel(); return }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.hideImmediately() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func dropped(_ target: WheelModel.Target, _ files: [URL]) -> Bool {
        guard let run = onRun, let action = model.consumeDrop(target, urls: files) else { return false }
        let payload = model.urls
        let dropPoint = NSEvent.mouseLocation
        gesture.cancel()
        hideImmediately()
        run(action, payload, dropPoint)
        return true
    }

    deinit {
        timer?.invalidate()
        hideWork?.cancel()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
    }
}

/// The transparent receiver uses exactly the paths that WheelView paints.
final class WheelDropView: NSView {
    let model: WheelModel
    var onDrop: ((WheelModel.Target, [URL]) -> Bool)?
    var onEnd: (() -> Void)?

    init(frame: NSRect, model: WheelModel) {
        self.model = model
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// `.move` is never requested: some sources delete the original after it.
    static func operation(for mask: NSDragOperation) -> NSDragOperation {
        [.copy, .generic, .link].first { mask.contains($0) } ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        MainActor.assumeIsolated { model.updateHover(.none) }
    }
    override func draggingEnded(_ sender: NSDraggingInfo) { MainActor.assumeIsolated { onEnd?() } }
    override func cancelOperation(_ sender: Any?) { MainActor.assumeIsolated { onEnd?() } }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let value = target(at: convert(sender.draggingLocation, from: nil))
        return MainActor.assumeIsolated { model.canAccept(value) }
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let value = target(at: convert(sender.draggingLocation, from: nil))
        let files = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return MainActor.assumeIsolated {
            guard model.canAccept(value), !files.isEmpty else { return false }
            // Mark before invoking actions: AirDrop/Finder may run a nested
            // event loop and finish the source session during this callback.
            (sender.draggingSource as? FileDragView)?.preserveShelfItemForCurrentDrag()
            return onDrop?(value, files) ?? false
        }
    }
    static func acceptsDrop(_ target: WheelModel.Target) -> Bool {
        if case .sector = target { return true }
        return false
    }
    func updateHover(at nativePoint: NSPoint) {
        let value = target(at: nativePoint)
        MainActor.assumeIsolated { model.updateHover(value, at: nativePoint) }
    }
    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        let point = convert(sender.draggingLocation, from: nil)
        let value = target(at: point)
        return MainActor.assumeIsolated {
            model.updateHover(value, at: point)
            return model.canAccept(value) ? Self.operation(for: sender.draggingSourceOperationMask) : []
        }
    }
    func target(at nativePoint: NSPoint) -> WheelModel.Target {
        let topLeft = CGPoint(x: nativePoint.x, y: bounds.minY + bounds.maxY - nativePoint.y)
        return MainActor.assumeIsolated { WheelGeometry.target(at: topLeft, in: bounds, count: model.actions.count) }
    }
}
