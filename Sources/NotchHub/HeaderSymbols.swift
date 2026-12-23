import AppKit
import SwiftUI

enum PanelHeaderMetrics {
    static let symbolSize: CGFloat = 12
    /// Свои иконки рисуются на сетке 24 с полями: кадр 17 pt даёт ту же видимую высоту,
    /// что SF Symbols 12 pt medium (≈13 pt чернил у house/envelope/timer).
    static let glyphSize: CGFloat = 17
    static let symbolFrame: CGFloat = 18
    static let slot: CGFloat = 30
    static let compactSlot: CGFloat = 26
    static let height: CGFloat = 28
    static let spacing: CGFloat = 2
    static let compactSpacing: CGFloat = 1
    static let runningTimerWidth: CGFloat = 56
}

private struct PanelHeaderSlotWidthKey: EnvironmentKey {
    static let defaultValue = PanelHeaderMetrics.slot
}

extension EnvironmentValues {
    var panelHeaderSlotWidth: CGFloat {
        get { self[PanelHeaderSlotWidthKey.self] }
        set { self[PanelHeaderSlotWidthKey.self] = newValue }
    }
}

/// One optical size, stroke weight and hit area for both navigation and actions.
/// State is expressed by the capsule, while the symbol retains its outline.
struct PanelHeaderIcon: View {
    let symbol: String
    var selected = false
    var tint: Color = .white
    @Environment(\.panelHeaderSlotWidth) private var slotWidth

    init(_ symbol: String, selected: Bool = false, tint: Color = .white) {
        self.symbol = symbol
        self.selected = selected
        self.tint = tint
    }

    var body: some View {
        glyph
            .foregroundStyle(tint.opacity(selected ? 1 : 0.78))
            .frame(width: PanelHeaderMetrics.symbolFrame, height: PanelHeaderMetrics.symbolFrame)
            .frame(width: slotWidth, height: PanelHeaderMetrics.height)
            .background(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0)))
            .contentShape(Rectangle())
    }

    @ViewBuilder private var glyph: some View {
        if let kind = TabGlyph.Kind(symbol: symbol) {
            TabGlyphView(kind: kind, size: PanelHeaderMetrics.glyphSize)
        } else {
            Image(systemName: symbol)
                .font(.system(size: PanelHeaderMetrics.symbolSize, weight: .medium))
                .symbolRenderingMode(.monochrome)
        }
    }
}

// MARK: - Собственные иконки вкладок (Design/icons-tabs, сетка 24×24)

/// Контур с круглыми концами; точки — отдельной заливкой. Штрих ≈1.1 pt на экране.
/// Рисуется как шаблонный NSImage, а не как Shape: метка Menu на macOS (.borderlessButton)
/// переносит в NSPopUpButton только Image/Text, и Shape в ней просто исчезал (так пропал таймер).
struct TabGlyphView: View {
    let kind: TabGlyph.Kind
    let size: CGFloat

    var body: some View {
        Image(nsImage: TabGlyph.image(kind, size: size))
            .renderingMode(.template)
            .frame(width: size, height: size)
    }
}

extension TabGlyph {
    static let strokeOnGrid: CGFloat = 1.55   // при 17 pt → 1.1 pt

    private static var cache: [String: NSImage] = [:]

    static func image(_ kind: Kind, size: CGFloat) -> NSImage {
        let key = "\(kind)-\(size)"
        if let hit = cache[key] { return hit }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(strokeOnGrid * size / 24)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(TabGlyph(kind: kind, part: .stroke).path(in: rect).cgPath)
            ctx.strokePath()
            ctx.addPath(TabGlyph(kind: kind, part: .fill).path(in: rect).cgPath)
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }
}

struct TabGlyph: Shape {
    enum Kind {
        case home, tray, calendar, gauge, cup, mail, timer, gear, pencil, tools

        init?(symbol: String) {
            switch symbol {
            case "house": self = .home
            case "tray": self = .tray
            case "calendar": self = .calendar
            case "speedometer": self = .gauge
            case "cup.and.saucer": self = .cup
            case "envelope": self = .mail
            case "timer": self = .timer
            case "gearshape": self = .gear
            case "square.and.pencil": self = .pencil
            case "square.grid.2x2": self = .tools
            default: return nil
            }
        }
    }
    enum Part { case stroke, fill }
    let kind: Kind
    let part: Part

