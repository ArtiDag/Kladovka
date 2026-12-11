import SwiftUI

/// All weather symbols use the same rounded stroke and occupy one fixed slot.
/// `scene` — доля разовой сцены (0…1); nil — покой. В начале и в конце сцены
/// все смещения равны нулю, поэтому иконка возвращается в покой без скачка.
struct WeatherIconFrame: View {
    let phenomenon: WeatherPhenomenon
    var scene: Double? = nil

    private static let size = CGSize(width: 25, height: 22)
    /// Тот же белый, что у иконок панели.
    private let ink = Color.white.opacity(0.95)
    private var t: Double { scene ?? 0 }

    var body: some View {
        ZStack {
            switch phenomenon {
            case .sun:
                sun(width: 18.5, line: 1.5, pulse: bump(0.05, 0.85))
            case .moon:
                clearNight()
            case .partlyCloudyDay, .partlyCloudyNight:
                // Облако наплывает на светило на 5.5 pt и отходит обратно.
                let front = cloudFrame(width: 17, height: 10.5, x: -2.8 + 5.5 * bump(0.04, 0.96), y: 3)
                let night = phenomenon == .partlyCloudyNight
                behindCloud(front) {
                    Group {
                        if night { mark(.moon, width: 12, height: 12, line: 1.3) }
                        else { sun(width: 12, line: 1.3, pulse: 0) }
                    }
                    .offset(x: 5.5, y: -4.6)
                }
                cloud(front)
            case .overcast:
                // Туча проплывает: 3 pt вправо, 3 pt влево и обратно — ход 6 pt.
                cloud(cloudFrame(width: 19.5, height: 11.5, x: 3 * sin(2 * .pi * ramp(0.02, 0.98)), y: 0.5))
            case .fog:
                cloud(cloudFrame(width: 18.5, height: 10.5, y: -3.1))
                ForEach(0..<2) { row in
                    let drift = bump(0.05 + Double(row) * 0.1, 0.85 + Double(row) * 0.1)
                    Capsule().fill(ink.opacity(0.95 - 0.35 * drift))
                        .frame(width: row == 0 ? 13 : 10, height: 1.5)
                        .offset(x: (row == 0 ? 1.5 : -1.5) + CGFloat(drift) * (row == 0 ? 2.5 : -2.5), y: row == 0 ? 5.1 : 8.0)
                }
            case .drizzle, .rain, .freezingRain, .snow, .wetSnow:
                cloud(cloudFrame(width: 18.5, height: 10.5, y: -3.9))
                ForEach(0..<3) { index in precipitation(at: index) }
            case .thunder:
                cloud(cloudFrame(width: 18.5, height: 10.5, y: -3.9))
                // Короткая вспышка: яркий удар и слабый отсвет следом.
                let flash = max(bump(0.10, 0.26), 0.55 * bump(0.30, 0.42))
                ZStack {
                    mark(.bolt, width: 7, height: 9.5, line: 1.3)
                        .blur(radius: 2.2)
                        .opacity(0.9 * flash)
                    mark(.bolt, width: 7, height: 9.5, line: 1.3)
                        .opacity(0.82 + 0.18 * flash)
                }
                .scaleEffect(1 + 0.16 * flash)
                .offset(x: 0.8, y: 5.1)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// Диск и лучи отдельно: в сцене лучи один раз мягко вытягиваются и гаснут обратно.
    private func sun(width: CGFloat, line: CGFloat, pulse: Double) -> some View {
        ZStack {
            mark(.sunDisc, width: width, height: width, line: line)
            mark(.sunRays, width: width, height: width, line: line)
                .scaleEffect(1 + 0.13 * pulse)
                .opacity(1 - 0.25 * pulse)
        }
    }

    private func clearNight() -> some View {
        let turn = bump(0.04, 0.9)
        let twinkle = bump(0.25, 0.7)
        return ZStack {
            mark(.moon, width: 18.5, height: 18.5)
                .rotationEffect(.degrees(-12 * turn))
                .offset(x: -1.6)
            mark(.star, width: 4.5, height: 4.5, line: 1.1)
                .opacity(0.8 - 0.55 * sin(.pi * twinkle))
                .scaleEffect(1 + 0.35 * sin(2 * .pi * twinkle) * (1 - twinkle))
                .offset(x: 6.7, y: -5.2)
        }
    }

    private func cloudFrame(width: CGFloat, height: CGFloat, x: CGFloat = 0, y: CGFloat) -> CGRect {
        let center = CGPoint(x: Self.size.width / 2 + x, y: Self.size.height / 2 + y)
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    private func cloud(_ frame: CGRect) -> some View {
        mark(.cloud, width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private func behindCloud<Content: View>(_ frame: CGRect, @ViewBuilder content: () -> Content) -> some View {
        content().frame(width: Self.size.width, height: Self.size.height)
            .mask {
                CloudOcclusion(cloudFrame: frame).fill(style: FillStyle(eoFill: true))
            }
    }

    /// Капли и снежинки падают по очереди, гаснут и снова проявляются на месте.
    @ViewBuilder private func precipitation(at index: Int) -> some View {
        let frozen = phenomenon == .snow || phenomenon == .wetSnow && index != 1
        let ice = phenomenon == .freezingRain && index == 1
        let drizzle = phenomenon == .drizzle
        let (progress, opacity, lift) = precipitationMotion(at: index, frozen: frozen)
        let drop: CGFloat = frozen ? 4 : 5
        let x = CGFloat(index - 1) * 4.9
        let y: CGFloat = index == 1 ? 7.5 : 5.9
        Group {
            if frozen {
                mark(.snow, width: 5.2, height: 5.2, line: 1.1)
                    .rotationEffect(.degrees((index == 1 ? -50 : 40) * progress))
            } else if ice {
                mark(.ice, width: 3.9, height: 4.9, line: 1.1)
            } else if drizzle {
                Circle().fill(ink).frame(width: 1.9, height: 1.9)
            } else {
                mark(.rain, width: 2.7, height: 4.7, line: 1.3)
            }
        }
        .opacity(opacity)
        .offset(x: x + (frozen ? CGFloat(sin(progress * 2 * .pi)) * 1.6 : -CGFloat(progress) * 1.2),
                y: y + CGFloat(progress) * drop - CGFloat(lift))
    }

    func precipitationMotion(at index: Int, frozen: Bool) -> (progress: Double, opacity: Double, lift: Double) {
        let order = [1, 0, 2][index]               // середина первой, затем левая и правая
        let start = 0.04 + 0.15 * Double(order)
        let fallLength = frozen ? 0.42 : 0.30
        let fall = ramp(start, start + fallLength)
        let back = ramp(start + fallLength + 0.04, min(0.99, start + fallLength + 0.30))
        let falling = scene != nil && back == 0
        let progress = falling ? fall : 0
        let opacity = 0.87 * (falling ? (1 - fall) : (scene == nil ? 1 : back))
        return (progress, opacity, falling || scene == nil ? 0 : (1 - back) * 2)
    }

    private func mark(_ kind: WeatherMark.Kind, width: CGFloat, height: CGFloat, line: CGFloat = 1.5) -> some View {
        WeatherMark(kind: kind)
            .stroke(ink, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            .frame(width: width, height: height)
    }

    /// Плавный подъём 0 → 1 на отрезке сцены.
    private func ramp(_ start: Double, _ end: Double) -> Double {
        guard scene != nil else { return 0 }
        let u = min(1, max(0, (t - start) / (end - start)))
        return u * u * (3 - 2 * u)
    }

    /// Горка 0 → 1 → 0 с нулевой скоростью на концах.
    private func bump(_ start: Double, _ end: Double) -> Double {
        guard scene != nil else { return 0 }
        let u = min(1, max(0, (t - start) / (end - start)))
        let s = sin(.pi * u)
        return s * s
    }
}

/// Clear the back layer through the same outline used by the foreground cloud.
private struct CloudOcclusion: Shape {
    let cloudFrame: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(WeatherMark(kind: .cloud).path(in: cloudFrame))
        return path
    }
}

private struct WeatherMark: Shape {
    enum Kind { case cloud, sun, sunDisc, sunRays, moon, star, rain, snow, ice, bolt }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        var drawing = Path()
        switch kind {
        case .cloud:
            drawing.move(to: CGPoint(x: 4.6, y: 10.7))
            drawing.addCurve(to: CGPoint(x: 4.1, y: 3.8), control1: CGPoint(x: 0.1, y: 10.7), control2: CGPoint(x: -0.2, y: 4.9))
            drawing.addCurve(to: CGPoint(x: 14.0, y: 4.0), control1: CGPoint(x: 5.8, y: -0.3), control2: CGPoint(x: 12.5, y: -0.4))
            drawing.addCurve(to: CGPoint(x: 15.5, y: 10.7), control1: CGPoint(x: 20.5, y: 2.9), control2: CGPoint(x: 21.0, y: 10.7))
            drawing.closeSubpath()
        case .sun:
            drawing.addEllipse(in: CGRect(x: 5.6, y: 5.6, width: 8.8, height: 8.8))
            addRays(to: &drawing, count: 8, inner: 7.1, outer: 9.3)
        case .sunDisc:
            drawing.addEllipse(in: CGRect(x: 5.6, y: 5.6, width: 8.8, height: 8.8))
        case .sunRays:
            addRays(to: &drawing, count: 8, inner: 7.1, outer: 9.3)
        case .moon:
            drawing.move(to: CGPoint(x: 11.4, y: 1.4))
            drawing.addCurve(to: CGPoint(x: 10.1, y: 18.1), control1: CGPoint(x: 0.3, y: 2.8), control2: CGPoint(x: 0.9, y: 17.6))
            drawing.addCurve(to: CGPoint(x: 18.7, y: 11.6), control1: CGPoint(x: 14.5, y: 18.1), control2: CGPoint(x: 17.9, y: 15.4))
            drawing.addCurve(to: CGPoint(x: 11.4, y: 1.4), control1: CGPoint(x: 11.8, y: 14.4), control2: CGPoint(x: 6.9, y: 8.2))
            drawing.closeSubpath()
        case .star:
            drawing.move(to: CGPoint(x: 10, y: 2))
            drawing.addLine(to: CGPoint(x: 10, y: 18))
            drawing.move(to: CGPoint(x: 2, y: 10))
            drawing.addLine(to: CGPoint(x: 18, y: 10))
        case .rain:
            drawing.move(to: CGPoint(x: 14.5, y: 2.8))
            drawing.addLine(to: CGPoint(x: 5.5, y: 17.2))
        case .snow:
            addRays(to: &drawing, count: 6, inner: 0, outer: 8.0)
        case .ice:
            drawing.addLines([CGPoint(x: 10, y: 2.1), CGPoint(x: 17.5, y: 10),
                              CGPoint(x: 10, y: 17.9), CGPoint(x: 2.5, y: 10)])
            drawing.closeSubpath()
        case .bolt:
            drawing.addLines([CGPoint(x: 12.2, y: 1.6), CGPoint(x: 4, y: 11.5),
                              CGPoint(x: 9.3, y: 11.5), CGPoint(x: 7.8, y: 18.4),
                              CGPoint(x: 16, y: 8.5), CGPoint(x: 10.7, y: 8.5)])
            drawing.closeSubpath()
        }
        return drawing.applying(CGAffineTransform(a: rect.width / 20, b: 0, c: 0,
                                                  d: rect.height / (kind == .cloud ? 12 : 20),
                                                  tx: rect.minX, ty: rect.minY))
    }

    private func addRays(to path: inout Path, count: Int, inner: CGFloat, outer: CGFloat) {
        for index in 0..<count {
            let angle = CGFloat(index) * 2 * .pi / CGFloat(count)
            path.move(to: CGPoint(x: 10 + cos(angle) * inner, y: 10 + sin(angle) * inner))
            path.addLine(to: CGPoint(x: 10 + cos(angle) * outer, y: 10 + sin(angle) * outer))
        }
    }
}
