import AppKit
import SwiftUI

private struct ScrollContentFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private struct ScrollViewportKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

private final class ThinScrollState: ObservableObject {
    let space = UUID()
    @Published var content = CGRect.zero
    @Published var viewport = CGSize.zero
    @Published var hovered = false
    @Published var scrolling = false
    private var fade: DispatchWorkItem?

    func update(_ frame: CGRect) {
        guard frame != content else { return }
        let moved = abs(frame.minX - content.minX) > 0.5 || abs(frame.minY - content.minY) > 0.5
        content = frame
        guard moved else { return }
        scrolling = true
        fade?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scrolling = false }
        fade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }
    deinit { fade?.cancel() }
}

/// Keep native scrolling and accessibility; the passive position indicator has
/// no track and appears only while scrolling or hovering the list.
struct ThinScrollView<Content: View>: View {
    var axis: Axis.Set = .vertical
    @ViewBuilder var content: () -> Content
    @StateObject private var state = ThinScrollState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(axis, showsIndicators: false) {
            content()
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: ScrollContentFrameKey.self,
                                           value: geometry.frame(in: .named(state.space)))
                })
                .background(NativeScrollPosition { frame, viewport in
                    if state.viewport != viewport { state.viewport = viewport }
                    state.update(frame)
                }.frame(width: 0, height: 0))
        }
        .coordinateSpace(name: state.space)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: ScrollViewportKey.self, value: geometry.size)
        })
        .onPreferenceChange(ScrollContentFrameKey.self) { state.update($0) }
        .onPreferenceChange(ScrollViewportKey.self) { state.viewport = $0 }
        .onHover { state.hovered = $0 }
        .overlay(alignment: axis == .horizontal ? .bottomLeading : .topTrailing) {
            indicator
                .opacity(state.hovered || state.scrolling ? 0.65 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.hovered || state.scrolling)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var indicator: some View {
        let horizontal = axis == .horizontal
        let viewport = horizontal ? state.viewport.width : state.viewport.height
        let extent = horizontal ? state.content.width : state.content.height
        let offset = horizontal ? -state.content.minX : -state.content.minY
        if viewport > 0, extent > viewport + 1 {
            let track = max(0, viewport - 4)
            let length = min(track, max(20, track * viewport / extent))
            let progress = min(max(offset / (extent - viewport), 0), 1)
            Capsule().fill(.white.opacity(0.6))
                .frame(width: horizontal ? length : 3, height: horizontal ? 3 : length)
                .offset(x: horizontal ? 2 + progress * (track - length) : -2,
                        y: horizontal ? -2 : 2 + progress * (track - length))
        }
    }
}

/// NSClipView reports wheel and programmatic scrolling even when AppKit moves
/// its document without causing a new SwiftUI geometry preference pass.
private struct NativeScrollPosition: NSViewRepresentable {
    var changed: (CGRect, CGSize) -> Void

    final class Probe: NSView {
        var changed: ((CGRect, CGSize) -> Void)?
        private weak var scroll: NSScrollView?
        private var observers: [NSObjectProtocol] = []
        private var pending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachLater()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachLater()
        }
        func attachLater() {
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }
        private func attach() {
            guard let container = enclosingScrollView else { return }
            if scroll !== container {
                observers.forEach(NotificationCenter.default.removeObserver)
                observers = []
                scroll = container
                let clip = container.contentView
                clip.postsBoundsChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                        object: clip, queue: .main) { [weak self] _ in
                    self?.publishLater()
                })
                if let document = container.documentView {
                    document.postsFrameChangedNotifications = true
                    observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                                            object: document, queue: .main) { [weak self] _ in
                        self?.publishLater()
                    })
                }
            }
            publish()
        }
        /// Уведомление приходит и посреди раскладки SwiftUI — менять состояние в этот момент нельзя.
        private func publishLater() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in self?.pending = false; self?.publish() }
        }
        private func publish() {
            guard let scroll, let document = scroll.documentView else { return }
            let bounds = scroll.contentView.bounds
            let vertical = document.isFlipped ? bounds.minY : document.bounds.height - bounds.maxY
            changed?(CGRect(x: -bounds.minX, y: -vertical, width: document.bounds.width, height: document.bounds.height), bounds.size)
        }
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
    func makeNSView(context: Context) -> Probe {
        let view = Probe(frame: .zero)
        view.changed = changed
        return view
    }
    func updateNSView(_ view: Probe, context: Context) {
        view.changed = changed
        view.attachLater()
    }
}

/// Forms keep Apple's interactive scrollers, with an overlay style scoped to
/// this window rather than changing the user's system-wide scroll preferences.
private struct OverlayScrollbars: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureLater()
        }
        func configureLater() {
            DispatchQueue.main.async { [weak self] in
                guard let root = self?.window?.contentView else { return }
                self?.configure(root)
            }
        }
        private func configure(_ view: NSView) {
            if let scroll = view as? NSScrollView {
                scroll.scrollerStyle = .overlay
                scroll.autohidesScrollers = true
                scroll.verticalScroller?.controlSize = .small
                scroll.horizontalScroller?.controlSize = .small
            }
            for child in view.subviews { configure(child) }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ view: Probe, context: Context) { view.configureLater() }
}

extension View {
    func overlayScrollbars() -> some View { background(OverlayScrollbars().frame(width: 0, height: 0)) }
}
