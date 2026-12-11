import CoreServices
import Foundation
import ImageIO

enum ScreenshotSystemPreferences {
    private static let domain = "com.apple.screencapture" as CFString
    private static let thumbnailKey = "show-thumbnail" as CFString

    static var savesImmediately: Bool {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(thumbnailKey, domain) as? Bool) == false
    }

    @discardableResult static func setSavesImmediately(_ immediate: Bool) -> Bool {
        CFPreferencesSetAppValue(thumbnailKey, immediate ? kCFBooleanFalse : kCFBooleanTrue, domain)
        return CFPreferencesAppSynchronize(domain)
    }
}

struct ScreenshotSelection {
    private var windowMode = false
    private var origin: CGPoint?

    mutating func toggleWindowMode() { windowMode.toggle(); origin = nil }
    mutating func begin(at point: CGPoint) { origin = point }

    mutating func finish(at point: CGPoint) -> Bool {
        guard let origin else { return false }
        self.origin = nil
        return windowMode || (abs(point.x - origin.x) >= 3 && abs(point.y - origin.y) >= 3)
    }
}

@MainActor
final class ScreenshotMonitor {
    var onCapture: ((URL) -> Void)?
    var onCaptureStarted: (() -> Void)?

    private let directory: () -> URL
    private var stream: FSEventStreamRef?
    private var watchedDirectory: URL?
    private var timer: Timer?
    private var startedAt = Date.distantPast
    private var lastLocationCheck = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
    private var imported: [URL: Date] = [:]
    private var selection: (expires: Date, gesture: ScreenshotSelection)?
    private var earlyNotice: Task<Void, Never>?

    init(directory: @escaping () -> URL = { ScreenshotMonitor.saveDirectory() }) {
        self.directory = directory
    }

    func start() {
        guard timer == nil else { return }
        startedAt = Date()
        refreshLocation()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLocation() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        selection = nil
        earlyNotice?.cancel(); earlyNotice = nil
        timer?.invalidate()
        timer = nil
        closeStream()
        lastLocationCheck = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        imported.removeAll()
    }

    func prepareCapture(entireScreen: Bool) {
        guard timer != nil, !ScreenshotSystemPreferences.savesImmediately,
              UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "target-screenshot").map({ $0 == "file" }) != false else { return }
        selection = nil
        if entireScreen { scheduleEarlyNotice() }
        else { selection = (Date().addingTimeInterval(60), ScreenshotSelection()) }
    }

    func cancelSelection() { selection = nil }
    func toggleWindowSelection() { selection?.gesture.toggleWindowMode() }
    func beginSelection(at point: CGPoint) { selection?.gesture.begin(at: point) }

    func endSelection(at point: CGPoint, copiesToClipboard: Bool) {
        guard let current = selection, current.expires >= Date() else { selection = nil; return }
        guard selection?.gesture.finish(at: point) == true else { return }
        selection = nil
        if !copiesToClipboard { scheduleEarlyNotice() }
    }

    private func scheduleEarlyNotice() {
        earlyNotice?.cancel()
        earlyNotice = Task { [weak self] in
            // Give Screenshot a frame to capture the area before our card appears.
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            self?.earlyNotice = nil
            self?.onCaptureStarted?()
        }
    }

    private func refreshLocation() {
        let since = lastLocationCheck
        lastLocationCheck = FSEventsGetCurrentEventId()
        let folder = directory().resolvingSymlinksInPath().standardizedFileURL
        guard folder != watchedDirectory else { return }
        closeStream()

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                                             | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, { _, context, _, paths, flags, _ in
            guard let context,
                  let paths = Unmanaged<NSArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            let monitor = Unmanaged<ScreenshotMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                for (index, path) in paths.enumerated() where flags[index] & UInt32(kFSEventStreamEventFlagItemIsFile) != 0 {
                    monitor.inspect(URL(fileURLWithPath: path).standardizedFileURL)
                }
            }
        }, &context, [folder.path] as CFArray, since, 0.05, flags) else { return }

        self.stream = stream
        watchedDirectory = folder
        FSEventStreamSetDispatchQueue(stream, .main)
        if !FSEventStreamStart(stream) { closeStream() }
    }

    private func closeStream() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        watchedDirectory = nil
    }

    private func inspect(_ url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL.path == watchedDirectory?.path,
              ShelfImage.supports(url),
              let values = try? url.resourceValues(forKeys: [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
              let created = values.creationDate, created >= startedAt, imported[url] != created,
              values.isRegularFile == true, values.isSymbolicLink != true, Self.isSystemCapture(url),
              let image = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetStatus(image) == .statusComplete else { return }
        imported[url] = created
        earlyNotice?.cancel(); earlyNotice = nil
        onCapture?(url)
    }

    private static func isSystemCapture(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            var bytes = Data(count: 128)
            let size = bytes.withUnsafeMutableBytes {
                getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
            }
            guard size > 0 else { return false }
            let value = try? PropertyListSerialization.propertyList(from: bytes.prefix(size), options: [], format: nil)
            return value as? Bool == true
        }
    }

    private nonisolated static func saveDirectory() -> URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            if expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }
        return URL.desktopDirectory
    }
}
