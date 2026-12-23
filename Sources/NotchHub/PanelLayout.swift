import SwiftUI

/// The visible panel and its content share these measurements. Optional rows
/// contribute their actual height, so turning on weather cannot enlarge Files.
enum PanelLayout {
    static let width: CGFloat = 660
    static let mediaWidth: CGFloat = 560
    static let horizontalInset: CGFloat = 22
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

    static func homeContentHeight(weather: Bool, meeting: Bool) -> CGFloat {
        topInset + musicHeight + bottomInset
        + (weather ? rowSpacing + weatherHeight : 0)
        + (meeting ? rowSpacing + meetingHeight : 0)
    }

    static func contentHeight(tab: PanelTab, weather: Bool, meeting: Bool, composing: Bool = false,
                              quick: CGFloat = dataContentHeight) -> CGFloat {
        if composing { return composeContentHeight }
        switch tab {
        case .home: return homeContentHeight(weather: weather, meeting: meeting)
        case .shelf: return shelfContentHeight
        case .monitor, .calendar: return dataContentHeight
        case .quick, .notes: return quick
        }
    }
}

struct HomePanelContent<Music: View, Weather: View, MeetingContent: View>: View {
    let showsWeather: Bool
    let showsMeeting: Bool
    let music: Music
    let weather: Weather
    let meeting: MeetingContent

    var body: some View {
        VStack(alignment: .leading, spacing: PanelLayout.rowSpacing) {
            if showsWeather { weather.frame(height: PanelLayout.weatherHeight) }
            music.frame(height: PanelLayout.musicHeight)
            if showsMeeting { meeting.frame(height: PanelLayout.meetingHeight) }
        }
    }
}

/// Чёлка и панель — чистый чёрный с плотностью из настроек, без системного
/// стекла: прозрачность честная и меняется плавно, без скачка на первом проценте.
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
