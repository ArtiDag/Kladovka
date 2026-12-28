import AppKit
import CoreAudio
import SwiftUI

struct HeadphonesBattery: Equatable, Sendable {
    var name: String
    var left: Int?
    var right: Int?
    var single: Int?
    var caseLevel: Int?
    var productID: Int?

    var summary: String {
        var parts: [String] = []
        if let l = left, let r = right {
            parts.append(l == r ? "\(l)%" : tr("Л \(l)% · П \(r)%", "L \(l)% · R \(r)%"))
        } else if let v = single ?? left ?? right {
            parts.append("\(v)%")
        }
        if let c = caseLevel { parts.append(tr("футляр \(c)%", "case \(c)%")) }
        return parts.joined(separator: " · ")
    }

    var minLevel: Int? { [left, right, single].compactMap { $0 }.filter { (0...100).contains($0) }.min() }

    /// Отдельные компоненты Bluetooth обновляются независимо друг от друга.
    /// Не теряем уже полученный заряд, когда следующий ответ содержит только футляр.
    func merging(_ newer: Self) -> Self {
        guard newer.name == name else { return self }
        func valid(_ value: Int?) -> Int? { value.flatMap { (0...100).contains($0) ? $0 : nil } }
        return Self(name: name, left: valid(newer.left) ?? left, right: valid(newer.right) ?? right,
                    single: valid(newer.single) ?? single, caseLevel: valid(newer.caseLevel) ?? caseLevel,
                    productID: newer.productID ?? productID)
    }

    var expectsCase: Bool {
        let lower = name.lowercased()
        if lower.contains("airpods") { return !lower.contains("max") }
        // Сохраняем поддержку AirPods, переименованных пользователем.
        return productID.map { [8194, 8207, 8211, 8212, 8206, 8217, 8231].contains($0) } ?? false
    }

    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods") {
            if n.contains("max") { return "airpodsmax" }
            return n.contains("pro") ? "airpodspro" : "airpods"
        }
        return n.contains("beats") ? "beats.headphones" : "headphones"
    }
}

/// Подключились AirPods (или другие Bluetooth‑наушники) — macOS переключает на них звук.
/// Ловим смену устройства вывода и берём заряд из system_profiler: без доступа к Bluetooth.
@MainActor
final class HeadphonesMonitor {
    var onConnect: (@MainActor (HeadphonesBattery) -> Void)?
    var onBatteryUpdate: (@MainActor (HeadphonesBattery) -> Void)?
    private let batteryReader: (String) async -> HeadphonesBattery?
    private let enabled: () -> Bool
    private let batteryRetryDelays: [UInt64]
    private var connectionTask: Task<Void, Never>?

    private var lastDevice: AudioDeviceID = 0
    private var listener: AudioObjectPropertyListenerBlock?

