import AppKit
import SwiftUI

/// A local mouse-down must snapshot the drag pasteboard before small pointer
/// movements. Otherwise its previous contents look like a new external drag.
struct FileDragRouting {
    private(set) var mouseDownChangeCount: Int
    init(changeCount: Int) { mouseDownChangeCount = changeCount }
    mutating func mouseDown(changeCount: Int) { mouseDownChangeCount = changeCount }
    func acceptsExternalDrag(changeCount: Int, containsFiles: Bool, ownSourceActive: Bool,
                             mouseIsDown: Bool = true, nativeEntry: Bool = false) -> Bool {
        mouseIsDown && !ownSourceActive && containsFiles && (nativeEntry || changeCount != mouseDownChangeCount)
    }
    static func showsExternalDropZones(incomingFiles: Bool, ownSourceActive: Bool) -> Bool {
        incomingFiles && !ownSourceActive
    }
}

/// Both delayed cleanup and content inspection must belong to the same drag.
struct ExternalDragSession {
    private(set) var id: UUID?
    mutating func begin() -> UUID {
        let value = UUID()
        id = value
        return value
    }
    func isCurrent(_ value: UUID) -> Bool { id == value }
    @discardableResult mutating func clear(expected value: UUID? = nil) -> Bool {
        if let value, id != value { return false }
        id = nil
        return true
    }
}

/// Плитка файла на полке, нативная часть: перетаскивание наружу (Рабочий стол, Finder, Telegram…),
/// двойной клик и контекстное меню. Перетаскивание SwiftUI из окна-панели над чёлкой работает ненадёжно,
/// поэтому здесь обычная AppKit-сессия NSDraggingSession.
/// ⌘-клик — выделение: тащить можно сразу несколько выделенных плиток.
struct FileDragSource: NSViewRepresentable {
    let urls: [URL]
    let shelf: ShelfStore
    var onSelect: () -> Void
    var onBegin: () -> Void
    var onEnd: ([URL], NSDragOperation) -> Void
    var onOpen: () -> Void
    var onHover: (Bool) -> Void
    var menu: () -> NSMenu

    func makeNSView(context: Context) -> FileDragView {
        FileDragView(frame: CGRect(x: 0, y: 0, width: 84, height: 104))
    }

    func updateNSView(_ v: FileDragView, context: Context) {
        v.urls = urls
        v.shelf = shelf
        v.onSelect = onSelect
        v.onBegin = onBegin
        v.onEnd = onEnd
        v.onOpen = onOpen
        v.onHover = onHover
        v.makeMenu = menu
    }
}

final class FileDragView: NSView, NSDraggingSource {
    static let shelfReorderType = NSPasteboard.PasteboardType("app.notchhub.shelf-reorder")
    private static weak var pressedSource: FileDragView?
    // AppKit can run a nested drag loop while SwiftUI updates the shelf. Keep
    // its source alive until the native session's completion is delivered.
    private static var currentSource: FileDragView?
    static var ownsCurrentShelfDrag: Bool { pressedSource != nil || currentSource != nil }
    var urls: [URL] = []
    weak var shelf: ShelfStore?
    private(set) var activeURLs: [URL] = []
    var onSelect: () -> Void = {}
    var onBegin: () -> Void = {}
    var onEnd: ([URL], NSDragOperation) -> Void = { _, _ in }
    var onOpen: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    var makeMenu: () -> NSMenu = { NSMenu() }

    private var endDrag: ((NSDragOperation) -> Void)?
    private var downEvent: NSEvent?
    private var tracking: NSTrackingArea?
    private var preserveShelfItem = false

    /// A copy to our own converter or shelf is not a completed handoff to another
    /// app. Keep the original shelf entry; conversion results are added separately.
    func preserveShelfItemForCurrentDrag() { preserveShelfItem = true }

    static func preserveCurrentShelfDrag() { currentSource?.preserveShelfItemForCurrentDrag() }

    /// ⌘ narrows the mask to `.generic`; without it our own wheel could not
    /// receive a shelf file while ⇧⌘ is held.
    static func sourceOperations(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .generic] : [.copy, .generic]
    }

    static func pasteboardWriter(for url: URL, reorderable: Bool) -> NSPasteboardWriting {
        guard reorderable else { return url as NSURL }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setString("1", forType: shelfReorderType)
        return item
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1 {
            onSelect()
            downEvent = nil
            if Self.pressedSource === self { Self.pressedSource = nil }
            return
        }
        downEvent = event
        Self.pressedSource = self
        if event.clickCount == 2 { onOpen() }
    }

    override func mouseUp(with event: NSEvent) {
        downEvent = nil
        if Self.pressedSource === self { Self.pressedSource = nil }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = downEvent, !urls.isEmpty else { return }
        let a = down.locationInWindow, b = event.locationInWindow
        guard hypot(b.x - a.x, b.y - a.y) > 3 else { return }
        downEvent = nil

        let icon = NSWorkspace.shared.icon(forFile: urls[0].path)
        icon.size = NSSize(width: 56, height: 56)
        let p = convert(a, from: nil)
        let items = urls.map { NSDraggingItem(pasteboardWriter: Self.pasteboardWriter(for: $0, reorderable: shelf != nil)) }
        items.first?.setDraggingFrame(NSRect(x: p.x - 28, y: p.y - 28, width: 56, height: 56), contents: icon)
        let draggedURLs = urls
        activeURLs = draggedURLs
        let completion = onEnd
        endDrag = { completion(draggedURLs, $0) }
        preserveShelfItem = false
        Self.currentSource = self
        onBegin()
        let session = beginDraggingSession(with: items, event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    override func scrollWheel(with event: NSEvent) {
        if let shelfScroll = enclosingScrollView as? ShelfScrollContainer { shelfScroll.scrollWheel(with: event) }
        else { super.scrollWheel(with: event) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.sourceOperations(for: context)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let completion = endDrag
        endDrag = nil
        activeURLs = []
        if Self.currentSource === self { Self.currentSource = nil }
        if Self.pressedSource === self { Self.pressedSource = nil }
        downEvent = nil
        let reported = preserveShelfItem ? NSDragOperation() : operation
        preserveShelfItem = false
        completion?(reported)
    }
}

/// Пункт меню с замыканием.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) не используется") }

    @objc private func run() { handler() }
}
