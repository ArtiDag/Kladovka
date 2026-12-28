import AppKit
import SwiftUI

/// Колесо не найти, не зная про клавишу. Поэтому при первых перетаскиваниях файла рядом с курсором
/// появляется подсказка, а как только колесо открыли хоть раз, она больше не нужна.
struct WheelHintPlan {
    static let limit = 3
    static let probe: TimeInterval = 0.25    // как часто смотреть, файл ли тащат
    static let delay: TimeInterval = 0.6     // короткий перенос не догоняем
    static let duration: TimeInterval = 4

    let allowed: Bool
    private var probedAt: TimeInterval?
    private var filesSince: TimeInterval?
    private var counted = false

    init(allowed: Bool) { self.allowed = allowed }

    static func isAllowed(_ d: UserDefaults = .standard) -> Bool {
        d.bool(forKey: Prefs.converterWheel) && !d.bool(forKey: Prefs.wheelUsed) && d.integer(forKey: Prefs.wheelHintsShown) < limit
    }

    func needsProbe(at now: TimeInterval) -> Bool {
        allowed && filesSince == nil && probedAt.map { now - $0 >= Self.probe } != false
    }

    mutating func probed(at now: TimeInterval, files: Bool) {
        probedAt = now
        if files { filesSince = now }
    }

    func isVisible(at now: TimeInterval) -> Bool {
        guard allowed, let filesSince else { return false }
        return now - filesSince >= Self.delay && now - filesSince < Self.delay + Self.duration
    }

    /// Одно перетаскивание — один показ, сколько бы раз подсказка ни обновилась.
    mutating func count(in d: UserDefaults = .standard) {
        guard !counted else { return }
        counted = true
        d.set(d.integer(forKey: Prefs.wheelHintsShown) + 1, forKey: Prefs.wheelHintsShown)
    }
}

struct WheelHintView: View {
    let keys: String
    var body: some View {
        HStack(spacing: 7) {
            Text(keys).font(.system(size: TextSize.regular, weight: .semibold)).foregroundStyle(Theme.onSilver)
                .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
                .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Theme.silver))
            Text(tr("удерживай, чтобы сменить формат", "hold to change the format")).font(.system(size: TextSize.body, weight: .medium)).foregroundStyle(.white)
        }
        .padding(.leading, 6).padding(.trailing, 12).frame(height: 32)
        .background(Capsule().fill(Color.black.opacity(0.88)))
        .overlay(Capsule().strokeBorder(Theme.fillStrong, lineWidth: 1))
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }
}

/// Капсула у курсора. Мышь её не замечает, поэтому перетаскивание идёт как обычно.
@MainActor
final class WheelHintPanel {
    private var panel: NSPanel?
    private var keys = ""

    static let distance: CGFloat = 48   // мимо картинки файла, которую ведёт macOS

    /// Над курсором; у верхнего края экрана — под ним. За боковые края не выходит.
    static func origin(for size: CGSize, at point: CGPoint, in visible: CGRect?) -> CGPoint {
        var origin = CGPoint(x: point.x - size.width / 2, y: point.y + distance)
        guard let visible else { return origin }
        origin.x = min(max(origin.x, visible.minX + 8), max(visible.minX + 8, visible.maxX - size.width - 8))
        if origin.y + size.height > visible.maxY - 8 { origin.y = point.y - distance - size.height }
        return origin
    }

    func show(keys: String, at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if self.keys != keys || panel.contentView == nil {
            self.keys = keys
            let host = NSHostingView(rootView: WheelHintView(keys: keys))
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
        }
        panel.setFrameOrigin(Self.origin(for: panel.frame.size, at: point, in: NSScreen.screens.first { $0.frame.contains(point) }?.visibleFrame))
        guard !panel.isVisible else { return }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
    }

    func hide() { if let panel, panel.isVisible { panel.orderOut(nil) } }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        return panel
    }
}
