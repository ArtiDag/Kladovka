import AppKit
import SwiftUI

/// The selected petal as a piece of liquid glass: a fine silver edge with a soft
/// band inside it. The effect is moderate at the rim of the wheel and fades out
/// towards its center, so the petal stays part of the wheel.
struct WheelGlass: View {
    static let silver = Theme.silver
    let path: Path

    var body: some View {
        ZStack {
            path.fill(Self.silver.opacity(0.14))
            ZStack {
                path.stroke(Self.silver.opacity(0.22), lineWidth: 44).blur(radius: 14)
                path.stroke(Self.silver.opacity(0.07), lineWidth: 8).blur(radius: 3.5)
            }
            .clipShape(path)
            path.stroke(Self.silver.opacity(0.42), lineWidth: 1)
        }
        .mask(RadialGradient(stops: [
            .init(color: .black.opacity(0.18), location: 0),
            .init(color: .black.opacity(0.55), location: 0.5),
            .init(color: .black, location: 1)
        ], center: .center, startRadius: WheelGeometry.innerRadius + WheelGeometry.gap, endRadius: WheelGeometry.outerRadius))
    }
}

/// The wheel follows the transparency slider of the notch over its whole range.
enum WheelSurface {
    static func opacity(_ panel: Double, reduceTransparency: Bool) -> Double {
        reduceTransparency ? 1 : min(max(panel, 0), 1)
    }

    static func petal(_ opacity: Double, enabled: Bool) -> Color {
        Color(red: 0.13, green: 0.15, blue: 0.19).opacity(opacity * (enabled ? 1 : 0.7))
    }

    static func hint(_ opacity: Double) -> Color { .black.opacity(0.34 * opacity) }

    /// The clearer the wheel, the stronger the shadow that keeps white text readable.
    static func textShadow(_ opacity: Double) -> Color { .black.opacity(min(0.75, (1 - opacity) * 1.1)) }
}

/// The wheel with the optional hint below it — the whole contents of the panel.
struct WheelPanelView: View {
    @ObservedObject var model: WheelModel
    @AppStorage(Prefs.wheelHints) private var hints = true
    @AppStorage(Prefs.panelOpacity) private var panelOpacity = 1.0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            WheelView(model: model)
            Group { if hints { hint } }
                .frame(height: WheelGeometry.barHeight, alignment: .top)
        }
        .frame(width: WheelGeometry.panelSize.width, height: WheelGeometry.panelSize.height)
        .environment(\.colorScheme, .dark)
        .transaction { $0.animation = nil }
    }

    private var hint: some View {
        let shortcuts = WheelShortcuts.load()
        return HStack(spacing: 0) {
            ForEach(ConvertMode.allCases, id: \.self) { mode in
                let selected = mode == model.mode
                HStack(spacing: 3) {
                    Text(shortcuts[mode].label).opacity(0.8)
                    Text(mode.title)
                }
                .font(.system(size: TextSize.small, weight: selected ? .semibold : .medium))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.8))
                .shadow(color: .black.opacity(0.55), radius: 1.5)
                .padding(.horizontal, 7).frame(height: 18)
                .background { if selected { Capsule().fill(Theme.fillStrong) } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(WheelSurface.hint(WheelSurface.opacity(panelOpacity, reduceTransparency: reduceTransparency))))
        .fixedSize()
    }
}

/// The drag receiver owns interaction; this view highlights exactly the sector
/// that WheelGeometry.target returns. Highlighting is deliberately not animated:
/// any fade reads as lag. Slots stay fixed while validation is pending.
struct WheelView: View {
    @ObservedObject var model: WheelModel
    @AppStorage(Prefs.panelOpacity) private var panelOpacity = 1.0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var opacity: Double { WheelSurface.opacity(panelOpacity, reduceTransparency: reduceTransparency) }
    private var actions: [ConvertAction] { Array(model.actions.prefix(WheelGeometry.maxSectors)) }
    private var size: CGSize { WheelGeometry.size(for: actions.count) }
    private var bounds: CGRect { CGRect(origin: .zero, size: size) }

    var body: some View {
        ZStack {
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in sector(action, index: index) }
            centerView
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark)
        .transaction { $0.animation = nil }
    }

    private func sector(_ action: ConvertAction, index: Int) -> some View {
        let enabled = model.isEnabled(action)
        let hovered = model.hovered == .sector(index) && model.isArmed
        let path = WheelGeometry.sectorPath(index: index, count: actions.count, in: bounds)
        return ZStack {
            path.fill(WheelSurface.petal(opacity, enabled: enabled).opacity(hovered && enabled ? 0.8 : 1))
            if hovered {
                if enabled { WheelGlass(path: path) } else { path.fill(Theme.fillFaint) }
            }
            label(action, index: index, path: path,
                  color: .white.opacity(!enabled ? 0.45 : hovered ? 1 : 0.95))
                .shadow(color: hovered && enabled ? .black.opacity(max(0.45, min(0.75, (1 - opacity) * 1.1))) : WheelSurface.textShadow(opacity), radius: 3)
        }
    }

    private func label(_ action: ConvertAction, index: Int, path: Path, color: Color) -> some View {
        let showsSymbol = model.mode != .formats || action.id == Catalog.moreID || action.id == "pdf.compress"
        let frame = WheelGeometry.labelFrame(index: index, count: actions.count, height: showsSymbol ? 48 : 36, in: bounds, sector: path)
        return VStack(spacing: 4) {
            if showsSymbol {
                Image(systemName: action.symbol).font(.system(size: TextSize.large, weight: .medium))
                    .symbolRenderingMode(.monochrome)
            }
            Text(action.title)
                .font(.system(size: showsSymbol ? TextSize.body : TextSize.large, weight: .semibold))
                .lineLimit(2).multilineTextAlignment(.center)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(color)
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(action.title)
        .accessibilityValue(model.unavailableReason(action) ?? "")
    }

    private var centerView: some View {
        ZStack {
            Circle().fill(WheelSurface.petal(opacity, enabled: true))
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "xmark").font(.system(size: TextSize.small, weight: .semibold))
                    Text(tr("Отмена", "Cancel")).font(.system(size: TextSize.body, weight: .semibold))
                }
                .foregroundStyle(.white)
                Text(centerDetail).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                    .lineLimit(3).multilineTextAlignment(.center)
                if !model.info.isEmpty {
                    Text(model.info).font(.system(size: TextSize.small, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            .frame(width: 100)
            .shadow(color: WheelSurface.textShadow(opacity), radius: 3)
        }
        .frame(width: WheelGeometry.innerRadius * 2, height: WheelGeometry.innerRadius * 2)
        .position(x: bounds.midX, y: bounds.midY)
    }

    private var centerDetail: String {
        if let hint = model.selectionHint { return hint }
        if case .sector(let index) = model.hovered, actions.indices.contains(index),
           let reason = model.unavailableReason(actions[index]) { return reason }
        return model.mode.title
    }
}