    func path(in rect: CGRect) -> Path {
        var p = SVGPathBuilder()
        switch (kind, part) {
        case (.home, .stroke):
            p.parse("M4.5 10.6 L12 4.4 L19.5 10.6 V18.8 a1.2 1.2 0 0 1 -1.2 1.2 H14.6 V14.8 a.8 .8 0 0 0 -.8 -.8 H10.2 a.8 .8 0 0 0 -.8 .8 V20 H5.7 a1.2 1.2 0 0 1 -1.2 -1.2 Z")
        case (.tray, .stroke):
            p.parse("M3.8 13.4 L6.2 6.6 a1.2 1.2 0 0 1 1.1 -.8 H16.7 a1.2 1.2 0 0 1 1.1 .8 L20.2 13.4 V17.8 a1.8 1.8 0 0 1 -1.8 1.8 H5.6 a1.8 1.8 0 0 1 -1.8 -1.8 Z")
            p.parse("M3.8 13.4 H8.4 L9.8 15.4 H14.2 L15.6 13.4 H20.2")
        case (.calendar, .stroke):
            p.path.addRoundedRect(in: CGRect(x: 4, y: 5.6, width: 16, height: 14), cornerSize: CGSize(width: 3.2, height: 3.2))
            p.parse("M4 10.2 H20 M8.4 3.6 V7 M15.6 3.6 V7")
        case (.calendar, .fill):
            p.path.addEllipse(in: CGRect(x: 12 - 1.25, y: 15 - 1.25, width: 2.5, height: 2.5))
        case (.gauge, .stroke):
            p.parse("M6.48 18.32 A7.8 7.8 0 1 1 17.52 18.32 M12 12.8 L15.3 9.5")
        case (.gauge, .fill):
            p.path.addEllipse(in: CGRect(x: 12 - 1.3, y: 12.8 - 1.3, width: 2.6, height: 2.6))
        case (.cup, .stroke):
            p.parse("M5 9.6 H15.8 V12.8 a5 5 0 0 1 -5 5 H10 a5 5 0 0 1 -5 -5 Z")
            p.parse("M15.8 10.6 H17 a2.3 2.3 0 0 1 0 4.6 H15.6")
            p.parse("M8.6 3.8 q1.1 1.3 0 2.6 M12.2 3.8 q1.1 1.3 0 2.6 M4.4 20.4 H17.4")
        case (.mail, .stroke):
            p.path.addRoundedRect(in: CGRect(x: 3.6, y: 5.8, width: 16.8, height: 12.8), cornerSize: CGSize(width: 2.8, height: 2.8))
            p.parse("M4.8 7.6 L12 12.9 L19.2 7.6")
        case (.timer, .stroke):
            p.path.addEllipse(in: CGRect(x: 12 - 7.2, y: 13.6 - 7.2, width: 14.4, height: 14.4))
            p.parse("M12 13.6 V9.8 M10 3.4 H14 M18.2 6.6 L19.4 5.4")
        case (.gear, .stroke):
            p.parse("M18.11 10.48 L20.12 10.84 L20.12 13.16 L18.11 13.52 L17.40 15.25 L18.56 16.92 L16.92 18.56 L15.25 17.40 L13.52 18.11 L13.16 20.12 L10.84 20.12 L10.48 18.11 L8.75 17.40 L7.08 18.56 L5.44 16.92 L6.60 15.25 L5.89 13.52 L3.88 13.16 L3.88 10.84 L5.89 10.48 L6.60 8.75 L5.44 7.08 L7.08 5.44 L8.75 6.60 L10.48 5.89 L10.84 3.88 L13.16 3.88 L13.52 5.89 L15.25 6.60 L16.92 5.44 L18.56 7.08 L17.40 8.75 Z")
            p.path.addEllipse(in: CGRect(x: 12 - 2.6, y: 12 - 2.6, width: 5.2, height: 5.2))
        case (.tools, .stroke):   // три плитки и круг: набор разных инструментов
            for (x, y) in [(4.6, 4.6), (4.6, 13.2), (13.2, 13.2)] {
                p.path.addRoundedRect(in: CGRect(x: x, y: y, width: 6.2, height: 6.2), cornerSize: CGSize(width: 1.8, height: 1.8))
            }
            p.path.addEllipse(in: CGRect(x: 13.2, y: 4.6, width: 6.2, height: 6.2))
        case (.pencil, .stroke):
            p.parse("M4.8 19.2 L5.7 15.3 L15.5 5.5 a1.5 1.5 0 0 1 2.1 0 L18.5 6.4 a1.5 1.5 0 0 1 0 2.1 L8.7 18.3 Z M13.7 7.3 L16.7 10.3")
        default:
            break
        }
        let scale = min(rect.width, rect.height) / 24
        return p.path.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                 tx: rect.midX - 12 * scale, ty: rect.midY - 12 * scale))
    }
}

