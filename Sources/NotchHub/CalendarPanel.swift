import AppKit
import SwiftUI

struct CalendarEntry: Identifiable, Equatable {
    let id: String
    let eventID: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let calendarID: String
    let color: NSColor
    let link: URL?

    var calendarURL: URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        var components = URLComponents()
        components.scheme = "ical"; components.host = "ekevent"
        components.path = "/" + formatter.string(from: start) + "/" + eventID
        components.queryItems = [URLQueryItem(name: "method", value: "show"), URLQueryItem(name: "options", value: "more")]
        return components.url
    }

    func occurs(on day: Date, calendar: Calendar = .current) -> Bool {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return false }
        // EventKit uses an exclusive end date, including for all-day events.
        return start < interval.end && (end > interval.start || (end == start && start >= interval.start))
    }
}

struct CalendarMonth {
    let calendar: Calendar
    let start: Date
    let days: [Date]

    init(containing date: Date, calendar: Calendar = Lang.calendar) {
        self.calendar = calendar
        start = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        let leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let first = calendar.date(byAdding: .day, value: -leading, to: start) ?? start
        days = (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    var interval: DateInterval {
        DateInterval(start: days.first ?? start,
                     end: calendar.date(byAdding: .day, value: 1, to: days.last ?? start) ?? start)
    }

    var weekdays: [String] {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return (0..<7).map { symbols[(calendar.firstWeekday - 1 + $0) % 7] }
    }

    func shifted(by months: Int) -> Date { calendar.date(byAdding: .month, value: months, to: start) ?? start }

    static func events(_ events: [CalendarEntry], on day: Date, calendar: Calendar = Lang.calendar) -> [CalendarEntry] {
        events.filter { $0.occurs(on: day, calendar: calendar) }.sorted {
            if $0.allDay != $1.allDay { return $0.allDay }
            return $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
    }
}

struct CalendarPanel: View {
    @ObservedObject var service: CalendarService
    @StateObject private var selected = Box(Calendar.current.startOfDay(for: Date()))
    @StateObject private var month = Box(Date())
    var settings: () -> Void = {}

    var body: some View {
        CalendarPanelContent(month: CalendarMonth(containing: month.value), selected: selected.value,
                             events: service.monthEvents, hasAccess: service.hasAccess,
                             enabled: Prefs.bool(Prefs.calendarEnabled),
                             select: select, shift: shift, today: today,
                             open: { service.open($0) }, join: { NSWorkspace.shared.open($0) },
                             add: { CalendarEventEditor.shared.show(service: service, day: selected.value) },
                             settings: settings)
            .onAppear { service.showMonth(containing: month.value) }
    }

    private func select(_ day: Date) {
        selected.value = day
        if !Calendar.current.isDate(day, equalTo: month.value, toGranularity: .month) {
            month.value = day; service.showMonth(containing: day)
        }
    }
    private func shift(_ offset: Int) {
        let date = CalendarMonth(containing: month.value).shifted(by: offset)
        month.value = date; selected.value = date
        service.showMonth(containing: date)
    }
    private func today() {
        let date = Calendar.current.startOfDay(for: Date())
        month.value = date; selected.value = date; service.showMonth(containing: date)
    }
}

/// Shared by the live view and visual checks; previews never read or modify real events.
struct CalendarPanelContent: View {
    let month: CalendarMonth
    let selected: Date
    let events: [CalendarEntry]
    let hasAccess: Bool
    var enabled = true
    var select: (Date) -> Void = { _ in }
    var shift: (Int) -> Void = { _ in }
    var today: () -> Void = {}
    var open: (CalendarEntry) -> Void = { _ in }
    var join: (URL) -> Void = { _ in }
    var add: () -> Void = {}
    var settings: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            agenda.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            monthGrid.frame(width: 264)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var agenda: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(selected.formatted(.dateTime.locale(Lang.locale).weekday(.abbreviated).day().month(.abbreviated)))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.red)
                Spacer()
                Button(tr("Сегодня", "Today"), action: today)
                    .font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
                    .padding(.vertical, 4).contentShape(Rectangle())
            }.frame(height: 26)
            if !enabled || !hasAccess {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 24))
                    Text(!enabled ? tr("Календарь выключен", "Calendar is off")
                         : tr("Разреши доступ к календарям в настройках", "Allow calendar access in Settings"))
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                    Button(tr("Настройки…", "Settings…"), action: settings).buttonStyle(.plain)
                }.padding(.top, 18)
            } else {
                let dayEvents = CalendarMonth.events(events, on: selected, calendar: month.calendar)
                if dayEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("День свободен", "Nothing planned")).font(.system(size: 15, weight: .semibold))
                        Text(tr("На эту дату событий нет", "No events for this date"))
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                } else if dayEvents.count <= 4 {
                    eventRows(dayEvents)
                    Spacer(minLength: 0)
                } else {
                    ThinScrollView(axis: .vertical) {
                        eventRows(dayEvents)
                            .padding(.bottom, 6)
                    }
                    Text(tr("\(dayEvents.count) событий · прокрути список", "\(dayEvents.count) events · scroll for more"))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                }
            }
        }
    }

    private func eventRows(_ events: [CalendarEntry]) -> some View {
        VStack(spacing: 6) { ForEach(events) { event in eventRow(event) } }
    }

    private func eventRow(_ event: CalendarEntry) -> some View {
        let color = Color(nsColor: event.color)
        return HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3)
            Button { open(event) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(event.allDay ? tr("Весь день", "All day")
                         : Fmt.time(event.start) + "–" + Fmt.time(event.end))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(tr("Открыть в Календаре", "Open in Calendar"))
            if let url = event.link {
                Button { join(url) } label: {
                    Image(systemName: "video.fill").font(.system(size: 11)).frame(width: 26, height: 30)
                }.buttonStyle(PressStyle()).help(tr("Подключиться: \(url.host ?? "")", "Join: \(url.host ?? "")"))
                    .accessibilityLabel(tr("Подключиться ко встрече: \(url.host ?? "")", "Join meeting: \(url.host ?? "")"))
            }
        }
        .padding(8).frame(height: 49)
        .background(RoundedRectangle(cornerRadius: 9).fill(color.opacity(0.14)))
    }

    private var monthColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
    }

    private var monthGrid: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(month.start.formatted(.dateTime.locale(Lang.locale).month(.wide).year())).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                monthControl("chevron.left", label: tr("Предыдущий месяц", "Previous month")) { shift(-1) }
                monthControl("chevron.right", label: tr("Следующий месяц", "Next month")) { shift(1) }
                if enabled && hasAccess { monthControl("plus", label: tr("Новое событие", "New event"), action: add) }
            }
            // Align the heading with the glyphs in the first column, rather
            // than the wider invisible day hit target.
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 26)
            LazyVGrid(columns: monthColumns, spacing: 0) {
                ForEach(Array(month.weekdays.enumerated()), id: \.offset) { _, name in
                    Text(name.uppercased(with: Lang.locale))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 20)
            .background(.black.opacity(0.22))
            .overlay(alignment: .bottom) { Color.white.opacity(0.08).frame(height: 0.5) }
            LazyVGrid(columns: monthColumns, spacing: 4) {
                ForEach(month.days, id: \.self) { date in dayCell(date) }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let chosen = month.calendar.isDate(day, inSameDayAs: selected)
        let isToday = month.calendar.isDateInToday(day)
        let inMonth = month.calendar.isDate(day, equalTo: month.start, toGranularity: .month)
        let colors = Array(CalendarMonth.events(events, on: day, calendar: month.calendar).prefix(3).map { Color(nsColor: $0.color) })
        return Button { select(day) } label: {
            VStack(spacing: 1) {
                Text("\(month.calendar.component(.day, from: day))")
                    .font(.system(size: 12, weight: chosen || isToday ? .bold : .medium))
                    .foregroundStyle(.white.opacity(inMonth || chosen ? 1 : 0.55))
                    .frame(width: 25, height: 25)
                    .background(Circle().fill(chosen ? Theme.red : (isToday ? .white.opacity(0.13) : .clear)))
                HStack(spacing: 2) { ForEach(colors.indices, id: \.self) { Circle().fill(colors[$0]).frame(width: 4, height: 4) } }
                    .frame(height: 4)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(day.formatted(.dateTime.locale(Lang.locale).weekday(.wide).day().month(.wide).year()))
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func monthControl(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85)).frame(width: 24, height: 26).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
    }
}
