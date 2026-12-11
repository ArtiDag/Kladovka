import AppKit
import IOKit.pwr_mgt
import SwiftUI

/// Эквивалент caffeinate -d: удерживает дисплей от сна, не меняя настройки блокировки.
@MainActor
final class StayAwakeService: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var error: String?

    private var assertion: IOPMAssertionID?
    private let create: () -> (IOReturn, IOPMAssertionID)
    private let release: (IOPMAssertionID) -> Void

    init(create: @escaping () -> (IOReturn, IOPMAssertionID) = {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Kladovka: keep display awake" as CFString, &id)
        return (result, id)
    }, release: @escaping (IOPMAssertionID) -> Void = { _ = IOPMAssertionRelease($0) }) {
        self.create = create
        self.release = release
    }

    deinit { if let assertion { release(assertion) } }

    func applyStartupPreference(_ defaults: UserDefaults = .standard) {
        if defaults.bool(forKey: Prefs.stayAwakeAtLaunch) { start() }
    }

    func toggle() { isActive ? stop() : start() }

    func start() {
        guard assertion == nil else { return }
        let (status, id) = create()
        guard status == kIOReturnSuccess else {
            error = tr("Не удалось включить режим «Не выключать экран».", "Could not keep the display awake.")
            Log.write("Не выключать экран: IOPMAssertionCreateWithName вернул \(status)")
            return
        }
        assertion = id
        error = nil
        isActive = true
    }

    func stop() {
        if let assertion { release(assertion) }
        assertion = nil
        isActive = false
        error = nil
    }
}

struct HeaderStayAwake: View {
    @ObservedObject var service: StayAwakeService

    var body: some View {
        Button {
            service.toggle()
        } label: {
            PanelHeaderIcon("cup.and.saucer", selected: service.isActive)
        }
        .buttonStyle(PressStyle())
        .help(service.error ?? (service.isActive
            ? tr("Экран не гаснет · нажмите, чтобы выключить режим", "Display stays awake · click to turn off")
            : tr("Не выключать экран — caffeinate -d", "Keep display awake — caffeinate -d")))
        .accessibilityLabel(tr("Не выключать экран", "Keep display awake"))
        .accessibilityValue(service.isActive ? tr("Включено", "On") : tr("Выключено", "Off"))
    }
}
