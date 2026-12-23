import SwiftUI

/// Coordinates are SwiftUI's top-left system (x right, y down). AppKit drag
/// locations must be flipped by the receiving NSView before calling target.
/// Hit testing is purely angular: the ring has no dead gaps, and the highlighted
/// sector is always the one that receives the file.
enum WheelGeometry {
    static let maxSectors = 6
    static let wheelSize = CGSize(width: 400, height: 400)
    /// Mode names and keys below the ring.
    static let barHeight: CGFloat = 24
    static let panelSize = CGSize(width: wheelSize.width, height: wheelSize.height + barHeight)
    static let innerRadius: CGFloat = 64
    static let outerRadius: CGFloat = 176
    /// Selection reaches a little past the ring, so a quick throw still counts.
    static let reach: CGFloat = 199
    /// One distance everywhere: between petals and around the central circle.
    static let gap: CGFloat = 8
    static let corner: CGFloat = 12
    static let labelInset: CGFloat = 9

    static func size(for count: Int) -> CGSize { wheelSize }
    static func centerPath(in bounds: CGRect) -> Path {
        Path(ellipseIn: CGRect(x: bounds.midX - innerRadius, y: bounds.midY - innerRadius,
                              width: innerRadius * 2, height: innerRadius * 2))
    }

    /// Keep the ring and the bar on screen; the transparent margin may overhang.
    static func panelFrame(around point: CGPoint, in visible: CGRect?) -> CGRect {
        var frame = CGRect(x: point.x - wheelSize.width / 2, y: point.y - wheelSize.height / 2 - barHeight,
                           width: panelSize.width, height: panelSize.height)
        guard let visible else { return frame }
        let margin = wheelSize.width / 2 - outerRadius
        frame.origin.x = min(max(frame.minX, visible.minX - margin), max(visible.minX - margin, visible.maxX - frame.width + margin))
        frame.origin.y = min(max(frame.minY, visible.minY), max(visible.minY, visible.maxY - frame.height + margin))
        return frame
    }

    static func sectorPath(index: Int, count: Int, in bounds: CGRect) -> Path {
        guard count > 0, count <= maxSectors, index >= 0, index < count else { return Path() }
        if count == 1 {
            let outer = Path(ellipseIn: CGRect(x: bounds.midX - outerRadius, y: bounds.midY - outerRadius,
                                               width: outerRadius * 2, height: outerRadius * 2)).cgPath
            let inner = Path(ellipseIn: CGRect(x: bounds.midX - innerRadius - gap, y: bounds.midY - innerRadius - gap,
                                               width: (innerRadius + gap) * 2, height: (innerRadius + gap) * 2)).cgPath
            return Path(outer.subtracting(inner))
        }
        let step = 360.0 / Double(count)
        let core = Petal(center: .degrees(-90 + Double(index) * step), step: .degrees(step),
                         inner: innerRadius + gap, outer: outerRadius, gap: gap, corner: corner).path(in: bounds).cgPath
        let rounded = core.copy(strokingWithWidth: corner * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
        // CoreGraphics boolean operations are available on our minimum macOS 13.
        // A union avoids winding cancellation where fill and stroke overlap.
        return Path(core.union(rounded))
    }

    /// A horizontal label on a diagonal sector needs less width than on the top sector.
    /// Use the same rounded outline as drawing and hit testing to reserve the margin.
    static func labelFrame(index: Int, count: Int, height: CGFloat, in bounds: CGRect, sector: Path) -> CGRect {
        let angle = (-90 + Double(index) * 360 / Double(count)) * .pi / 180
        let radius = (innerRadius + outerRadius) / 2 + 2
        let center = CGPoint(x: bounds.midX + radius * cos(angle), y: bounds.midY + radius * sin(angle))
        func frame(width: CGFloat) -> CGRect {
            CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        }
        func fits(width: CGFloat) -> Bool {
            let padded = frame(width: width).insetBy(dx: -labelInset, dy: -labelInset)
            let xs = [padded.minX, padded.midX, padded.maxX, min(padded.maxX, max(padded.minX, bounds.midX))]
            let ys = [padded.minY, padded.midY, padded.maxY, min(padded.maxY, max(padded.minY, bounds.midY))]
            return xs.allSatisfy { x in ys.allSatisfy { y in sector.contains(CGPoint(x: x, y: y)) } }
        }
        var minWidth: CGFloat = 0
        var maxWidth: CGFloat = 94
        for _ in 0..<8 {
            let candidate = (minWidth + maxWidth) / 2
            if fits(width: candidate) { minWidth = candidate } else { maxWidth = candidate }
        }
        return frame(width: floor(minWidth))
    }

    static func target(at point: CGPoint, in bounds: CGRect, count: Int) -> WheelModel.Target {
        guard point.x.isFinite, point.y.isFinite, bounds.width > 0, bounds.height > 0,
              bounds.contains(point), count >= 1, count <= maxSectors else { return .none }
        let dx = point.x - bounds.midX, dy = point.y - bounds.midY
        let distance = hypot(dx, dy)
        if distance <= innerRadius { return .center }
        guard distance <= reach else { return .none }
        let step = 2 * Double.pi / Double(count)
        let turn = (Double(atan2(dy, dx)) + .pi / 2 + step / 2 + 4 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        return .sector(min(Int(turn / step), count - 1))
    }
}

/// The inset core is expanded with a round stroke by WheelGeometry.sectorPath.
/// Parallel side offsets keep the visible gap constant from inside to outside.
struct Petal: Shape {
    var center: Angle
    var step: Angle
    var inner: CGFloat
    var outer: CGFloat
    var gap: CGFloat
    var corner: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let e = gap / 2 + corner
        let ri = inner + corner, ro = outer - corner
        guard ri > e, ro > e, ro > ri else { return Path() }
        let a0 = center.radians - step.radians / 2, a1 = center.radians + step.radians / 2
        let u0 = (cos: CGFloat(cos(a0)), sin: CGFloat(sin(a0)))
        let u1 = (cos: CGFloat(cos(a1)), sin: CGFloat(sin(a1)))
        let n0 = (x: -u0.sin * e, y: u0.cos * e)
        let n1 = (x: u1.sin * e, y: -u1.cos * e)
        let sI = (ri * ri - e * e).squareRoot(), sO = (ro * ro - e * e).squareRoot()
        func point(_ length: CGFloat, _ u: (cos: CGFloat, sin: CGFloat), _ n: (x: CGFloat, y: CGFloat)) -> CGPoint {
            CGPoint(x: c.x + length * u.cos + n.x, y: c.y + length * u.sin + n.y)
        }
        func angle(_ p: CGPoint) -> Angle { .radians(Double(atan2(p.y - c.y, p.x - c.x))) }
        let a = point(sI, u0, n0), b = point(sI, u1, n1)
        let oa = point(sO, u0, n0), ob = point(sO, u1, n1)
        var path = Path()
        path.addArc(center: c, radius: ri, startAngle: angle(a), endAngle: angle(b), clockwise: false)
        path.addArc(center: c, radius: ro, startAngle: angle(ob), endAngle: angle(oa), clockwise: true)
        path.closeSubpath()
        return path
    }
}

struct AnnularSector: Shape {
    var start: Angle
    var end: Angle
    var inner: CGFloat
    var outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addArc(center: c, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: c, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}