    init(observeOutput: Bool = true, enabled: @escaping () -> Bool = { Prefs.bool(Prefs.airpodsEnabled) },
         batteryRetryDelays: [UInt64] = [250_000_000, 500_000_000, 1_000_000_000, 1_500_000_000],
         batteryReader: ((String) async -> HeadphonesBattery?)? = nil) {
        self.enabled = enabled
        self.batteryRetryDelays = batteryRetryDelays
        self.batteryReader = batteryReader ?? { name in
            guard !Task.isCancelled else { return nil }
            return await Shell.background { Self.battery(for: name) }
        }
        guard observeOutput else { return }
        lastDevice = Self.defaultOutput()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.outputChanged() }
        }
        listener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
    }

    private func outputChanged() {
        let dev = Self.defaultOutput()
        connectionChanged(device: dev, name: Self.isBluetooth(dev) ? Self.name(of: dev) : nil)
    }

    func connectionChanged(device: AudioDeviceID, name: String?) {
        guard device != lastDevice else { return }
        lastDevice = device
        connectionTask?.cancel()
        connectionTask = nil
        guard enabled(), let name else { return }
        // Карточка появляется сразу; неизвестный заряд не подменяется выдуманным процентом.
        onConnect?(HeadphonesBattery(name: name))
        connectionTask = Task {
            var latest = HeadphonesBattery(name: name)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            // Первый запрос без задержки; короткие повторы добирают появившиеся позже данные.
            for delay in [UInt64(0)] + batteryRetryDelays {
                if delay > 0 {
                    do { try await Task.sleep(nanoseconds: delay) } catch { return }
                }
                guard !Task.isCancelled, lastDevice == device, enabled(),
                      ProcessInfo.processInfo.systemUptime < deadline else { return }
                let reading = await batteryReader(name)
                guard !Task.isCancelled, lastDevice == device, enabled() else { return }
                if let reading {
                    let updated = latest.merging(reading)
                    if updated != latest { latest = updated; onBatteryUpdate?(updated) }
                }
                if latest.minLevel != nil && (!latest.expectsCase || latest.caseLevel != nil) { return }
            }
        }
    }

    // MARK: CoreAudio

    private static func defaultOutput() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private static func isBluetooth(_ dev: AudioDeviceID) -> Bool {
        var t = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &t) == noErr else { return false }
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func name(of dev: AudioDeviceID) -> String? {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let n = name else { return nil }
        return n.takeRetainedValue() as String
    }

    // MARK: Заряд

    nonisolated static func battery(for name: String) -> HeadphonesBattery? {
        let (status, out) = Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json", "-timeout", "2"], mergeStderr: false)
        guard status == 0, let data = out.data(using: .utf8) else { return nil }
        return parseBattery(data, for: name)
    }

    nonisolated static func parseBattery(_ data: Data, for name: String) -> HeadphonesBattery? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        let requested = name.trimmed.lowercased()
        guard !requested.isEmpty else { return nil }
        var candidates: [(name: String, info: [String: Any])] = []
        for section in sections {
            for entry in section["device_connected"] as? [[String: Any]] ?? [] {
                for (devName, value) in entry {
                    guard let info = value as? [String: Any] else { continue }
                    candidates.append((devName.trimmed.lowercased(), info))
                }
            }
        }
        // An earlier partial match must not win over the exact output-device name.
        let exact = candidates.filter { $0.name == requested }
        let matches = exact.isEmpty ? candidates.filter {
            !$0.name.isEmpty && (requested.contains($0.name) || $0.name.contains(requested))
        } : exact
        // Multiple equally plausible devices cannot safely supply each other's charge.
        guard matches.count == 1, let info = matches.first?.info else { return nil }
        func level(_ key: String) -> Int? {
            let value = (info[key] as? NSNumber)?.intValue
                ?? (info[key] as? String).flatMap { Int($0.replacingOccurrences(of: "%", with: "").trimmed) }
            return value.flatMap { (0...100).contains($0) ? $0 : nil }
        }
        let productID = (info["device_productID"] as? NSNumber)?.intValue
            ?? (info["device_productID"] as? String).flatMap {
                $0.lowercased().hasPrefix("0x") ? Int($0.dropFirst(2), radix: 16) : Int($0)
            }
        return HeadphonesBattery(name: name, left: level("device_batteryLevelLeft"), right: level("device_batteryLevelRight"),
                                 single: level("device_batteryLevelMain") ?? level("device_batteryLevel"),
                                 caseLevel: level("device_batteryLevelCase"), productID: productID)
    }
}

// MARK: - Компактная карточка подключения

struct HeadphonesPeekView: View {
    let battery: HeadphonesBattery
    let icon: String
    let tap: () -> Void
    var animated = true
    @StateObject private var shown = Box(false)
    @StateObject private var movieReady = Box(false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                ZStack {
                    Image(systemName: icon)
                        .font(.system(size: TextSize.hero, weight: .regular))
                        .foregroundStyle(.white)
                        .opacity(movieReady.value ? 0 : 1)
                    if animated, let url = HeadphonesAnimation.movie(for: battery) {
                        HeadphonesMovie(url: url, playing: !reduceMotion) { movieReady.value = $0 }
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Подключено", "Connected"))
                        .font(.system(size: TextSize.small, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                    Text(battery.name)
                        .font(.system(size: TextSize.regular, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.tail)
                    if battery.expectsCase || battery.caseLevel != nil {
                        Text(battery.caseLevel.map { tr("Футляр \($0)%", "Case \($0)%") } ?? tr("Футляр —", "Case —"))
                            .font(.system(size: TextSize.small, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                connectionRing
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(battery.summary.isEmpty ? tr("Заряд пока недоступен", "Battery level not available yet") : battery.summary)
        .accessibilityLabel(tr("Подключено: \(battery.name). \(battery.summary)", "Connected: \(battery.name). \(battery.summary)"))
        .onAppear {
            withAnimation((reduceMotion || !animated) ? nil : .spring(response: 0.45, dampingFraction: 0.86)) { shown.value = true }
        }
    }

    private var connectionRing: some View {
        let level = battery.minLevel
        let color = level.map { $0 <= 20 ? Theme.red : Theme.green } ?? .gray
        return ZStack {
            Circle().stroke(Theme.fillStrong, lineWidth: 3)
            Circle().trim(from: 0, to: shown.value || reduceMotion || !animated ? CGFloat(level ?? 0) / 100 : 0)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(level.map(String.init) ?? "—")
                .font(.system(size: TextSize.body, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color)
        }
        .frame(width: 34, height: 34)
        .animation((reduceMotion || !animated) ? nil : .easeOut(duration: 0.4), value: level)
    }
}
