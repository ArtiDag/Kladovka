import SwiftUI

/// Keep the existing preference values for upgraded installations.
enum Atmosphere: String, CaseIterable {
    case auto, rain, snow, off

    var title: String {
        switch self {
        case .auto: return tr("По погоде", "Follow weather")
        case .rain: return tr("Дождь", "Rain")
        case .snow: return tr("Снег", "Snow")
        case .off: return tr("Выключено", "Off")
        }
    }

    func tint(for phenomenon: WeatherPhenomenon) -> Color? {
        switch self {
        case .auto: return phenomenon.tint
        case .rain: return WeatherPhenomenon.rain.tint
        case .snow: return WeatherPhenomenon.snow.tint
        case .off: return nil
        }
    }
}

enum WeatherPhenomenon: Equatable {
    case sun, moon, partlyCloudyDay, partlyCloudyNight, overcast, fog, drizzle, rain, freezingRain, snow, wetSnow, thunder

    static func current(condition: String, isDay: Bool?, temperature: Int?) -> Self {
        switch Int(condition) {
        case 0, 1: return isDay == false ? .moon : .sun
        case 2: return isDay == false ? .partlyCloudyNight : .partlyCloudyDay
        case 45, 48: return .fog
        case 51, 53, 55: return .drizzle
        case 56, 57, 66, 67: return .freezingRain
        case 61, 63, 65, 80, 81, 82: return .rain
        case 71, 73, 75, 77, 85, 86: return (temperature ?? -1) >= 0 ? .wetSnow : .snow
        case 95, 96, 99: return .thunder
        default: return .overcast
        }
    }

    var tint: Color {
        switch self {
        case .sun, .partlyCloudyDay, .overcast, .fog: return Color(red: 0.76, green: 0.80, blue: 0.86)
        case .moon, .partlyCloudyNight, .thunder: return Color(red: 0.69, green: 0.74, blue: 0.87)
        case .drizzle, .rain, .freezingRain, .snow, .wetSnow: return Color(red: 0.70, green: 0.79, blue: 0.89)
        }
    }
}

/// В покое иконка статична. Сцена (≈1.8 с) играет один раз при появлении панели
/// и при наведении — не чаще раза в 2 с. Часы живут только на время сцены.
struct AnimatedWeatherIcon: View {
    let phenomenon: WeatherPhenomenon
    let animated: Bool
    /// Меняется при наведении на строку погоды — повод сыграть сцену ещё раз.
    var replay: Int = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sceneStart = Box<Date?>(nil)
    @StateObject private var lastStart = Box(Date.distantPast)

    static let sceneDuration: TimeInterval = 1.8
    static let replayInterval: TimeInterval = 2

    static func sceneProgress(elapsed: TimeInterval) -> Double {
        min(1, max(0, elapsed / sceneDuration))
    }

    var body: some View {
        Group {
            if let start = sceneStart.value, animated && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { frame in
                    let progress = Self.sceneProgress(elapsed: frame.date.timeIntervalSince(start))
                    WeatherIconFrame(phenomenon: phenomenon, scene: progress)
                }
            } else {
                WeatherIconFrame(phenomenon: phenomenon)
            }
        }
        .accessibilityHidden(true)
        .onAppear { play() }
        .onChange(of: replay) { _ in play() }
        .onChange(of: phenomenon) { _ in play() }
    }

    private func play() {
        guard animated && !reduceMotion else { return }
        let now = Date()
        guard now.timeIntervalSince(lastStart.value) >= Self.replayInterval else { return }
        lastStart.value = now
        sceneStart.value = now
        let box = sceneStart
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sceneDuration + 0.05) {
            if box.value == now { box.value = nil }
        }
    }
}
