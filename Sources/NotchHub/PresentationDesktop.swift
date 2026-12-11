import AppKit
import CoreGraphics

/// Covers the Finder icon layer while keeping app windows above it. The
/// desktop underneath is untouched, including after a crash or force quit.
@MainActor
final class PresentationDesktop {
    private var panels: [NSPanel] = []

    func show() {
        let previous = panels
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.hasShadow = false
            panel.contentView = DesktopBackdrop(screen: screen)
            panel.orderFrontRegardless()
            return panel
        }
        previous.forEach { $0.orderOut(nil) }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }
}

private final class DesktopBackdrop: NSView {
    private let image: NSImage?
    private let color: NSColor
    private let scaling: NSImageScaling
    private let allowsClipping: Bool

    init(screen: NSScreen) {
        let workspace = NSWorkspace.shared
        image = workspace.desktopImageURL(for: screen).flatMap { NSImage(contentsOf: $0) }
        let options = workspace.desktopImageOptions(for: screen)
        color = options?[.fillColor] as? NSColor ?? NSColor(calibratedWhite: 0.12, alpha: 1)
        scaling = (options?[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
        allowsClipping = options?[.allowClipping] as? Bool ?? true
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { return nil }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        dirtyRect.fill()
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        if scaling == .scaleAxesIndependently {
            image.draw(in: bounds)
            return
        }
        let x = bounds.width / image.size.width, y = bounds.height / image.size.height
        let fit = allowsClipping ? max(x, y) : min(x, y)
        let scale: CGFloat
        switch scaling {
        case .scaleNone: scale = 1
        case .scaleProportionallyDown: scale = min(1, fit)
        default: scale = fit
        }
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height))
    }
}
