import AppKit
import AVFoundation
import SwiftUI

enum VideoTrim {
    static let actionID = "vid.trim"
    static let frameActionID = "vid.frame"
    static var action: ConvertAction { ConvertAction(id: actionID, title: tr("Обрезать", "Trim"), symbol: "scissors") }
    static var frameAction: ConvertAction {
        ConvertAction(id: frameActionID, title: tr("Выбрать кадр", "Select Frame"), symbol: "camera")
    }
    static var unavailable: ConvertError {
        ConvertError(tr("Не удалось открыть видео для обрезки", "Couldn't open the video for trimming"))
    }

    static func supports(_ url: URL) -> Bool {
        url.isFileURL && ["mp4", "mov"].contains(url.pathExtension.lowercased()) && !Converter.isDirectory(url)
    }

    static func duration(of asset: AVURLAsset) async throws -> Double {
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard duration.isFinite, duration > 0, !tracks.isEmpty else { throw unavailable }
        return duration
    }

    enum Tool {
        case trim, frame

        init?(actionID: String) {
            switch actionID {
            case VideoTrim.actionID: self = .trim
            case VideoTrim.frameActionID: self = .frame
            default: return nil
            }
        }

        var action: ConvertAction { self == .trim ? VideoTrim.action : VideoTrim.frameAction }

        func supports(_ url: URL) -> Bool {
            self == .trim ? VideoTrim.supports(url) : url.isFileURL && FileKind.of(url) == .video
        }
    }

    enum Edit: Sendable {
        case trim(Range)
        case frame(Double)
    }

    static func frameBounds(of asset: AVURLAsset) async throws -> ClosedRange<Double> {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw unavailable }
        let range = try await track.load(.timeRange)
        let start = max(0, range.start.seconds)
        let end = range.end.seconds
        guard start.isFinite, end.isFinite, end > start else { throw unavailable }
        return start...max(start, end - 1 / 60_000)
    }

    static func frame(of asset: AVURLAsset, at seconds: Double, maxSize: CGSize? = nil) async throws -> (image: CGImage, time: CMTime) {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if let maxSize { generator.maximumSize = maxSize }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            let result = try await generator.image(at: time(seconds))
            try Task.checkCancellation()
            return (result.image, result.actualTime)
        } onCancel: { generator.cancelAllCGImageGeneration() }
    }

    struct Range: Equatable, Sendable {
        var start: Double
        var end: Double
        var length: Double { end - start }

        var timeRange: CMTimeRange {
            CMTimeRange(start: VideoTrim.time(start), end: VideoTrim.time(end))
        }

        func isValid(for duration: Double) -> Bool {
            duration.isFinite && start >= 0 && end <= duration && length >= Self.minimum(for: duration) - 0.000_001
        }

        func isEdited(for duration: Double) -> Bool { start > 0.001 || end < duration - 0.001 }

        mutating func move(_ boundary: Boundary, to seconds: Double, duration: Double) {
            let gap = Self.minimum(for: duration)
            switch boundary {
            case .start: start = min(max(0, seconds), max(0, end - gap))
            case .end: end = max(min(duration, seconds), min(duration, start + gap))
            }
        }

        private static func minimum(for duration: Double) -> Double { min(duration, 0.1) }
    }

    enum Boundary: CaseIterable { case start, end }

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
}

