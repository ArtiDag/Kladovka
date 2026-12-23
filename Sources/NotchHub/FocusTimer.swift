import Foundation

/// Общий таймер панели и экрана блокировки.
@MainActor
final class FocusTimer: ObservableObject {
    @Published private(set) var endsAt: Date?
    @Published private(set) var total: TimeInterval = 0
    @Published private(set) var pausedRemaining: TimeInterval?

    var onFinish: (@MainActor (TimeInterval) -> Void)?
    static let presets: [Int] = [5, 15, 25, 50]
    static let pomodoroWork = 25
    static let pomodoroBreak = 5
    private var timer: Timer?

    var isRunning: Bool { endsAt != nil || pausedRemaining != nil }
    var isPaused: Bool { pausedRemaining != nil }

    func remaining(at date: Date) -> TimeInterval {
        pausedRemaining ?? max(0, (endsAt ?? date).timeIntervalSince(date))
    }

    func progress(at date: Date) -> Double {
        guard total > 0 else { return 0 }
        return min(max(1 - remaining(at: date) / total, 0), 1)
    }

    func extend(by seconds: TimeInterval) {
        guard isRunning, seconds.isFinite else { return }
        if remaining(at: Date()) + seconds < 30 {
            let t = total
            stop(); onFinish?(t)
            return
        }
        total += seconds
        if let pausedRemaining { self.pausedRemaining = pausedRemaining + seconds }
        else if let endsAt { self.endsAt = endsAt.addingTimeInterval(seconds) }
    }

    func start(minutes: Int) {
        guard minutes > 0 else { return }
        total = TimeInterval(minutes) * 60
        pausedRemaining = nil
        endsAt = Date().addingTimeInterval(total)
        schedule()
    }

    func pause() {
        guard endsAt != nil else { return }
        let left = remaining(at: Date())
        guard left > 0 else { check(); return }
        timer?.invalidate(); timer = nil
        pausedRemaining = left
        endsAt = nil
    }

    func resume() {
        guard let left = pausedRemaining else { return }
        endsAt = Date().addingTimeInterval(left)
        pausedRemaining = nil
        schedule()
    }

    func togglePause() { isPaused ? resume() : pause() }

    func stop() {
        timer?.invalidate(); timer = nil
        endsAt = nil
        pausedRemaining = nil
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
        guard let e = endsAt, e <= Date() else { return }
        let t = total
        stop(); onFinish?(t)
    }
}
