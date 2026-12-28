import Foundation

/// Общий таймер панели и экрана блокировки. Переживает перезапуск: обновление Кладовки не съедает начатые 25 минут.
@MainActor
final class FocusTimer: ObservableObject {
    /// Обычный отсчёт, работа и перерыв «Помодоро».
    enum Phase: String, Codable { case plain, work, rest }

    struct Finished {
        var minutes: Int
        var phase: Phase
        var date: Date
    }

    private struct Saved: Codable {
        var endsAt: Date?
        var paused: TimeInterval?
        var total: TimeInterval
        var phase: Phase
        var rounds: Int
        var lastRound: Date?
    }

    @Published private(set) var endsAt: Date?
    @Published private(set) var total: TimeInterval = 0
    @Published private(set) var pausedRemaining: TimeInterval?
    private(set) var phase = Phase.plain
    /// Сколько кругов работы закончено подряд. Два часа без работы — счёт заново.
    private(set) var rounds = 0
    private var lastRound: Date?

    var onStart: (@MainActor () -> Void)?
    var onFinish: (@MainActor (Finished) -> Void)?
    static let presets: [Int] = [3, 5, 10, 15, 25, 30, 45, 60]
    static let pomodoroWork = 25
    static let roundsInSet = 4
    static let key = "focusTimer.v1"
    private var timer: Timer?
    private let defaults: UserDefaults?

    /// Без `defaults` ничего не хранит — для проверок и предпросмотра.
    init(defaults: UserDefaults? = nil) { self.defaults = defaults }

    var isRunning: Bool { endsAt != nil || pausedRemaining != nil }
    var isPaused: Bool { pausedRemaining != nil }
    /// После четвёртого круга отдых длиннее.
    var breakMinutes: Int { rounds > 0 && rounds % Self.roundsInSet == 0 ? 15 : 5 }

    /// Что сейчас идёт: «Работа, круг 2 из 4», «Перерыв». У обычного таймера подписи нет.
    var phaseTitle: String? {
        switch phase {
        case .plain: return nil
        case .rest: return tr("Перерыв", "Break")
        case .work: return tr("Работа, круг \(rounds % Self.roundsInSet + 1) из \(Self.roundsInSet)", "Work, round \(rounds % Self.roundsInSet + 1) of \(Self.roundsInSet)")
        }
    }

    func remaining(at date: Date) -> TimeInterval {
        pausedRemaining ?? max(0, (endsAt ?? date).timeIntervalSince(date))
    }

    func progress(at date: Date) -> Double {
        guard total > 0 else { return 0 }
        return min(max(1 - remaining(at: date) / total, 0), 1)
    }

    func extend(by seconds: TimeInterval) {
        guard isRunning, seconds.isFinite else { return }
        guard remaining(at: Date()) + seconds >= 30 else { return finish(at: Date()) }
        total += seconds
        if let pausedRemaining { self.pausedRemaining = pausedRemaining + seconds }
        else if let endsAt { self.endsAt = endsAt.addingTimeInterval(seconds) }
        save()
    }

    func start(minutes: Int, phase: Phase = .plain) {
        guard minutes > 0 else { return }
        if phase == .work, let lastRound, Date().timeIntervalSince(lastRound) > 7200 { rounds = 0 }
        self.phase = phase
        total = TimeInterval(minutes) * 60
        pausedRemaining = nil
        endsAt = Date().addingTimeInterval(total)
        schedule()
        save()
        onStart?()
    }

    /// Из меню: 25 минут при включённом «Помодоро» — это работа, за которой пойдёт перерыв.
    func start(preset minutes: Int) {
        start(minutes: minutes, phase: Prefs.bool(Prefs.pomodoro) && minutes == Self.pomodoroWork ? .work : .plain)
    }

    func pause() {
        guard endsAt != nil else { return }
        let left = remaining(at: Date())
        guard left > 0 else { check(); return }
        timer?.invalidate(); timer = nil
        pausedRemaining = left
        endsAt = nil
        save()
    }

    func resume() {
        guard let left = pausedRemaining else { return }
        endsAt = Date().addingTimeInterval(left)
        pausedRemaining = nil
        schedule()
        save()
    }

    func togglePause() { isPaused ? resume() : pause() }

    func stop() {
        timer?.invalidate(); timer = nil
        endsAt = nil
        pausedRemaining = nil
        phase = .plain
        save()
    }

    /// Продолжить то, что шло до перезапуска. Звать, когда `onFinish` уже подключён:
    /// время могло выйти, пока Кладовка была закрыта. Через час напоминать об этом поздно.
    func restore() {
        guard let saved = defaults?.data(forKey: Self.key).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }) else { return }
        rounds = saved.rounds; lastRound = saved.lastRound
        guard saved.endsAt != nil || saved.paused != nil else { return }
        total = saved.total; phase = saved.phase
        if let paused = saved.paused { pausedRemaining = paused; return }
        guard let end = saved.endsAt, end <= Date() else { endsAt = saved.endsAt; schedule(); return }
        if Date().timeIntervalSince(end) < 3600 { finish(at: end) } else { stop() }
    }

    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func check() {
        guard let end = endsAt, end <= Date() else { return }
        finish(at: end)
    }

    private func finish(at date: Date) {
        let done = Finished(minutes: Int((total / 60).rounded()), phase: phase, date: date)
        if phase == .work { rounds += 1; lastRound = date }
        stop()
        onFinish?(done)
    }

    private func save() {
        guard let defaults else { return }
        guard isRunning || rounds > 0 else { defaults.removeObject(forKey: Self.key); return }
        let saved = Saved(endsAt: endsAt, paused: pausedRemaining, total: total, phase: phase, rounds: rounds, lastRound: lastRound)
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }
}
