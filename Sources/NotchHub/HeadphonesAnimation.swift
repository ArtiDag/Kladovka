import AppKit
import AVFoundation
import SwiftUI

enum HeadphonesAnimation {
    static let resources = URL(fileURLWithPath: "/System/Library/CoreServices/BluetoothUIService.app/Contents/Resources", isDirectory: true)

    static func movie(for battery: HeadphonesBattery, resources: URL = resources) -> URL? {
        var ids: [Int] = battery.productID.map { [$0] } ?? []
        let name = battery.name.lowercased()
        if name.contains("airpods"), !name.contains("max") {
            if name.contains("pro") {
                ids += name.contains("pro 3") ? [8231, 8212, 8206] : [8212, 8206]
            } else if name.contains("4") {
                ids += [8217, 8211, 8194]
            } else if name.contains("3") {
                ids += [8211, 8194]
            } else {
                ids += [8194, 8207]
            }
        }
        // Ролики читаются с Mac пользователя; чужие материалы не включаются в установщик.
        return ids.lazy.map { id in
            resources.appendingPathComponent("Banner-PID-\(id)-mov/Banner-PID-\(id)-Loop.mov")
        }.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }
}

struct HeadphonesMovie: NSViewRepresentable {
    let url: URL
    let playing: Bool
    let onReady: (Bool) -> Void

    func makeNSView(context: Context) -> HeadphonesMovieView { HeadphonesMovieView() }
    func updateNSView(_ view: HeadphonesMovieView, context: Context) {
        view.configure(url: url, playing: playing, onReady: onReady)
    }
    static func dismantleNSView(_ view: HeadphonesMovieView, coordinator: ()) { view.stop() }
}

final class HeadphonesMovieView: NSView {
    private let videoLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var readiness: NSKeyValueObservation?
    private var currentURL: URL?
    private var ready: ((Bool) -> Void)?
    private(set) var isPlaying = false
    var playbackTime: TimeInterval { player?.currentTime().seconds ?? 0 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        videoLayer.videoGravity = .resizeAspect
        videoLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(videoLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    func configure(url: URL, playing: Bool, onReady: @escaping (Bool) -> Void) {
        ready = onReady
        if currentURL != url {
            stop()
            currentURL = url
            let queue = AVQueuePlayer()
            queue.isMuted = true
            queue.automaticallyWaitsToMinimizeStalling = false
            player = queue
            videoLayer.player = queue
            readiness = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let isReady = layer.isReadyForDisplay
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentURL == url else { return }
                    self.ready?(isReady)
                }
            }
            looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
        }
        guard playing != isPlaying else { return }
        isPlaying = playing
        if playing { player?.playImmediately(atRate: 2) }
        else { player?.pause() }
    }

    func stop() {
        readiness?.invalidate(); readiness = nil
        player?.pause()
        looper?.disableLooping(); looper = nil
        player?.removeAllItems(); player = nil
        videoLayer.player = nil
        currentURL = nil
        isPlaying = false
    }
}
