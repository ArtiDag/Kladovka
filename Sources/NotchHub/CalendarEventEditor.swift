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
            window.center()
            self.window = window
        }
        window?.contentView = NSHostingView(rootView: view)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct CalendarEventForm: View {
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
            TextField(tr("Название события", "Event title"), text: $title.value).textFieldStyle(.roundedBorder)
            DatePicker(tr("Начало", "Starts"), selection: $start.value)
            DatePicker(tr("Конец", "Ends"), selection: $end.value)
            Picker(tr("Календарь", "Calendar"), selection: $chosen.value) {
                ForEach(service.calendars.filter(\.allowsEdits)) { calendar in
                    Text(calendar.title).tag(calendar.id)
                }
            }
            if let message = error.value { Text(message).font(.caption).foregroundStyle(.red) }
            if service.calendars.allSatisfy({ !$0.allowsEdits }) {
                Text(tr("Нет календаря, в который можно добавить событие", "No writable calendar is available"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(tr("Добавить", "Add")) {
                    do {
                        try service.createEvent(title: title.value, start: start.value, end: end.value, calendarID: chosen.value)
                        close()
                    } catch { self.error.value = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                    .disabled(title.value.trimmed.isEmpty || chosen.value.isEmpty || end.value <= start.value)
            }
        }.padding(24).frame(width: 440)
            .onAppear { chosen.value = service.calendars.first(where: \.allowsEdits)?.id ?? "" }
    }
}
