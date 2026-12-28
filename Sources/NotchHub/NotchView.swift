import SwiftUI

// MARK: - Форма «чёлки»: вогнутые верхние углы + скруглённый низ

struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = min(bottomRadius, rect.height / 2, (rect.width - 2 * t) / 2)
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t),
                       control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY),
                       control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b),
                       control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                       control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Тот же контур с вырезом внутри: через него видна только тень снаружи формы.
struct NotchCutout: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var inset: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        p.addPath(NotchShape(topRadius: topRadius, bottomRadius: bottomRadius).path(in: rect.insetBy(dx: inset, dy: inset)))
        return p
    }
}

// MARK: - Появление содержимого

/// Содержимое проявляется и чуть «доезжает» до размера вместе с формой — без размытия:
/// размытие большой панели на каждом кадре и давало подтормаживание.
struct RevealModifier: ViewModifier {
    let active: Bool
    var blur: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 0.92 : 1, anchor: .top)
            .blur(radius: active ? blur : 0)
    }
}

extension AnyTransition {
    static var notchContent: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: RevealModifier(active: true), identity: RevealModifier(active: false))
                .animation(.spring(response: 0.45, dampingFraction: 0.86).delay(0.06)),
            removal: .modifier(active: RevealModifier(active: true), identity: RevealModifier(active: false))
                .animation(.easeIn(duration: 0.12)))
    }

    static var peekContent: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: RevealModifier(active: true, blur: 4), identity: RevealModifier(active: false, blur: 4))
                .animation(.spring(response: 0.45, dampingFraction: 0.86).delay(0.08)),
            removal: .modifier(active: RevealModifier(active: true), identity: RevealModifier(active: false))
                .animation(.easeIn(duration: 0.12)))
    }
}

// MARK: - Корневой вид

/// Одна чёрная форма, которая растёт из чёлки. Содержимое уже лежит в итоговом размере
/// и открывается вместе с формой — так выглядит Dynamic Island.
struct NotchView: View {
    @ObservedObject var model: AppModel
    // Содержимое и высота панели обновляются за один проход: иначе форма может остаться прежней, а календарь — обрезанным.
    @ObservedObject private var quick: QuickInputModel
    @ObservedObject private var notes: NotesStore
    @ObservedObject private var translator: TranslatorModel
    init(model: AppModel) { self.model = model; quick = model.quick; notes = model.quick.notes; translator = model.quick.translator }
    @AppStorage(Prefs.panelOpacity) private var panelOpacity = 1.0
    @AppStorage(Prefs.language) private var language = "auto"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if model.showsCompactRecording {
                CompactRecordingControls(recording: model.recording, coreSize: model.size(for: .collapsed))
            } else {
                notchContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var notchContent: some View {
        let mode = model.mode
        let size = model.size(for: mode)
        let r = model.radii(for: mode)
        let shape = NotchShape(topRadius: r.top, bottomRadius: r.bottom)

        return ZStack(alignment: .top) {
            if mode == .expanded {
                ExpandedView(model: model)
                    .frame(width: model.size(for: .expanded).width, height: model.size(for: .expanded).height, alignment: .top)
                    .transition(model.recording.isRecording || reduceMotion ? .identity : .notchContent)
            } else {
                VStack(spacing: 0) {
                    Color.clear.frame(height: model.geometry.notchHeight)
                    if mode == .peek, let p = model.peek {
                        Group {
                            if let b = p.battery {
                                HeadphonesPeekView(battery: b, icon: p.icon, tap: { model.onPeekTap?() })
                            } else {
                                PeekView(peek: p, tap: { model.onPeekTap?() }, close: { model.onPeekClose?() })
                            }
                        }
                            .frame(width: model.size(for: .peek).width - 2 * r.top, height: model.peekContentHeight)
                            .id(p.id)
                            .transition(reduceMotion || p.style == .screenshot ? .opacity : .peekContent)
                    }
                }
                .transition(model.recording.isRecording ? .identity : .opacity.animation(.easeOut(duration: 0.12)))
            }
        }
        .id(language)   // сменили язык — перерисовываем содержимое
        .frame(width: size.width, height: size.height, alignment: .top)
        .background {
            // Один и тот же чёрный с плотностью из настроек — во всех режимах,
            // включая свёрнутую чёлку.
            ExpandedPanelSurface(opacity: panelOpacity)
        }
        .clipShape(shape)
        .background {
            // Есть и у свёрнутой чёлки, только невидимо: появившись при раскрытии, размытие сразу встало бы
            // в полный размер и светлым полем обогнало чёрную форму.
            if PanelBlur.isNeeded(opacity: panelOpacity, reduceTransparency: reduceTransparency) {
                PanelBlur(topRadius: r.top, bottomRadius: r.bottom).opacity(mode == .collapsed ? 0 : 1).allowsHitTesting(false)
            }
        }
        .contentShape(shape)
        .modifier(NotchFileDrop(model: model, enabled: mode != .expanded))
        .onTapGesture { if mode == .collapsed { model.onToggleRequest?(true) } }
        .accessibilityActions {
            if mode == .collapsed {
                Button(tr("Открыть основную панель", "Open main panel")) { model.onToggleRequest?(true) }
            }
        }
        // Одна тень у формы, а не у каждого текста внутри — это заметно легче на каждом кадре анимации.
        .background {
            let pad: CGFloat = 40
            shape.fill(Color.black)
                .padding(pad)
                .shadow(color: .black.opacity(mode == .collapsed ? 0 : 0.5), radius: mode == .expanded ? 20 : 12, y: 8)
                .mask(NotchCutout(topRadius: r.top, bottomRadius: r.bottom, inset: pad).fill(style: FillStyle(eoFill: true)))
                .padding(-pad)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if mode == .collapsed { ActivityBubblesView(model: model) }
        }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: model.quickHeight)
        .transaction { if reduceMotion { $0.animation = nil } }
    }
}

