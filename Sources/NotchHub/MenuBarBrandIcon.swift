import AppKit

/// The application's drawer/notch mark, simplified for the menu bar.
/// A template image lets macOS supply its light, dark and selected-state tint.
@MainActor
enum MenuBarBrandIcon {
    static func makeImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: 3, y: 3))
            mark.line(to: NSPoint(x: 6, y: 3))
            mark.line(to: NSPoint(x: 6, y: 4.5))
            mark.curve(to: NSPoint(x: 8, y: 6.5),
                       controlPoint1: NSPoint(x: 6, y: 6), controlPoint2: NSPoint(x: 7, y: 6.5))
            mark.line(to: NSPoint(x: 10, y: 6.5))
            mark.curve(to: NSPoint(x: 12, y: 4.5),
                       controlPoint1: NSPoint(x: 11, y: 6.5), controlPoint2: NSPoint(x: 12, y: 6))
            mark.line(to: NSPoint(x: 12, y: 3))
            mark.line(to: NSPoint(x: 15, y: 3))
            mark.curve(to: NSPoint(x: 17, y: 5),
                       controlPoint1: NSPoint(x: 16.1, y: 3), controlPoint2: NSPoint(x: 17, y: 3.9))
            mark.line(to: NSPoint(x: 17, y: 13))
            mark.curve(to: NSPoint(x: 15, y: 15),
                       controlPoint1: NSPoint(x: 17, y: 14.1), controlPoint2: NSPoint(x: 16.1, y: 15))
            mark.line(to: NSPoint(x: 3, y: 15))
            mark.curve(to: NSPoint(x: 1, y: 13),
                       controlPoint1: NSPoint(x: 1.9, y: 15), controlPoint2: NSPoint(x: 1, y: 14.1))
            mark.line(to: NSPoint(x: 1, y: 5))
            mark.curve(to: NSPoint(x: 3, y: 3),
                       controlPoint1: NSPoint(x: 1, y: 3.9), controlPoint2: NSPoint(x: 1.9, y: 3))
            mark.close()
            mark.appendRect(NSRect(x: 3, y: 8, width: 12, height: 1))
            mark.windingRule = .evenOdd
            NSColor.black.setFill()
            mark.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = tr("Кладовка", "Kladovka")
        return image
    }
}
