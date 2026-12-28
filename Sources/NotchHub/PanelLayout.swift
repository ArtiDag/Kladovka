import AppKit
import SwiftUI

/// The visible panel and its content share these measurements. Optional rows
/// contribute their actual height, so turning on weather cannot enlarge Files.
enum PanelLayout {
    static let width: CGFloat = 672
    static let mediaWidth: CGFloat = 572
    /// Верхние углы панели съедают 12 точек, видимый отступ — 16; значки шапки стоят на той же линии.
    static let horizontalInset: CGFloat = 28
    static let topInset: CGFloat = 8
    static let bottomInset: CGFloat = 16
    static let musicHeight: CGFloat = 112
    static let weatherHeight: CGFloat = 22
    static let meetingHeight: CGFloat = 28
    static let rowSpacing: CGFloat = 12
    static let dataContentHeight: CGFloat = 284
    static let shelfContentHeight: CGFloat = 152
    static let composeContentHeight: CGFloat = 180

    static func expandedWidth(tab: PanelTab, notchWidth: CGFloat, composing: Bool = false) -> CGFloat {
        let preferred = tab == .home && !composing ? mediaWidth : width
        return max(preferred, notchWidth + 380)
    }

    /// Без музыки под плеером стоит ближайшее напоминание.
    static func startHeight(reminder: Bool) -> CGFloat { musicHeight + (reminder ? rowSpacing + meetingHeight : 0) }

    static func homeContentHeight(weather: Bool, meeting: Bool, music: CGFloat = musicHeight) -> CGFloat {
        topInset + music + bottomInset
        + (weather ? rowSpacing + weatherHeight : 0)
        + (meeting ? rowSpacing + meetingHeight : 0)
    }

    static func contentHeight(tab: PanelTab, weather: Bool, meeting: Bool, composing: Bool = false,
                              quick: CGFloat = dataContentHeight, music: CGFloat = musicHeight) -> CGFloat {
        if composing { return composeContentHeight }
        switch tab {
        case .home: return homeContentHeight(weather: weather, meeting: meeting, music: music)
        case .shelf: return shelfContentHeight
        case .monitor, .calendar: return dataContentHeight
        case .quick, .notes: return quick
        }
    }
}

struct HomePanelContent<Music: View, Weather: View, MeetingContent: View>: View {
    let showsWeather: Bool
    let showsMeeting: Bool
    var musicHeight = PanelLayout.musicHeight
    let music: Music
    let weather: Weather
    let meeting: MeetingContent

    var body: some View {
        VStack(alignment: .leading, spacing: PanelLayout.rowSpacing) {
            if showsWeather { weather.frame(height: PanelLayout.weatherHeight) }
            music.frame(height: musicHeight)
            if showsMeeting { meeting.frame(height: PanelLayout.meetingHeight) }
        }
    }
}

/// Чёлка и панель — чистый чёрный с плотностью из настроек, без оттенка системного
/// стекла: прозрачность меняется плавно, без скачка на первом проценте.
enum PanelSurfaceStyle {
    static func fill(_ opacity: Double, reduceTransparency: Bool = false) -> Color {
        Color.black.opacity(reduceTransparency ? 1 : min(max(opacity, 0), 1))
    }
}

struct ExpandedPanelSurface: View {
    var opacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        PanelSurfaceStyle.fill(opacity, reduceTransparency: reduceTransparency)
    }
}

/// Размытие того, что за панелью: без него чужой текст просвечивает сквозь наш. Лежит под чёрным слоем,
/// поэтому при нулевой прозрачности не видно, а дальше проступает плавно, без скачка.
struct PanelBlur: View, Animatable {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    /// Углы меняются вместе с чёрной формой, иначе при сворачивании из-под неё видны светлые края.
    /// Сам системный слой промежуточных значений не получает, поэтому нужна эта обёртка.
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    var body: some View { PanelBlurLayer(topRadius: topRadius, bottomRadius: bottomRadius) }

    static func isNeeded(opacity: Double, reduceTransparency: Bool) -> Bool {
        opacity < 0.995 && !reduceTransparency
    }
}

struct PanelBlurLayer: NSViewRepresentable {
    let topRadius: CGFloat
    let bottomRadius: CGFloat

    /// Размытие окна обрезается только картинкой-маской. Она растягивается из середины, углы остаются как у чёлки.
    static func mask(top t: CGFloat, bottom b: CGFloat) -> NSImage {
        let side = t + b
        let image = NSImage(size: NSSize(width: side * 2 + 1, height: side + b + 1), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(.black)
            context.addPath(NotchShape(topRadius: t, bottomRadius: b).path(in: rect).cgPath)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: side, left: side, bottom: b, right: side)
        image.resizingMode = .stretch
        return image
    }

    final class Surface: NSVisualEffectView {
        var radii = CGSize.zero
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.setAccessibilityElement(false)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        // Шаг в полпункта: глазу хватает, а маску не приходится рисовать на каждом кадре.
        let radii = CGSize(width: (max(topRadius, 0) * 2).rounded() / 2, height: (max(bottomRadius, 0) * 2).rounded() / 2)
        guard view.radii != radii else { return }
        view.radii = radii
        view.maskImage = Self.mask(top: radii.width, bottom: radii.height)
    }
}
