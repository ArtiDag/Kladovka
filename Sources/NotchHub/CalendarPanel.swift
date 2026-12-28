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

    func isOver(at now: Date) -> Bool { !allDay && end <= now }

    /// Встречи затягиваются: войти можно ещё четверть часа после конца.
    func canJoin(at now: Date) -> Bool { link != nil && end.addingTimeInterval(15 * 60) > now }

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

    /// Все встречи дня позади: тогда панель показывает следующую, иначе день выглядит так, будто она ещё впереди.
    static func isDone(_ day: [CalendarEntry], at now: Date) -> Bool {
        day.contains { $0.isOver(at: now) } && day.allSatisfy { $0.allDay || $0.isOver(at: now) }
    }

    /// С чего открыть длинный день: то, что идёт или впереди, а когда всё прошло — последнее.
    static func firstCurrent(_ day: [CalendarEntry], at now: Date) -> CalendarEntry? {
        day.first { !$0.allDay && !$0.isOver(at: now) } ?? day.last { !$0.allDay }
    }

    static func upcoming(_ events: [CalendarEntry], after now: Date) -> CalendarEntry? {
        events.filter { !$0.allDay && $0.start > now }.min { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }
}

struct CalendarPanel: View {
    @ObservedObject var service: CalendarService
    @StateObject private var selected = Box(Calendar.current.startOfDay(for: Date()))
    @StateObject private var month = Box(Date())
    var settings: () -> Void = {}