/// Небольшой разбор SVG-путей: M L H V Q A Z (и строчные); дуги — только окружности.
struct SVGPathBuilder {
    var path = Path()
    private var current = CGPoint.zero
    private var start = CGPoint.zero

    mutating func parse(_ d: String) {
        var tokens: [String] = []
        var number = ""
        func flush() { if !number.isEmpty { tokens.append(number); number = "" } }
        for ch in d {
            if ch.isLetter { flush(); tokens.append(String(ch)) }
            else if ch == " " || ch == "," { flush() }
            else if ch == "-" { flush(); number = "-" }
            else if ch == "." && number.contains(".") { flush(); number = "." }
            else { number.append(ch) }
        }
        flush()
        var i = 0
        var command = "M"
        func next() -> CGFloat { defer { i += 1 }; return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0 }
        while i < tokens.count {
            if tokens[i].first?.isLetter == true { command = tokens[i]; i += 1 }
            let rel = command == command.lowercased()
            let base = rel ? current : .zero
            switch command.uppercased() {
            case "M":
                let pt = CGPoint(x: base.x + next(), y: base.y + next())
                path.move(to: pt); current = pt; start = pt
                command = rel ? "l" : "L"
            case "L":
                let pt = CGPoint(x: base.x + next(), y: base.y + next())
                path.addLine(to: pt); current = pt
            case "H":
                let pt = CGPoint(x: (rel ? current.x : 0) + next(), y: current.y)
                path.addLine(to: pt); current = pt
            case "V":
                let pt = CGPoint(x: current.x, y: (rel ? current.y : 0) + next())
                path.addLine(to: pt); current = pt
            case "Q":
                let c = CGPoint(x: base.x + next(), y: base.y + next())
                let pt = CGPoint(x: base.x + next(), y: base.y + next())
                path.addQuadCurve(to: pt, control: c); current = pt
            case "A":
                let r = next(); _ = next(); _ = next()
                let large = next() != 0
                let sweep = next() != 0
                let pt = CGPoint(x: base.x + next(), y: base.y + next())
                addArc(to: pt, radius: r, large: large, sweep: sweep); current = pt
            case "Z":
                path.closeSubpath(); current = start
            default:
                i += 1
            }
        }
    }

    /// SVG F.6.5 для окружности без поворота.
    private mutating func addArc(to end: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
        let x1 = (current.x - end.x) / 2, y1 = (current.y - end.y) / 2
        var r = radius
        let d2 = x1 * x1 + y1 * y1
        guard d2 > 0 else { return }
        if d2 > r * r { r = sqrt(d2) }
        let coef: CGFloat = (large != sweep ? 1 : -1) * sqrt(max(0, (r * r - d2) / d2))
        let cx1 = coef * y1, cy1 = -coef * x1
        let center = CGPoint(x: cx1 + (current.x + end.x) / 2, y: cy1 + (current.y + end.y) / 2)
        let a1 = atan2(y1 - cy1, x1 - cx1), a2 = atan2(-y1 - cy1, -x1 - cx1)
        path.addArc(center: center, radius: r, startAngle: .radians(Double(a1)), endAngle: .radians(Double(a2)),
                    clockwise: !sweep)
    }
}
