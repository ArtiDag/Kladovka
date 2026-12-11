import SwiftUI

enum ActivityKind: Equatable { case timer, download, awake }

struct ActivitySlots: Equatable {
    var left: ActivityKind?
    var right: ActivityKind?

    static func select(timer: Bool, download: Bool, awake: Bool) -> Self {
        // Текущий таймер и загрузка важнее постоянного режима удержания экрана.
        if timer { return Self(left: download ? .download : (awake ? .awake : nil), right: .timer) }
        if download { return Self(left: awake ? .awake : nil, right: .download) }
        return Self(left: awake ? .awake : nil, right: nil)
    }
}

struct ActivityLayout {
    let coreSize: CGSize
    let slots: ActivitySlots
    static let gap: CGFloat = 8
    var diameter: CGFloat { min(32, max(20, coreSize.height - 4)) }

    /// Координаты относительно центра верхней кромки чёлки, Y направлен вниз.
    var frames: [CGRect] {
        [slots.left.map { _ in CGRect(x: -coreSize.width / 2 - Self.gap - diameter,
                                     y: (coreSize.height - diameter) / 2, width: diameter, height: diameter) },
         slots.right.map { _ in CGRect(x: coreSize.width / 2 + Self.gap,
                                      y: (coreSize.height - diameter) / 2, width: diameter, height: diameter) }]
            .compactMap { $0 }
    }

    func contains(_ point: CGPoint) -> Bool {
        frames.contains { hypot(point.x - $0.midX, point.y - $0.midY) <= diameter / 2 }
    }
}

struct RecordingControlsLayout {
    let coreSize: CGSize
    static let gap: CGFloat = 5
    static let timerWidth: CGFloat = 52
    var contentWidth: CGFloat { coreSize.width + 2 * (Self.gap + Self.timerWidth) }
    var height: CGFloat { min(24, max(18, coreSize.height - 4)) }
    var timerFrame: CGRect {
        CGRect(x: -coreSize.width / 2 - Self.gap - Self.timerWidth, y: (coreSize.height - height) / 2,
               width: Self.timerWidth, height: height)
    }
    var stopFrame: CGRect {
        CGRect(x: coreSize.width / 2 + Self.gap, y: (coreSize.height - height) / 2, width: height, height: height)
    }
    func containsStop(_ point: CGPoint) -> Bool {
        hypot(point.x - stopFrame.midX, point.y - stopFrame.midY) <= height / 2
    }
}

struct CompactRecordingControls: View {
    @AppStorage(Prefs.panelOpacity) private var panelOpacity = 1.0
    @ObservedObject var recording: SystemRecordingMonitor
    let coreSize: CGSize

    var body: some View {
        let layout = RecordingControlsLayout(coreSize: coreSize)
        let stopTitle = tr("Остановить запись экрана", "Stop screen recording")
        ZStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 4) {
                    Circle().fill(Theme.red).frame(width: 4, height: 4)
                    Text(Fmt.clock(recording.elapsed(at: context.date)))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 4)
                .frame(width: layout.timerFrame.width, height: layout.height)
                .background(PanelSurfaceStyle.fill(panelOpacity), in: Capsule())
                .accessibilityLabel(tr("Время записи", "Recording time"))
                .accessibilityValue(Fmt.clock(recording.elapsed(at: context.date)))
            }
            .position(x: layout.timerFrame.midX + layout.contentWidth / 2, y: layout.timerFrame.midY)
            .allowsHitTesting(false)

            Button { recording.stopRecording() } label: {
                ZStack {
                    Circle().fill(PanelSurfaceStyle.fill(panelOpacity))
                    if recording.isStopping {
                        ProgressView().controlSize(.mini).scaleEffect(0.65)
                    } else {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.red).frame(width: 9, height: 9)
                    }
                }
                .frame(width: layout.height, height: layout.height)
                .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .disabled(recording.isStopping)
            .help(recording.error ?? stopTitle)
            .accessibilityLabel(stopTitle)
            .position(x: layout.stopFrame.midX + layout.contentWidth / 2, y: layout.stopFrame.midY)
        }
        .frame(width: layout.contentWidth, height: coreSize.height, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

struct ActivityBubble: View {
    @AppStorage(Prefs.panelOpacity) private var panelOpacity = 1.0
    let symbol: String
    let color: Color
    var symbolColor: Color = .white
    var fraction: Double?
    var spinning = false
    let diameter: CGFloat
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(PanelSurfaceStyle.fill(panelOpacity))
                Circle().stroke(Color.white.opacity(0.09), lineWidth: 1)
                if spinning {
                    WorkingSpinner(symbol: "circle.dotted", color: color)
                        .frame(width: diameter - 8, height: diameter - 8)
                } else {
                    Circle().stroke(Color.white.opacity(0.13), lineWidth: 2)
                        .padding(4)
                    if let fraction {
                        Circle().trim(from: 0, to: min(max(fraction, 0), 1))
                            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90)).padding(4)
                    }
                }
                Image(systemName: symbol)
                    .font(.system(size: diameter * 0.32, weight: .semibold)).foregroundStyle(symbolColor)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .help(label).accessibilityLabel(label)
    }
}

struct ActivityBubblesView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let size = model.size(for: .collapsed)
        let slots = model.activitySlots
        let layout = ActivityLayout(coreSize: size, slots: slots)
        ZStack {
            if let left = slots.left {
                bubble(left, diameter: layout.diameter)
                    .position(x: -ActivityLayout.gap - layout.diameter / 2, y: size.height / 2)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if let right = slots.right {
                bubble(right, diameter: layout.diameter)
                    .position(x: size.width + ActivityLayout.gap + layout.diameter / 2, y: size.height / 2)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: slots)
    }

    @ViewBuilder private func bubble(_ kind: ActivityKind, diameter: CGFloat) -> some View {
        switch kind {
        case .timer:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                ActivityBubble(symbol: "timer", color: Theme.orange,
                               fraction: 1 - model.timer.progress(at: context.date), diameter: diameter,
                               label: tr("Таймер: \(Fmt.clock(model.timer.remaining(at: context.date))) · открыть", "Timer: \(Fmt.clock(model.timer.remaining(at: context.date))) · open")) {
                    model.onToggleRequest?(true)
                }
            }
        case .download:
            let active = !model.downloads.items.isEmpty
            let fraction = model.downloads.fraction
            ActivityBubble(symbol: active ? "arrow.down" : "checkmark", color: active ? Theme.bar : Theme.green,
                           symbolColor: active ? .white : Theme.green,
                           fraction: active ? fraction : 1, spinning: active && fraction == nil, diameter: diameter,
                           label: active
                            ? tr("Загрузки: \(model.downloads.items.count) · нажмите для подробностей", "Downloads: \(model.downloads.items.count) · click for details")
                            : tr("Загрузка завершена · показать в Finder", "Download complete · show in Finder")) {
                model.showDownloads()
            }
        case .awake:
            ActivityBubble(symbol: "cup.and.saucer.fill", color: Theme.orange, diameter: diameter,
                           label: tr("Экран не гаснет · нажмите, чтобы выключить режим", "Display stays awake · click to turn off")) {
                model.stayAwake.stop()
            }
        }
    }
}