@MainActor
final class FileEditWindow: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    private var preview: VideoTrimPreview?
    private var hidden = false

    func show(_ tool: VideoTrim.Tool, url: URL, at point: NSPoint?, save: @escaping (VideoTrim.Edit) -> Void) {
        let title = tool == .trim ? tr("Обрезать видео", "Trim Video") : tool.action.title
        open(title: title, size: NSSize(width: 536, height: 420), at: point) { close in
            let preview = VideoTrimPreview()
            self.preview = preview
            return VideoTrimView(url: url, tool: tool, preview: preview, close: close, save: { edit in
                close()
                save(edit)
            })
        }
    }

    func showRotation(_ files: [URL], at point: NSPoint?, save: @escaping (ImageRotation) -> Void) {
        open(title: tr("Повернуть изображение", "Rotate Image"), size: NSSize(width: 460, height: 350), at: point) { close in
            ImageRotationView(files: files, close: close, save: { rotation in close(); save(rotation) })
        }
    }

    private func open<Content: View>(title: String, size: NSSize, at point: NSPoint?,
                                     content: (@escaping () -> Void) -> Content) {
        window?.close()
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = title
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: content { [weak panel] in panel?.close() })
        window = panel
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point ?? NSEvent.mouseLocation) }) {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - panel.frame.width / 2,
                                         y: screen.visibleFrame.midY - panel.frame.height / 2))
        } else { panel.center() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func setHidden(_ hidden: Bool) {
        guard self.hidden != hidden else { return }
        self.hidden = hidden
        if hidden {
            preview?.player.pause()
            window?.orderOut(nil)
        }
        else { window?.orderFront(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSPanel === window else { return }
        preview?.player.pause()
        preview?.player.replaceCurrentItem(with: nil)
        preview = nil
        window = nil
    }
}

@MainActor
private final class VideoTrimPreview: ObservableObject {
    let player = AVPlayer()
    @Published var playing = false
    @Published var range: VideoTrim.Range?
    @Published var duration: Double = 0
    @Published var frames: [CGImage?] = Array(repeating: nil, count: 8)
    @Published var error: String?
    var frameBounds: ClosedRange<Double>?
    @Published var frameTime: Double?
    @Published var selectedFrame: (requested: Double, actual: Double, image: CGImage)?
    @Published var frameError: (requested: Double, message: String)?
}

@MainActor
private struct VideoTrimView: View {
    let url: URL
    let tool: VideoTrim.Tool
    @ObservedObject var preview: VideoTrimPreview
    let close: () -> Void
    let save: (VideoTrim.Edit) -> Void
    private var player: AVPlayer { preview.player }
    private var playing: Bool { preview.playing }
    private var range: VideoTrim.Range? { preview.range }
    private var duration: Double { preview.duration }
    private var ready: Bool { tool == .trim ? range != nil : preview.frameTime != nil }
    private var edit: VideoTrim.Edit? {
        if tool == .trim, let range, range.isEdited(for: duration) { return .trim(range) }
        if tool == .frame, let frame = preview.selectedFrame, frame.requested == preview.frameTime { return .frame(frame.actual) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(url.lastPathComponent).font(.system(size: TextSize.regular, weight: .medium)).lineLimit(1).truncationMode(.middle)
            ZStack {
                RoundedRectangle(cornerRadius: Radius.medium).fill(.black)
                if tool == .trim, range != nil {
                    TrimVideoSurface(player: player).clipShape(RoundedRectangle(cornerRadius: Radius.medium))
                } else if let error = preview.frameError, error.requested == preview.frameTime {
                    Text(error.message).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 25)
                } else if tool == .frame, let frame = preview.selectedFrame {
                    Image(decorative: frame.image, scale: 1).resizable().scaledToFit()
                        .opacity(frame.requested == preview.frameTime ? 1 : 0.55)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.medium))
                } else if let error = preview.error {
                    Text(error).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 25)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 244)
            timeline
                .opacity(ready ? 1 : 0.45)
            HStack(spacing: 12) {
                if tool == .trim {
                    Button(action: playPreview) { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 16) }
                        .accessibilityLabel(playing ? tr("Пауза", "Pause") : tr("Воспроизвести фрагмент", "Play selection"))
                        .disabled(!ready)
                        .keyboardShortcut(.space, modifiers: [])
                }
                if tool == .trim, let range {
                    Text(tr("Фрагмент \(timestamp(range.length))", "Selection \(timestamp(range.length))"))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else if let time = preview.frameTime {
                    frameStepButton(delta: -0.1, symbol: "chevron.left", key: .leftArrow)
                    Text(timestamp(editTime ?? time)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    frameStepButton(delta: 0.1, symbol: "chevron.right", key: .rightArrow)
                }
                Spacer()
                Button(tr("Отмена", "Cancel"), action: close).buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
                Button(tool == .trim ? tr("Сохранить копию", "Save a Copy") : tr("Сохранить PNG", "Save PNG")) {
                    if let edit { save(edit) }
                }
                .buttonStyle(SilverButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(edit == nil)
            }
        }
        .padding(18)
        .frame(width: 536, height: 420)
        .task { await load() }
        .task(id: preview.frameTime) { await loadSelectedFrame(preview.frameTime) }
        .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) {
            let isPlaying = $0 != .paused
            if preview.playing != isPlaying { preview.playing = isPlaying }
        }
    }

    private var timeline: some View {
        VStack(spacing: 5) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - 20)
                let start = range.map { width * $0.start / duration } ?? 0
                let end = range.map { width * $0.end / duration } ?? width
                ZStack(alignment: .leading) {
                    HStack(spacing: 1) {
                        ForEach(preview.frames.indices, id: \.self) { index in
                            Theme.fill
                                .overlay {
                                    if let image = preview.frames[index] {
                                        GeometryReader { tile in
                                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                                                .frame(width: tile.size.width, height: tile.size.height).clipped()
                                        }
                                    }
                                }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Radius.small))
                    .frame(width: width)
                    if range != nil {
                        Rectangle().fill(.black.opacity(0.62)).frame(width: start)
                        Rectangle().fill(.black.opacity(0.62)).frame(width: width - end).offset(x: end)
                        RoundedRectangle(cornerRadius: Radius.small).strokeBorder(Theme.silver, lineWidth: 2)
                            .frame(width: end - start).offset(x: start)
                        handle(.start, at: start, width: width)
                        handle(.end, at: end, width: width)
                    } else if let time = preview.frameTime {
                        Color.clear.frame(width: width).contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                chooseFrame(Double(value.location.x / width) * duration)
                            })
                            .accessibilityLabel(tr("Позиция кадра", "Frame position"))
                            .accessibilityValue(timestamp(editTime ?? time))
                            .accessibilityAdjustableAction { direction in
                                switch direction {
                                case .increment: chooseFrame(time + 0.1)
                                case .decrement: chooseFrame(time - 0.1)
                                @unknown default: break
                                }
                            }
                        Capsule().fill(Theme.silver).frame(width: 3, height: 34)
                            .offset(x: width * time / duration - 1.5).allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 10)
                .coordinateSpace(name: "trimTimeline")
            }
            .frame(height: 34)
            HStack {
                Text(timestamp(range?.start ?? 0))
                Spacer()
                Text(timestamp(range?.end ?? duration))
            }
            .font(.system(size: TextSize.small, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func handle(_ boundary: VideoTrim.Boundary, at x: CGFloat, width: CGFloat) -> some View {
        let start = boundary == .start
        let value = start ? range?.start : range?.end
        return ZStack {
            RoundedRectangle(cornerRadius: Radius.small).fill(Theme.silver).frame(width: 10)
            Capsule().fill(Theme.onSilver).frame(width: 2, height: 12)
        }
        .frame(width: 20, height: 34)
        .contentShape(Rectangle())
        .offset(x: x - 10)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline")).onChanged {
            adjust(boundary, to: Double(($0.location.x - 10) / width) * duration)
        })
        .accessibilityLabel(start ? tr("Начало фрагмента", "Selection start") : tr("Конец фрагмента", "Selection end"))
        .accessibilityValue(timestamp(value ?? 0))
        .accessibilityAdjustableAction { direction in
            guard let value else { return }
            switch direction {
            case .increment: adjust(boundary, to: value + 0.1)
            case .decrement: adjust(boundary, to: value - 0.1)
            @unknown default: break
            }
        }
    }

    private func adjust(_ boundary: VideoTrim.Boundary, to seconds: Double) {
        guard var updated = range else { return }
        updated.move(boundary, to: seconds, duration: duration)
        preview.range = updated
        player.pause()
        let value = boundary == .start ? updated.start : updated.end
        player.currentItem?.forwardPlaybackEndTime = VideoTrim.time(updated.end)
        player.seek(to: VideoTrim.time(min(value, max(0, duration - 0.01))), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func playPreview() {
        guard let range else { return }
        if playing { player.pause(); return }
        let current = player.currentTime().seconds
        if !current.isFinite || current < range.start || current >= range.end - 0.03 {
            player.seek(to: VideoTrim.time(range.start), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
    }

    private var editTime: Double? {
        if case .frame(let time) = edit { return time }
        return nil
    }

    private func chooseFrame(_ seconds: Double) {
        guard let bounds = preview.frameBounds else { return }
        let clamped = min(bounds.upperBound, max(bounds.lowerBound, seconds))
        if preview.frameTime != clamped { preview.frameTime = clamped }
    }

    private func frameStepButton(delta: Double, symbol: String, key: KeyEquivalent) -> some View {
        Button {
            if let time = preview.frameTime { chooseFrame(time + delta) }
        } label: { Image(systemName: symbol) }
        .keyboardShortcut(key, modifiers: [])
        .accessibilityLabel(delta < 0 ? tr("Назад на 0,1 секунды", "Back 0.1 seconds")
                                     : tr("Вперёд на 0,1 секунды", "Ahead 0.1 seconds"))
    }

    private func loadSelectedFrame(_ time: Double?) async {
        guard let time else { return }
        do {
            try await Task.sleep(nanoseconds: 45_000_000)
            let result = try await VideoTrim.frame(of: AVURLAsset(url: url), at: time, maxSize: CGSize(width: 1000, height: 500))
            guard !Task.isCancelled, preview.frameTime == time else { return }
            preview.frameError = nil
            preview.selectedFrame = (time, result.time.seconds, result.image)
        } catch where !Task.isCancelled && preview.frameTime == time {
            preview.selectedFrame = nil
            preview.frameError = (time, tr("Этот кадр не открылся. Выбери соседний момент.", "Couldn't preview this frame. Choose a nearby time."))
        } catch {}
    }

    private func load() async {
        let asset = AVURLAsset(url: url)
        do {
            let seconds = try await VideoTrim.duration(of: asset)
            guard try await asset.load(.isPlayable) else { throw VideoTrim.unavailable }
            let frameBounds = tool == .frame ? try await VideoTrim.frameBounds(of: asset) : nil
            try Task.checkCancellation()
            preview.duration = seconds
            if let frameBounds {
                preview.frameBounds = frameBounds
                preview.frameTime = frameBounds.lowerBound
            } else {
                preview.range = VideoTrim.Range(start: 0, end: seconds)
                let item = AVPlayerItem(asset: asset)
                item.forwardPlaybackEndTime = VideoTrim.time(seconds)
                player.replaceCurrentItem(with: item)
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 150, height: 100)
            generator.requestedTimeToleranceBefore = VideoTrim.time(0.25)
            generator.requestedTimeToleranceAfter = VideoTrim.time(0.25)
            await withTaskCancellationHandler {
                for index in preview.frames.indices where !Task.isCancelled {
                    let fraction = (Double(index) + 0.5) / Double(preview.frames.count)
                    let image = try? await generator.image(at: VideoTrim.time(seconds * fraction)).image
                    if !Task.isCancelled { preview.frames[index] = image }
                }
            } onCancel: { generator.cancelAllCGImageGeneration() }
        } catch where !Task.isCancelled {
            preview.error = ConvertError.readable(error).message.capitalizedFirst
        } catch {}
    }

    private func timestamp(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded(.down))
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}

private struct TrimVideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
