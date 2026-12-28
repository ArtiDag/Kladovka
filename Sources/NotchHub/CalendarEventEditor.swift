import AppKit
import SwiftUI

@MainActor final class CalendarEventEditor {
    static let shared = CalendarEventEditor()
    private var window: NSWindow?

    /// 10:00 выбранного дня; если это сегодня и 10:00 прошло — ближайший целый час.
    static func defaultStart(for day: Date, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let morning = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day) ?? day
        guard calendar.isDate(day, inSameDayAs: now), morning <= now else { return morning }
        return calendar.nextDate(after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) ?? morning
    }

    func show(service: CalendarService, day: Date) {
        service.refreshCalendars()
        let start = Self.defaultStart(for: day)
        let view = CalendarEventForm(service: service, start: start) { [weak self] in self?.window?.close() }
        if window == nil {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 300),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = tr("Новое событие", "New event")
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = SettingsDesign.windowNSColor
            window.center()
            self.window = window
        }
        window?.contentView = NSHostingView(rootView: view)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct CalendarEventForm: View {
    @ObservedObject var service: CalendarService
    @StateObject private var title = Box("")
    @StateObject private var start: Box<Date>
    @StateObject private var end: Box<Date>
    @StateObject private var chosen = Box("")
    @StateObject private var error = Box<String?>(nil)
    let close: () -> Void

    init(service: CalendarService, start: Date, close: @escaping () -> Void) {
        self.service = service; self.close = close
        _start = StateObject(wrappedValue: Box(start))
        _end = StateObject(wrappedValue: Box(start.addingTimeInterval(3600)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField(tr("Название события", "Event title"), text: $title.value).glassField()
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow { Text(tr("Начало", "Starts")); GlassDateField(title: tr("Начало", "Starts"), date: $start.value) }
                GridRow { Text(tr("Конец", "Ends")); GlassDateField(title: tr("Конец", "Ends"), date: $end.value) }
                let writable = service.calendars.filter(\.allowsEdits)
                if !writable.isEmpty {
                    GridRow {
                        Text(tr("Календарь", "Calendar"))
                        GlassPicker(title: tr("Календарь", "Calendar"), selection: $chosen.value, options: writable.map { (value: $0.id, name: $0.title) })
                    }
                }
            }
            .font(.system(size: TextSize.regular))
            if let message = error.value { Text(message).font(SettingsDesign.help).foregroundStyle(Theme.red) }
            if service.calendars.allSatisfy({ !$0.allowsEdits }) {
                Text(tr("Нет календаря, в который можно добавить событие", "No writable calendar is available"))
                    .font(SettingsDesign.help).foregroundStyle(Theme.tertiary)
            }
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel"), action: close).buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
                Button(tr("Добавить", "Add")) {
                    do {
                        try service.createEvent(title: title.value, start: start.value, end: end.value, calendarID: chosen.value)
                        close()
                    } catch { self.error.value = error.localizedDescription }
                }.buttonStyle(SilverButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(title.value.trimmed.isEmpty || chosen.value.isEmpty || end.value <= start.value)
            }
        }.padding(24).frame(width: 440)
            .onAppear { chosen.value = service.calendars.first(where: \.allowsEdits)?.id ?? "" }
    }
}
