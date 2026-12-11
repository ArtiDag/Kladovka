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

    static func mode(for flags: NSEvent.ModifierFlags) -> ConvertMode? {
        if flags.contains(.control) { return .actions }
        if flags.contains(.shift) { return flags.contains(.option) ? .tools : .formats }
        return nil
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
    private var snapshots: [ConvertMode: [ConvertAction]] = [:]
    private var consumed = false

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
        isArmed ? nil : tr("Проведи через центр", "Move through the center")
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
        if let snapshot = snapshots[value] {
            actions = snapshot
        } else {
            let snapshot = Catalog.wheelActions(for: urls, mode: value, blocked: blocked)
            snapshots[value] = snapshot
            actions = snapshot
        }
        hovered = .none
        isArmed = false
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

    func updateHover(_ target: Target) {
        guard isActive, !consumed else { return }
        if target == .center, !isArmed { isArmed = true }
        if hovered != target { hovered = target }
    }

    func canAccept(_ target: Target) -> Bool {
        guard isActive, !consumed, isArmed, case .sector(let index) = target,
              actions.indices.contains(index) else { return false }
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
    static let side: CGFloat = 380
    private let model: WheelModel
    private let panel: NSPanel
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
    var onRun: ((ConvertAction, [URL], NSPoint) -> Void)?

    init() {
        let model = WheelModel()
        self.model = model
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: WheelGeometry.wheelSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.panel = panel
        let drop = WheelDropView(frame: NSRect(origin: .zero, size: WheelGeometry.wheelSize), model: model)
        dropView = drop
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(origin: .zero, size: WheelGeometry.wheelSize))
        let host = NSHostingView(rootView: WheelView(model: model))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        drop.autoresizingMask = [.width, .height]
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
        dragCount = NSPasteboard(name: .drag).changeCount
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard !suspended else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            timer?.invalidate(); timer = nil
            gesture.end()
            hideSoon()
            return
        }
        guard gesture.canPresent else { return }
        guard Prefs.bool(Prefs.converterWheel) else { cancelGesture(); return }
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != dragCount, pasteboard.types?.contains(.fileURL) == true else { return }
        guard let mode = WheelGestureState.mode(for: NSEvent.modifierFlags) else {
            // Hold-to-open: releasing the activation keys restores a normal file
            // drag. A later deliberate press starts a fresh model generation.
            if panel.isVisible { hideImmediately() }
            return
        }
        if panel.isVisible {
            if mode != model.mode {
                model.setMode(mode)
                show(at: anchor ?? NSEvent.mouseLocation)
            }
            refreshHover()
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

    private func show(at point: NSPoint) {
        hideWork?.cancel(); hideWork = nil
        let size = model.presentationSize
        var frame = NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                           width: size.width, height: size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            let visible = screen.visibleFrame
            frame.origin.x = min(max(frame.minX, visible.minX), max(visible.minX, visible.maxX - size.width))
            frame.origin.y = min(max(frame.minY, visible.minY), max(visible.minY, visible.maxY - size.height))
        }
        panel.setFrame(frame, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func refreshHover() {
        let point = NSEvent.mouseLocation
        dropView.updateHover(at: NSPoint(x: point.x - panel.frame.minX, y: point.y - panel.frame.minY))
    }

    private func hideImmediately() {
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
        MainActor.assumeIsolated { model.updateHover(value) }
    }
    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        let value = target(at: convert(sender.draggingLocation, from: nil))
        return MainActor.assumeIsolated {
            model.updateHover(value)
            return model.canAccept(value) && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
        }
    }
    func target(at nativePoint: NSPoint) -> WheelModel.Target {
        let topLeft = CGPoint(x: nativePoint.x, y: bounds.minY + bounds.maxY - nativePoint.y)
        return MainActor.assumeIsolated { WheelGeometry.target(at: topLeft, in: bounds, count: model.actions.count) }
    }
}
