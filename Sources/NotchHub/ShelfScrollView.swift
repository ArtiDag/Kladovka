import AppKit
import SwiftUI

enum ShelfRowLayout {
    static let tileWidth: CGFloat = 84
    static let tileHeight: CGFloat = 104
    static let gap: CGFloat = 10
    static let inset: CGFloat = 5
    static let stride = tileWidth + gap

    static func width(_ count: Int) -> CGFloat {
        2 * inset + CGFloat(count) * tileWidth + CGFloat(max(0, count - 1)) * gap
    }

    static func insertion(at x: CGFloat, count: Int) -> Int {
        min(count, max(0, Int(floor((x - inset + tileWidth / 2 + gap) / stride))))
    }
}

/// Use one native scroll and drop surface for the shelf, including the gaps between tiles.
struct ShelfScrollView<Content: View>: NSViewRepresentable {
    let shelf: ShelfStore
    let count: Int
    let reveal: AppModel.ShelfReveal?
    let onInsertionChanged: (Int?) -> Void
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> ShelfScrollContainer {
        let scroll = ShelfScrollContainer()
        let host = NSHostingView(rootView: content())
        host.sizingOptions = []
        scroll.documentView = host
        return scroll
    }

    func updateNSView(_ scroll: ShelfScrollContainer, context: Context) {
        (scroll.documentView as? NSHostingView<Content>)?.rootView = content()
        scroll.shelf = shelf
        scroll.onInsertionChanged = onInsertionChanged
        scroll.updateWidth(ShelfRowLayout.width(count))
        scroll.reveal(reveal)
    }
}

final class ShelfScrollContainer: NSScrollView {
    weak var shelf: ShelfStore?
    var onInsertionChanged: (Int?) -> Void = { _ in }
    private var insertion: Int?
    private var requestedWidth: CGFloat = 0
    private var revealID: UUID?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        scrollerStyle = .overlay
        scrollerKnobStyle = .light
        hasHorizontalScroller = true
        autohidesScrollers = true
        horizontalScroller?.controlSize = .small
        verticalScrollElasticity = .none
        registerForDraggedTypes([FileDragView.shelfReorderType])
    }

    required init?(coder: NSCoder) { return nil }

    override func layout() {
        super.layout()
        updateDocumentFrame()
    }

    func updateWidth(_ width: CGFloat) {
        guard requestedWidth != width else { return }
        requestedWidth = width
        updateDocumentFrame()
    }

    private func updateDocumentFrame() {
        guard let documentView else { return }
        let size = NSSize(width: max(requestedWidth, contentSize.width), height: contentSize.height)
        if size != documentView.frame.size { documentView.setFrameSize(size) }
    }

    func reveal(_ request: AppModel.ShelfReveal?) {
        guard let request, request.id != revealID else { return }
        revealID = request.id
        DispatchQueue.main.async { [weak self] in
            guard let self, self.revealID == request.id, let index = self.shelf?.items.firstIndex(of: request.url) else { return }
            self.layoutSubtreeIfNeeded()
            self.scrollHorizontally(to: CGFloat(index) * ShelfRowLayout.stride)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 18)
        scrollHorizontally(to: contentView.bounds.minX - delta)
    }

    private func scrollHorizontally(to x: CGFloat) {
        guard let documentView else { return }
        let clip = contentView
        let limit = max(0, documentView.frame.width - clip.bounds.width)
        let offset = min(limit, max(0, x))
        guard offset != clip.bounds.minX else { return }
        clip.scroll(to: NSPoint(x: offset, y: clip.bounds.minY))
        reflectScrolledClipView(clip)
        flashScrollers()
    }

    private func localSource(_ sender: NSDraggingInfo) -> FileDragView? {
        guard let shelf, let source = sender.draggingSource as? FileDragView,
              source.shelf === shelf, !source.activeURLs.isEmpty else { return nil }
        return source
    }

    private func slot(at windowPoint: CGPoint) -> Int? {
        guard let documentView, let shelf else { return nil }
        return ShelfRowLayout.insertion(at: documentView.convert(windowPoint, from: nil).x, count: shelf.items.count)
    }

    private func updateInsertion(_ slot: Int?) {
        guard insertion != slot else { return }
        insertion = slot
        onInsertionChanged(slot)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard localSource(sender) != nil else { return [] }
        let clip = contentView
        let point = clip.convert(sender.draggingLocation, from: nil)
        let edge: CGFloat = 24
        let left = max(0, clip.bounds.minX + edge - point.x)
        let right = max(0, point.x - (clip.bounds.maxX - edge))
        if left > 0 || right > 0 { scrollHorizontally(to: clip.bounds.minX + (right - left) * 0.5) }
        updateInsertion(slot(at: sender.draggingLocation))
        return .copy
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    override func draggingExited(_ sender: NSDraggingInfo?) { updateInsertion(nil) }

    override func draggingEnded(_ sender: NSDraggingInfo) { updateInsertion(nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { updateInsertion(nil) }
        guard let source = localSource(sender), let index = slot(at: sender.draggingLocation),
              shelf?.reorder(source.activeURLs, at: index) == true else { return false }
        source.preserveShelfItemForCurrentDrag()
        return true
    }
}
