import AppKit
import SwiftUI

/// The drag receiver owns interaction; this view paints precisely the paths
/// WheelGeometry.target tests. Slots stay fixed while validation is pending.
struct WheelView: View {
    @ObservedObject var model: WheelModel
    @AppStorage(Prefs.panelOpacity) private var panelOpacity = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let maxSectors = WheelGeometry.maxSectors
    static let outer = WheelGeometry.outerRadius
    static let inner = WheelGeometry.innerRadius
    static let gap = WheelGeometry.gap
    static let corner = WheelGeometry.corner

    private var actions: [ConvertAction] { Array(model.actions.prefix(Self.maxSectors)) }
    private var size: CGSize { WheelGeometry.size(for: actions.count) }
    private var bounds: CGRect { CGRect(origin: .zero, size: size) }

    var body: some View {
        radial
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.hovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.isArmed)
    }

    private var radial: some View {
        ZStack {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                let hovered = model.hovered == .sector(index) && model.isArmed
                let path = WheelGeometry.sectorPath(index: index, count: actions.count, in: bounds)
                path.fill(surface(enabled: model.isEnabled(action)))
                if hovered {
                    path.fill(LinearGradient(colors: [Color.white.opacity(model.isEnabled(action) ? 0.16 : 0.07), .clear],
                                             startPoint: .top, endPoint: .bottom))
                }
                sectorLabel(action, index: index)
            }
            centerView
        }
        .frame(width: size.width, height: size.height)
    }

    private func surface(enabled: Bool) -> Color {
        Color(red: 0.13, green: 0.15, blue: 0.19)
            .opacity(max(0.75, min(panelOpacity, 1)) * (enabled ? 1 : 0.7))
    }

    private func sectorLabel(_ action: ConvertAction, index: Int) -> some View {
        let angle = (-90 + Double(index) * 360 / Double(max(actions.count, 1))) * .pi / 180
        let radius = (Self.inner + Self.outer) / 2 + 6
        let enabled = model.isEnabled(action)
        return VStack(spacing: 4) {
            if model.mode != .formats {
                Image(systemName: action.symbol).font(.system(size: 15, weight: .medium))
                    .symbolRenderingMode(.monochrome)
            }
            Text(action.title)
                .font(.system(size: model.mode == .formats ? 15 : 11.5, weight: .semibold))
                .lineLimit(2).multilineTextAlignment(.center)
            if let hint = action.hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(.white.opacity(enabled ? 0.7 : 0.45))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white.opacity(enabled ? 0.95 : 0.45))
        .frame(width: 94)
        .position(x: bounds.midX + radius * cos(angle), y: bounds.midY + radius * sin(angle))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(action.title)
        .accessibilityValue(model.unavailableReason(action) ?? "")
    }

    private var centerView: some View {
        ZStack {
            Circle().fill(Color.black.opacity(max(0.8, min(panelOpacity, 1))))
                .overlay(Circle().strokeBorder(Color.white.opacity(model.hovered == .center ? 0.35 : 0.13), lineWidth: 1))
            VStack(spacing: 5) {
                cancelLabel
                if let detail = centerDetail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(3).multilineTextAlignment(.center)
                }
                if !model.info.isEmpty {
                    Text(model.info).font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
            .frame(width: 100)
        }
        .frame(width: Self.inner * 2, height: Self.inner * 2)
        .position(x: bounds.midX, y: bounds.midY)
    }

    private var cancelLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold))
            Text(tr("Отмена", "Cancel")).font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(.white)
    }

    private var centerDetail: String? {
        if let hint = model.selectionHint { return hint }
        if case .sector(let index) = model.hovered, actions.indices.contains(index),
           let reason = model.unavailableReason(actions[index]) { return reason }
        switch model.mode {
        case .formats: return tr("⌥ инструменты", "⌥ tools")
        case .tools: return tr("Инструменты", "Tools")
        case .actions: return tr("Действия", "Actions")
        }
    }
}
