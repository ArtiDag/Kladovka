import AppKit
import Combine
import SwiftUI

@MainActor
final class ConversionJob: ObservableObject {
    struct Result {
        let files: [URL]
        let unchanged: Int
        let failed: Int
        let firstError: String?
        let stopped: Bool
        let note: String?
    }

    let action: ConvertAction
    let files: [URL]
    let canCancelCurrent: Bool
    let canStopAfterCurrent: Bool
    var cancelCurrent: (() -> Void)?
    var wasPresented = false
    @Published private(set) var stopRequested = false
    @Published private(set) var processed = 0
    @Published private(set) var fraction: Double?
    @Published private(set) var result: Result?

    init(action: ConvertAction, files: [URL], canCancelCurrent: Bool, canStopAfterCurrent: Bool) {
        self.action = action
        self.files = files
        self.canCancelCurrent = canCancelCurrent
        self.canStopAfterCurrent = canStopAfterCurrent
    }

    var canStop: Bool { canCancelCurrent || (canStopAfterCurrent && processed < files.count - 1) }

    func stop() {
        guard result == nil, !stopRequested, canStop else { return }
        stopRequested = true
        if canCancelCurrent { cancelCurrent?() }
    }

    func update(fileIndex: Int, fraction: Double) {
        guard result == nil, !stopRequested, fileIndex == processed, fraction.isFinite else { return }
        let overall = (Double(fileIndex) + min(1, max(0, fraction))) / Double(files.count)
        self.fraction = max(self.fraction ?? 0, overall)
    }

    func completeFile() {
        processed += 1
        fraction = Double(processed) / Double(files.count)
    }

    func finish(_ summary: Result) {
        cancelCurrent = nil
        result = summary
    }
}

@MainActor
final class ConversionProgressWindows {
    private struct Entry {
        let job: ConversionJob
        let point: NSPoint
        let reveal: ([URL]) -> Void
        var panel: NSPanel?
        var delay: Task<Void, Never>?
        var observer: AnyCancellable?
    }

    private let size = NSSize(width: 280, height: 100)
    private var entries: [UUID: Entry] = [:]
    private var hidden = false

    func track(_ job: ConversionJob, at point: NSPoint, reveal: @escaping ([URL]) -> Void) {
        let id = UUID()
        entries[id] = Entry(job: job, point: point, reveal: reveal)
        entries[id]?.observer = job.$result.dropFirst().sink { [weak self] result in
            guard result != nil else { return }
            Task { @MainActor in self?.finished(id) }
        }
        entries[id]?.delay = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self?.show(id) }
        }
    }

    func setHidden(_ value: Bool) {
        guard hidden != value else { return }
        hidden = value
        for id in Array(entries.keys) {
            if hidden { entries[id]?.panel?.orderOut(nil) }
            else if entries[id]?.delay == nil { show(id) }
        }
    }

    private func show(_ id: UUID) {
        entries[id]?.delay = nil
        guard !hidden, let entry = entries[id] else { return }
        if let panel = entry.panel { panel.orderFrontRegardless(); return }
        guard entry.job.result == nil else { return }
        let frame = frame(at: entry.point)
        let panel = NotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NotchHostingView(rootView: ConversionProgressCard(job: entry.job, size: size, dismiss: { [weak self] in
            self?.remove(id)
        }, reveal: { [weak self] urls in
            entry.reveal(urls)
            self?.remove(id)
        }))
        entries[id]?.panel = panel
        panel.orderFrontRegardless()
        entry.job.wasPresented = true
    }

    private func finished(_ id: UUID) {
        guard entries[id]?.panel != nil, !hidden else { remove(id); return }
        entries[id]?.delay = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self?.remove(id) }
        }
    }

    private func remove(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.delay?.cancel()
        entry.observer?.cancel()
        entry.panel?.close()
    }

    private func frame(at point: NSPoint) -> NSRect {
        let visible = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? NSRect(origin: point, size: size)
        let x = min(max(point.x - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        let top = min(point.y - 12, visible.maxY - 8)
        let occupied = entries.values.compactMap { $0.panel?.frame }
        for offset in 0...min(occupied.count, 6) {
            let y = top - size.height - CGFloat(offset) * (size.height + 8)
            let candidate = NSRect(origin: NSPoint(x: x, y: y), size: size)
            if candidate.minY >= visible.minY + 8, !occupied.contains(where: { $0.intersects(candidate) }) { return candidate }
        }
        let y = min(max(point.y + 12, visible.minY + 8), visible.maxY - size.height - 8)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }
}

@MainActor
private struct ConversionProgressCard: View {
    @ObservedObject var job: ConversionJob
    let size: CGSize
    let dismiss: () -> Void
    let reveal: ([URL]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: job.action.symbol).foregroundStyle(.secondary).frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: TextSize.body, weight: .semibold)).lineLimit(1)
                    Text(detail).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(2)
                        .help(job.result?.firstError ?? detail)
                }
                Spacer(minLength: 4)
                if job.result != nil || (job.canStop && !job.stopRequested) {
                    Button(action: job.result == nil ? job.stop : dismiss) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: TextSize.large)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(closeLabel)
                    .accessibilityLabel(closeLabel)
                }
            }
            if let result = job.result {
                if !result.files.isEmpty {
                    Button(tr("Показать", "Show")) { reveal(result.files) }
                        .buttonStyle(SilverButtonStyle())
                }
            } else if let fraction = job.fraction {
                ProgressView(value: fraction).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.large))
        .overlay { RoundedRectangle(cornerRadius: Radius.large).strokeBorder(Theme.fillStrong) }
    }

    private var title: String {
        guard let result = job.result else { return job.action.title }
        if result.stopped { return tr("Остановлено", "Stopped") }
        if result.files.isEmpty && result.failed > 0 { return tr("Не получилось", "Couldn't finish") }
        return tr("Готово · \(job.action.title)", "Done · \(job.action.title)")
    }

    private var detail: String {
        if let result = job.result {
            if result.files.isEmpty, result.unchanged == 0, let error = result.firstError { return error.capitalizedFirst }
            var lines: [String] = []
            if !result.files.isEmpty { lines.append(tr("Сохранено \(result.files.count)", "\(result.files.count) saved")) }
            if result.unchanged > 0 { lines.append(tr("Без изменений \(result.unchanged)", "\(result.unchanged) unchanged")) }
            if result.failed > 0 { lines.append(tr("Ошибок \(result.failed)", "\(result.failed) failed")) }
            if lines.isEmpty { return tr("Файлы не сохранены", "No files saved") }
            if result.unchanged == 0, result.failed == 0, let note = result.note { lines.append(note) }
            return lines.joined(separator: " · ")
        }
        if job.stopRequested { return tr("Останавливаю…", "Stopping…") }
        return job.files.count == 1 ? job.files[0].lastPathComponent
            : tr("Обработано \(job.processed) из \(job.files.count)", "\(job.processed) of \(job.files.count) processed")
    }

    private var closeLabel: String {
        if job.result != nil { return tr("Закрыть", "Close") }
        if job.canCancelCurrent { return tr("Остановить", "Stop") }
        return tr("Остановить после текущего файла", "Stop after the current file")
    }
}
