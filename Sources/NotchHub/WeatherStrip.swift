import SwiftUI

struct WeatherStripSnapshot {
    var temperature: Int? = nil
    var city = ""
    var condition = ""
    var low: Int? = nil
    var high: Int? = nil
    var loading = false
    var stale = false
    var error: String? = nil
    var lastUpdated: Date? = nil
    var precipitation: Double? = nil
    var isDay: Bool? = nil
    var fahrenheit = false
}

/// One compact line: current conditions first, today's extrema at the right edge.
struct WeatherStripContent: View {
    let snapshot: WeatherStripSnapshot
    var atmosphere: Atmosphere = .auto
    var refresh: () -> Void = {}
    @StateObject private var hoverReplay = Box(0)

    private var phenomenon: WeatherPhenomenon {
        WeatherPhenomenon.current(condition: snapshot.condition, isDay: snapshot.isDay,
                                  temperature: snapshot.temperature.map { snapshot.fahrenheit ? $0 - 32 : $0 })
    }

    var body: some View {
        HStack(spacing: 10) {
            if let temperature = snapshot.temperature {
                conditions(temperature)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if snapshot.stale { refreshButton }
                if snapshot.low != nil || snapshot.high != nil {
                    HStack(spacing: 10) {
                        if let low = snapshot.low {
                            dailyTemperature(tr("мин", "low"), value: low,
                                             label: tr("Минимум сегодня", "Today's minimum"))
                        }
                        if let high = snapshot.high {
                            dailyTemperature(tr("макс", "high"), value: high,
                                             label: tr("Максимум сегодня", "Today's maximum"))
                        }
                    }
                    .fixedSize().layoutPriority(2)
                }
            } else {
                AnimatedWeatherIcon(phenomenon: .partlyCloudyDay, animated: false)
                    .opacity(0.7)
                    .accessibilityHidden(true)
                Text(emptyMessage).font(.system(size: TextSize.body)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if snapshot.error != nil { refreshButton }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: PanelLayout.weatherHeight,
               maxHeight: PanelLayout.weatherHeight, alignment: .leading)
        .background(alignment: .leading) {
            if snapshot.temperature != nil, let tint = atmosphere.tint(for: phenomenon) {
                EllipticalGradient(stops: [
                    .init(color: tint.opacity(0.12), location: 0),
                    .init(color: tint.opacity(0.065), location: 0.38),
                    .init(color: tint.opacity(0.02), location: 0.72),
                    .init(color: .clear, location: 1)
                ], endRadiusFraction: 0.48)
                    .frame(width: 140, height: PanelLayout.weatherHeight + 12)
                    .padding(.leading, 7)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in if inside { hoverReplay.value += 1 } }
        .help(details)
    }

    private func conditions(_ temperature: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            AnimatedWeatherIcon(phenomenon: phenomenon, animated: atmosphere != .off, replay: hoverReplay.value)
                .padding(.leading, -5)   // поля внутри значка: облако стоит на одной линии с обложкой
                .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 4 }
            Text(degrees(temperature)).font(.system(size: TextSize.regular, weight: .semibold))
                .monospacedDigit().fixedSize().layoutPriority(2)
                .accessibilityLabel(tr("Сейчас ", "Currently ") + degrees(temperature))
            if !snapshot.city.isEmpty {
                Text(snapshot.city.components(separatedBy: " · ").first ?? snapshot.city)
                    .font(.system(size: TextSize.body, weight: .medium)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 120, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                    .accessibilityLabel(snapshot.city)
            }
            let caption = WeatherStyle.compactCaption(condition: snapshot.condition)
            if !caption.isEmpty {
                if !snapshot.city.isEmpty {
                    Text("·").font(.system(size: TextSize.body)).foregroundStyle(Theme.disabled)
                        .accessibilityHidden(true)
                }
                Text(caption).font(.system(size: TextSize.body)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel(WeatherStyle.caption(condition: snapshot.condition))
            }
        }
    }

    private func dailyTemperature(_ title: String, value: Int, label: String) -> some View {
        HStack(spacing: 3) {
            Text(title).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
            Text(degrees(value)).font(.system(size: TextSize.body, weight: .medium))
                .monospacedDigit().foregroundStyle(Theme.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label).accessibilityValue(degrees(value))
        .help(label + ": " + degrees(value))
    }

    private var refreshButton: some View {
        Button(action: refresh) {
            Group {
                if snapshot.loading { ProgressView().controlSize(.small).frame(width: 12, height: 12) }
                else { Image(systemName: "arrow.clockwise").font(.system(size: TextSize.body, weight: .medium)) }
            }
            .frame(width: 20, height: PanelLayout.weatherHeight)
        }
        .buttonStyle(.plain).disabled(snapshot.loading)
        .help(tr("Обновить погоду", "Refresh weather"))
        .accessibilityLabel(tr("Обновить погоду", "Refresh weather"))
    }

    private var emptyMessage: String {
        if snapshot.loading { return tr("Узнаю погоду…", "Checking weather…") }
        if snapshot.error != nil { return tr("Погода недоступна", "Weather unavailable") }
        return snapshot.city.isEmpty ? tr("Выбери город в настройках", "Pick a city in Settings")
            : tr("Нет данных о погоде", "No weather data")
    }

    private func degrees(_ value: Int) -> String { value < 0 ? "−\(value.magnitude)°" : "\(value)°" }

    private var details: String {
        var parts = [snapshot.city, WeatherStyle.caption(condition: snapshot.condition)].filter { !$0.isEmpty }
        if let value = snapshot.temperature { parts.append(tr("Сейчас ", "Currently ") + degrees(value)) }
        if let low = snapshot.low { parts.append(tr("Минимум ", "Low ") + degrees(low)) }
        if let high = snapshot.high { parts.append(tr("Максимум ", "High ") + degrees(high)) }
        if let mm = snapshot.precipitation {
            parts.append(tr("Осадки ", "Precipitation ") + String(format: "%.1f", mm) + " " + tr("мм", "mm"))
        }
        if let error = snapshot.error { parts.append(error) }
        if let date = snapshot.lastUpdated { parts.append(tr("Обновлено в ", "Updated at ") + Fmt.time(date)) }
        return parts.joined(separator: " · ")
    }
}
