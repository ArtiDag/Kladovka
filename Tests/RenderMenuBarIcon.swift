import AppKit

/// Renders the actual product template without creating a status item or window.
@main struct RenderMenuBarIcon {
    @MainActor static func main() throws {
        let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/icon-previews")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let brand = MenuBarBrandIcon.makeImage()
        guard brand.size == NSSize(width: 18, height: 18), brand.isTemplate else {
            throw failure("The product icon must be an 18×18 pt template")
        }
        guard let old = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: nil) else {
            throw failure("The previous system symbol is unavailable")
        }
        old.isTemplate = true

        func drawIcon(_ icon: NSImage, in rect: NSRect) {
            let aspect = min(rect.width / icon.size.width, rect.height / icon.size.height)
            let size = NSSize(width: icon.size.width * aspect, height: icon.size.height * aspect)
            let fitted = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                width: size.width, height: size.height)
            icon.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1,
                      respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }
        func bitmap(size: NSSize, scale: Int, drawing: () -> Void) throws -> NSBitmapImageRep {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { throw failure("Could not create bitmap") }
            context.cgContext.clear(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            drawing()
            rep.size = size
            return rep
        }
        func save(_ image: NSBitmapImageRep, _ name: String) throws {
            guard let png = image.representation(using: .png, properties: [:]) else { throw failure("Could not encode PNG") }
            try png.write(to: destination.appendingPathComponent(name + ".png"))
        }
        func tinted(_ icon: NSImage, scale: Int, appearance: NSAppearance) throws -> NSBitmapImageRep {
            try bitmap(size: NSSize(width: 18, height: 18), scale: scale) {
                appearance.performAsCurrentDrawingAppearance {
                    drawIcon(icon, in: NSRect(x: 0, y: 0, width: 18, height: 18))
                    NSColor.labelColor.setFill()
                    NSRect(x: 0, y: 0, width: 18, height: 18).fill(using: .sourceIn)
                }
            }
        }

        var scales: [[String: Any]] = []
        for scale in [1, 2, 4] {
            let rep = try bitmap(size: brand.size, scale: scale) {
                drawIcon(brand, in: NSRect(origin: .zero, size: brand.size))
            }
            var transparent = 0, painted = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    let alpha = rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
                    if alpha == 0 { transparent += 1 }
                    if alpha > 0 { painted += 1 }
                }
            }
            let corners = [(0, 0), (rep.pixelsWide - 1, 0), (0, rep.pixelsHigh - 1),
                           (rep.pixelsWide - 1, rep.pixelsHigh - 1)]
            guard painted > 0, transparent > 0,
                  corners.allSatisfy({ (rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 1) == 0 }) else {
                throw failure("The \(scale)× icon is empty or has an opaque background")
            }
            try save(rep, "menu-bar-icon-\(scale)x")
            scales.append(["scale": scale, "pixelsWide": rep.pixelsWide, "pixelsHigh": rep.pixelsHigh,
                           "paintedPixels": painted, "transparentPixels": transparent])
        }
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        for (name, appearance) in [("light", light), ("dark", dark)] {
            try save(tinted(brand, scale: 2, appearance: appearance), "menu-bar-icon-\(name)-2x")
        }
        let comparison = try bitmap(size: NSSize(width: 640, height: 280), scale: 2) {
            for (offset, appearance, title) in [(CGFloat(0), light, "Светлая тема"), (CGFloat(320), dark, "Тёмная тема")] {
                appearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(x: offset, y: 0, width: 320, height: 280).fill()
                    func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 12, strong: Bool = false) {
                        let attributes: [NSAttributedString.Key: Any] = [
                            .font: NSFont.systemFont(ofSize: size, weight: strong ? .semibold : .regular),
                            .foregroundColor: strong ? NSColor.labelColor : NSColor.secondaryLabelColor]
                        (text as NSString).draw(at: NSPoint(x: offset + x, y: y), withAttributes: attributes)
                    }
                    label(title, x: 20, y: 244, size: 14, strong: true)
                    for (icon, center, title) in [(old, CGFloat(92), "Было"), (brand, CGFloat(232), "Стало")] {
                        label(title, x: center - 18, y: 208, strong: true)
                        for (size, y) in [(CGFloat(18), CGFloat(166)), (CGFloat(72), CGFloat(54))] {
                            if let tint = try? tinted(icon, scale: size == 18 ? 2 : 8, appearance: appearance) {
                                let image = NSImage(size: NSSize(width: 18, height: 18))
                                image.addRepresentation(tint)
                                image.draw(in: NSRect(x: offset + center - size / 2, y: y, width: size, height: size))
                            }
                        }
                    }
                    label("18 pt", x: 20, y: 168)
                    label("×4", x: 20, y: 84)
                }
            }
        }
        try save(comparison, "menu-bar-icon-comparison")
        let metadata: [String: Any] = ["logicalWidth": brand.size.width, "logicalHeight": brand.size.height,
            "isTemplate": brand.isTemplate, "accessibilityDescription": brand.accessibilityDescription ?? "",
            "scales": scales,
            "comparison": "Actual template alpha tinted with AppKit labelColor for Aqua/Dark Aqua. Background uses windowBackgroundColor; live menu bar vibrancy depends on wallpaper."]
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            .write(to: destination.appendingPathComponent("menu-bar-icon-metadata.json"))
        print("PASS menu icon: 18×18 pt template; nonempty transparent 1×/2×/4×; \(destination.path)")
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "MenuBarIconPreview", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
