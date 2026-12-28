import SwiftUI

/// Главная, когда музыка не играет: тот же плеер и ближайшее напоминание под ним.
/// Заметки, инструменты и полка уже есть в шапке панели, повторять их здесь незачем.
enum HomeStart {
    struct Reminder: Equatable {
        let text: String
        let label: String
    }

    static func reminder(_ notes: [Note], now: Date = Date()) -> Reminder? {
        notes.compactMap { note in note.due.map { (note, $0) } }.filter { $0.1 > now }.min { $0.1 < $1.1 }.map { note, due in
            Reminder(text: note.text.trimmed.replacingOccurrences(of: "\n", with: " "), label: ReminderParser.label(due, now: now))
        }
    }
}

/// Плеер всегда один и тот же и стоит на месте; без музыки под ним видно ближайшее напоминание.
struct HomeMusic: View {
    let model: AppModel
    @ObservedObject var media: MediaService
    @ObservedObject var notes: NotesStore

    var body: some View {
        VStack(spacing: PanelLayout.rowSpacing) {
            MusicCard(media: media)
            if !media.showsCard, let reminder = HomeStart.reminder(notes.notes) {
                HomeReminderRow(reminder: reminder) { model.openQuickInput(.notes) }
            }
        }
    }
}

struct HomeReminderRow: View {
    let reminder: HomeStart.Reminder
    var open: () -> Void = {}

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "bell.fill").font(.system(size: TextSize.small, weight: .semibold)).foregroundStyle(Theme.orange)
                Text(reminder.text).font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(.white)
                Spacer(minLength: 8)
                Text(reminder.label).font(.system(size: TextSize.small)).foregroundStyle(Theme.secondary).layoutPriority(1)
            }
            .lineLimit(1).padding(.horizontal, 10).frame(height: PanelLayout.meetingHeight)
            .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous).fill(Theme.fillFaint))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).help(reminder.text).accessibilityElement(children: .combine)
    }
}
