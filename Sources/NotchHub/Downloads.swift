import AppKit

/// Загрузки в ~/Downloads. Браузеры (Safari, Chrome, Яндекс) публикуют прогресс файла через
/// NSProgress — так же Finder рисует полоску на иконке. Мы на эти публикации подписываемся.
@MainActor
final class DownloadsMonitor: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: ObjectIdentifier
        var name: String
        var fraction: Double?   // nil — размер неизвестен
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var completedURL: URL?

    var onFinish: (@MainActor (URL) -> Void)?

    private var subscriber: Any?
    private var progresses: [ObjectIdentifier: (Progress, URL?, NSKeyValueObservation)] = [:]
    private var lastPublish = Date.distantPast
    private var completionWork: DispatchWorkItem?
    private let completionDuration: TimeInterval
    private var completionID = 0
    private var generation = 0

    /// Общий прогресс для «ушка»: среднее по загрузкам с известным размером.
    var fraction: Double? {
        let known = items.compactMap(\.fraction)
        return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
    }

    init(automaticallyStart: Bool = true, completionDuration: TimeInterval = 3) {
        self.completionDuration = completionDuration
        if automaticallyStart { start() }
    }

    func start() {
        guard subscriber == nil, Prefs.bool(Prefs.downloadsEnabled) else { return }
        generation += 1
        let currentGeneration = generation
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        subscriber = Progress.addSubscriber(forFileURL: dir) { [weak self] progress in
            let url = progress.fileURL ?? progress.userInfo[.fileURLKey] as? URL
            Task { @MainActor in
                guard let self, self.generation == currentGeneration else { return }
                self.track(progress, url: url)
            }
            return { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == currentGeneration else { return }
                    self.untrack(progress, url: url)
                }
            }
        }
    }

    func stop() {
        generation += 1
        completionID += 1
        if let s = subscriber { Progress.removeSubscriber(s) }
        subscriber = nil
        progresses = [:]
        items = []
        completionWork?.cancel(); completionWork = nil
        completedURL = nil
    }

    func track(_ p: Progress, url: URL?) {
        completionID += 1
        completionWork?.cancel(); completionWork = nil
        completedURL = nil
        let id = ObjectIdentifier(p)
        let obs = p.observe(\.fractionCompleted) { [weak self] _, _ in
            Task { @MainActor in self?.publish(throttled: true) }
        }
        progresses[id] = (p, url, obs)
        publish(throttled: false)
    }

    func untrack(_ p: Progress, url: URL?) {
        let id = ObjectIdentifier(p)
        guard progresses[id] != nil else { return }
        let done = p.fractionCompleted >= 0.99 || p.isFinished
        progresses[id] = nil
        publish(throttled: false)
        guard let url, !p.isCancelled else { return }
        let final = Self.finalURL(url)
        if done || FileManager.default.fileExists(atPath: final.path) {
            completedURL = final
            completionID += 1
            let id = completionID
            completionWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.completionID == id else { return }
                    self.completedURL = nil
                }
            }
            completionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + completionDuration, execute: work)
            onFinish?(final)
        }
    }

    private func publish(throttled: Bool) {
        if throttled, Date().timeIntervalSince(lastPublish) < 0.5 { return }
        lastPublish = Date()
        items = progresses.map { id, v in
            let name = v.1.map { Self.finalURL($0).lastPathComponent } ?? tr("Загрузка", "Download")
            return Item(id: id, name: name, fraction: v.0.totalUnitCount > 0 ? v.0.fractionCompleted : nil)
        }
        .sorted { $0.name < $1.name }
    }

    /// «file.zip.crdownload» / «file.zip.download» → «file.zip».
    nonisolated static func finalURL(_ url: URL) -> URL {
        ["crdownload", "download", "part"].contains(url.pathExtension.lowercased()) ? url.deletingPathExtension() : url
    }
}