// MARK: - «Выезд»: одна строка под чёлкой

struct PeekView: View {
    let peek: Peek
    let tap: () -> Void      // основное действие (или закрыть, если действия нет)
    let close: () -> Void

    var body: some View {
        Button { if let open = peek.open { close(); open() } else { tap() } } label: {
            HStack(spacing: 12) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(peek.title)
                        .font(.system(size: TextSize.regular, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(peek.subtitle)
                        .font(.system(size: TextSize.small))
                        .foregroundStyle(Theme.tertiary)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                ForEach(peek.extra) { item in
                    Button { close(); item.action() } label: {
                        Text(item.title).font(.system(size: TextSize.small, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.fillStrong)).contentShape(Capsule())
                            .fixedSize()
                    }.buttonStyle(PressStyle())
                }
                if peek.open != nil { Button(action: tap) { trailing.contentShape(Capsule()).fixedSize() }.buttonStyle(PressStyle()) } else { trailing }
                if peek.action != nil || peek.style == .screenshot {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: TextSize.mini, weight: .bold))
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Theme.fillStrong))
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                    .help(tr("Закрыть", "Close"))
                }
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    @ViewBuilder private var leading: some View {
        if let img = peek.image {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous))
                .shadow(color: peek.tint.opacity(0.5), radius: 8)
        } else {
            ZStack {
                Circle().fill((peek.style == .timer ? Color.white : peek.tint).opacity(0.18))
                Image(systemName: peek.icon).font(.system(size: TextSize.regular, weight: .bold))
                    .foregroundStyle(peek.style == .timer ? .white : peek.tint)
            }
            .frame(width: 34, height: 34)
        }
    }

    @ViewBuilder private var trailing: some View {
        if let t = peek.actionTitle {
            Text(t)
                .font(.system(size: TextSize.body, weight: .medium))
                .foregroundStyle(Theme.onSilver)
                .padding(.horizontal, 12).frame(height: ControlMetrics.height)
                .background(SilverGlass(filled: true))
        } else if peek.style == .screenshot {
            ProgressView().controlSize(.small).padding(.horizontal, 6)
                .accessibilityHidden(true)
        } else if let pct = peek.percent {
            // Скачанное почти целиком — не перегрузка: красным здесь пугать нечем.
            let color = peek.style == .headphones ? Theme.green : Theme.silver
            ZStack {
                Circle().stroke(Theme.fillStrong, lineWidth: 3)
                Circle().trim(from: 0, to: min(max(pct / 100, 0), 1))
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(pct.rounded()))")
                    .font(.system(size: TextSize.mini, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .frame(width: 28, height: 28)
        } else if peek.style == .track {
            EqualizerBars(color: peek.tint).frame(width: 18, height: 14)
        }
    }
}

// MARK: - Мелкие элементы

/// Крутится, пока идёт работа (например, конвертация или загрузка).
struct WorkingSpinner: View {
    var symbol = "sparkle"
    var color = Theme.spinner

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(color)
                .rotationEffect(.degrees(t * 180))
        }
    }
}

struct MiniRing: View {
    let fraction: Double
    let color: Color
    var body: some View {
        ZStack {
            Circle().stroke(Theme.fillStrong, lineWidth: 2.5)
            Circle().trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct EqualizerBars: View {
    var color = Theme.music
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 1 : ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let h = 0.3 + 0.7 * abs(sin(t * (3.1 + Double(i) * 0.9) + Double(i)))
                    Capsule().fill(color).frame(width: 2.5, height: 12 * h)
                }
            }
            .frame(height: 12)
        }
    }
}

struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct IconButton: View {
    let symbol: String
    let size: CGFloat
    var tint: Color = .white
    let action: () -> Void
    @StateObject private var hover = Box(false)

    init(_ symbol: String, size: CGFloat = TextSize.small, tint: Color = .white, action: @escaping () -> Void) {
        self.symbol = symbol
        self.size = size
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint.opacity(hover.value ? 1 : 0.75))
                .frame(width: max(26, size + 12), height: max(26, size + 12))
                .background(Circle().fill(Color.white.opacity(hover.value ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover.value = $0 }
    }
}