    var body: some View {
        TimelineView(.everyMinute) { context in
            CalendarPanelContent(month: CalendarMonth(containing: month.value), selected: selected.value,
                                 events: service.monthEvents, hasAccess: service.hasAccess,
                                 enabled: Prefs.bool(Prefs.calendarEnabled), now: context.date,
                                 select: select, shift: shift, today: today,
                                 open: { service.open($0) }, join: { NSWorkspace.shared.open($0) },
                                 add: { CalendarEventEditor.shared.show(service: service, day: selected.value) },
                                 settings: settings)
        }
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
    var now = Date()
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
            // Крайний кружок дня, а не пустое поле его колонки, стоит у правого отступа.
            monthGrid.frame(width: 264).padding(.trailing, -6)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var agenda: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(selected.formatted(.dateTime.locale(Lang.locale).weekday(.abbreviated).day().month(.abbreviated)))
                    .font(.system(size: TextSize.body, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Button(tr("Сегодня", "Today"), action: today)
                    .font(.system(size: TextSize.small)).buttonStyle(.plain).foregroundStyle(Theme.secondary)
                    .padding(.vertical, 4).contentShape(Rectangle())
            }.frame(height: 26)
            if !enabled || !hasAccess {
                VStack(alignment: .leading, spacing: 10) {
                    // Как «День свободен»: заголовок и пояснение, без отдельного значка.
                    VStack(alignment: .leading, spacing: 8) {
                        Text(!enabled ? tr("Календарь выключен", "Calendar is off") : tr("Нет доступа к календарю", "No calendar access"))
                            .font(.system(size: TextSize.large, weight: .semibold))
                        Text(!enabled ? tr("Включи его, и встречи появятся здесь", "Turn it on to see your events here")
                             : tr("Разреши доступ, и встречи появятся здесь", "Allow access to see your events here"))
                            .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                    }
                    Button(tr("Открыть настройки", "Open Settings"), action: settings).buttonStyle(GlassButtonStyle())
                }.padding(.top, 14)
            } else {
                let dayEvents = CalendarMonth.events(events, on: selected, calendar: month.calendar)
                if dayEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("День свободен", "Nothing planned")).font(.system(size: TextSize.large, weight: .semibold))
                        Text(tr("На эту дату событий нет", "No events for this date"))
                            .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                } else if dayEvents.count <= 4 {
                    eventRows(dayEvents)
                    if isToday, dayEvents.count <= 2, CalendarMonth.isDone(dayEvents, at: now) { afterToday }
                    Spacer(minLength: 0)
                } else {
                    // Сегодня список открывается на том, что идёт или впереди; прошедшее — выше, если прокрутить.
                    let first = isToday ? CalendarMonth.firstCurrent(dayEvents, at: now)?.id : nil
                    let over = isToday ? dayEvents.filter { $0.isOver(at: now) }.count : 0
                    ScrollViewReader { proxy in
                        ThinScrollView(axis: .vertical) {
                            eventRows(dayEvents)
                                .padding(.bottom, 6)
                        }
                        .onAppear { if over > 0, let first { DispatchQueue.main.async { proxy.scrollTo(first, anchor: .top) } } }
                    }
                    .id(selected)
                    Text(over > 0 ? tr("Всего \(dayEvents.count) · прошло \(over)", "\(dayEvents.count) total · \(over) ended")
                         : tr("\(dayEvents.count) событий · прокрути список", "\(dayEvents.count) events · scroll for more"))
                        .font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private func eventRows(_ events: [CalendarEntry]) -> some View {
        VStack(spacing: 6) { ForEach(events) { event in eventRow(event) } }
    }

    private var isToday: Bool { month.calendar.isDate(selected, inSameDayAs: now) }

    private var afterToday: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("На сегодня всё", "All done for today")).font(.system(size: TextSize.large, weight: .semibold))
            if let next = CalendarMonth.upcoming(events, after: now) {
                Text(tr("Дальше", "Next up")).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary)
                eventRow(next, dated: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
    }

    private func timeText(_ event: CalendarEntry, over: Bool, dated: Bool) -> String {
        if event.allDay { return tr("Весь день", "All day") }
        let time = Fmt.time(event.start) + "–" + Fmt.time(event.end)
        if over { return time + tr(" · прошла", " · ended") }
        if event.start <= now, event.end > now { return time + tr(" · идёт", " · now") }
        guard dated else { return time }
        let tomorrow = month.calendar.date(byAdding: .day, value: 1, to: now).map { month.calendar.isDate(event.start, inSameDayAs: $0) } ?? false
        return (tomorrow ? tr("Завтра", "Tomorrow") : event.start.formatted(.dateTime.locale(Lang.locale).weekday(.abbreviated).day().month(.abbreviated)).capitalizedFirst) + " · " + time
    }

    private func eventRow(_ event: CalendarEntry, dated: Bool = false) -> some View {
        let color = Color(nsColor: event.color)
        // Прошедшее приглушается только сегодня: в прошлые дни заходят как раз за ним.
        let over = isToday && event.isOver(at: now)
        return HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2).fill(color.opacity(over ? 0.45 : 1)).frame(width: 3)
            Button { open(event) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.title).font(.system(size: TextSize.body, weight: over ? .medium : .semibold)).lineLimit(1)
                        .foregroundStyle(over ? Theme.tertiary : .white)
                    Text(timeText(event, over: over, dated: dated))
                        .font(.system(size: TextSize.small)).foregroundStyle(over ? Theme.tertiary : Theme.secondary).monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(tr("Открыть в Календаре", "Open in Calendar"))
            if let url = event.link, event.canJoin(at: now) {
                Button { join(url) } label: {
                    Image(systemName: "video.fill").font(.system(size: TextSize.small)).frame(width: 26, height: 30)
                }.buttonStyle(PressStyle()).help(tr("Подключиться: \(url.host ?? "")", "Join: \(url.host ?? "")"))
                    .accessibilityLabel(tr("Подключиться ко встрече: \(url.host ?? "")", "Join meeting: \(url.host ?? "")"))
            }
        }
        .padding(8).frame(height: 49)
        .background(RoundedRectangle(cornerRadius: Radius.medium).fill(over ? Theme.fillFaint : color.opacity(0.14)))
    }

    private var monthColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
    }

    private var monthGrid: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(month.start.formatted(.dateTime.locale(Lang.locale).month(.wide).year()).capitalizedFirst).font(.system(size: TextSize.body, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                monthControl("chevron.left", label: tr("Предыдущий месяц", "Previous month")) { shift(-1) }
                monthControl("chevron.right", label: tr("Следующий месяц", "Next month")) { shift(1) }
                if enabled && hasAccess { monthControl("plus", label: tr("Новое событие", "New event"), action: add) }
            }
            // Align the heading with the glyphs in the first column, rather
            // than the wider invisible day hit target.
            .padding(.leading, 12)
            .frame(height: 26)
            LazyVGrid(columns: monthColumns, spacing: 0) {
                ForEach(Array(month.weekdays.enumerated()), id: \.offset) { _, name in
                    Text(name.uppercased(with: Lang.locale))
                        .font(.system(size: TextSize.small, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 20)
            .background(.black.opacity(0.22))
            .overlay(alignment: .bottom) { Theme.fill.frame(height: 0.5) }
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
                    .font(.system(size: TextSize.body, weight: chosen || isToday ? .bold : .medium))
                    .foregroundStyle(chosen ? Theme.onSilver : .white.opacity(inMonth ? 1 : 0.55))
                    .frame(width: 25, height: 25)
                    .background { if chosen { SilverGlass(filled: true).opacity(0.8) } else if isToday { Circle().fill(Theme.fillStrong) } }
                HStack(spacing: 2) { ForEach(colors.indices, id: \.self) { Circle().fill(colors[$0]).frame(width: 4, height: 4) } }
                    .frame(height: 4)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(day.formatted(.dateTime.locale(Lang.locale).weekday(.wide).day().month(.wide).year()))
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func monthControl(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: TextSize.small, weight: .semibold))
                .foregroundStyle(Theme.text).frame(width: 24, height: 26).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
    }
}
