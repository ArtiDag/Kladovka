import AppKit
import SwiftUI
import PDFKit
import ImageIO
import UniformTypeIdentifiers

private struct AuditFailure: Error { let message: String }

@main struct AppAuditChecks {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kladovka-audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var passed = 0, failed = 0
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw AuditFailure(message: message) }
        }
        func run(_ name: String, _ body: () async throws -> Void) async {
            do { try await body(); passed += 1; print("PASS: \(name)") }
            catch { failed += 1; print("FAIL: \(name): \(error)") }
        }
        func file(_ name: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url
        }
        await run("System type registry: JPG, PNG, PDF, MP4, WAV") {
            for (ext, kind) in [("jpg", FileKind.image), ("png", .image), ("pdf", .pdf), ("mp4", .video), ("wav", .audio)] {
                try check(FileKind.of(root.appendingPathComponent("test." + ext)) == kind, ext)
            }
        }
        await run("Timer start, extension, stop, finish callback") {
            let timer = FocusTimer()
            var finishes = 0
            timer.onFinish = { _ in finishes += 1 }
            timer.start(minutes: 5)
            try check(timer.isRunning && timer.remaining(at: Date()) > 299, "start")
            timer.extend(by: 60)
            try check(timer.total == 360 && timer.remaining(at: Date()) > 359, "extension")
            timer.stop()
            try check(!timer.isRunning && finishes == 0, "stop must not finish")
            timer.start(minutes: 1)
            timer.extend(by: -60)
            try check(!timer.isRunning && finishes == 1, "finish once")
        }
        await run("Music bridge JSON and empty state") {
            try check(NowPlaying.from(json: ["empty": true]) == nil, "empty")
            let p = NowPlaying.from(json: ["title": "Трек", "artist": "Artist", "duration": 180, "elapsed": 25,
                                          "playing": true, "artwork": Data([1, 2, 3]).base64EncodedString()])
            try check(p?.title == "Трек" && p?.duration == 180 && p?.playing == true && p?.artwork == Data([1, 2, 3]), "decode")
        }
        await run("Regression: sparse artwork, stable image identity, track/source changes and late media callbacks") {
            try await RegressionChecks.mediaSnapshots()
        }
        await run("Regression: selected Yandex source, foreign-media isolation and exclusive control routing") {
            try await RegressionChecks.musicSourceSelection()
        }
        await run("Regression: pinned Play launches in the background, serializes commands and cancels stale actions") {
            try await PlaybackRegressionChecks.pinnedLifecycle()
        }
        await run("Regression: running Yandex controls never open windows and delivery requires observed playback") {
            try await PlaybackRegressionChecks.pinnedBackgroundAndAcknowledgement()
        }
        await run("Regression: only explicit cold Play may launch the selected background app") {
            try await PlaybackRegressionChecks.coldBackgroundLaunchPolicy()
        }
        await run("AirPods independent battery values and minimum") {
            let b = HeadphonesBattery(name: "Test", left: 80, right: 20, caseLevel: 5)
            try check(b.minLevel == 20 && !b.summary.isEmpty, "headphones minimum excludes case")
            try check(HeadphonesBattery(name: "Test").minLevel == nil, "unknown battery")
        }
        await run("System monitor sample, valid CPU and memory") {
            guard let s = SystemStats.sample() else { throw AuditFailure(message: "no snapshot") }
            try check(s.cpu.isFinite && (0...100).contains(s.cpu) && s.memTotal > 0 && s.memUsed > 0, "invalid metrics")
            try check(s.diskUsed <= s.diskTotal, "invalid disk")
        }
        await run("Mail notification cache decodes fixture and rejects invalid data") {
            let data = try PropertyListSerialization.data(fromPropertyList: ["req": ["titl": " Sender ", "subt": "Subject", "body": "Body"]], format: .binary, options: 0)
            let entry = NotificationCache.entry(42, data)
            try check(entry?.recID == 42 && entry?.title == "Sender" && entry?.subtitle == "Subject", "notification decode")
            try check(NotificationCache.entry(43, Data("broken".utf8)) == nil, "corrupt notification")
        }
        for (name, check) in ReviewFixChecks.all { await run("Review: " + name, check) }
        await run("Shelf order, deduplication, group selection and cancelled drag") {
            let suite = TestSettings.suite("Kladovka.ShelfAudit." + UUID().uuidString)
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let shelf = ShelfStore(defaults: defaults)
            let a = try file("shelf-one.txt", "one"), b = try file("shelf-two.txt", "two")
            shelf.add([a, b, a]); try check(shelf.items == [a, b], "deduplication")
            try check(shelf.reorder([b], at: 0) && shelf.items == [b, a], "order")
            shelf.toggleSelection(a); shelf.toggleSelection(b)
            try check(shelf.dragURLs(a) == [b, a], "group order")
            shelf.dragBegan(); shelf.dragEnded([a, b], operation: [])
            try check(shelf.items == [b, a] && !shelf.isDraggingOut, "cancelled drag")
            shelf.remove(a); try check(!shelf.selection.contains(a), "stale selection")
        }
        await run("Shelf drop order, insertion gaps and mouse wheel scrolling") {
            let suite = TestSettings.suite("Kladovka.ShelfDropAudit." + UUID().uuidString)
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let shelf = ShelfStore(defaults: defaults)
            let files = try (0..<8).map { try file("shelf-drop-\($0).txt", "\($0)") }
            shelf.add(files)
            shelf.toggleSelection(files[1]); shelf.toggleSelection(files[3])
            try check(shelf.reorder(shelf.dragURLs(files[1]), at: 5), "allow a local drop of a selected group")
            let reordered = [files[0], files[2], files[4], files[1], files[3], files[5], files[6], files[7]]
            try check(shelf.items == reordered && ShelfStore(defaults: defaults).items == reordered, "persist reordering and preserve group order")
            try check(!shelf.reorder([root.appendingPathComponent("another-file")], at: 1), "reject files from outside the shelf")
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            try check(pasteboard.writeObjects([FileDragView.pasteboardWriter(for: files[1], reorderable: true)]), "provide a native drag item")
            let externalURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            try check(pasteboard.types?.contains(FileDragView.shelfReorderType) == true && externalURLs == [files[1]],
                      "mark shelf drags for local reordering while preserving the file URL for other apps")
            try check(ShelfRowLayout.insertion(at: 3, count: files.count) == 0
                      && ShelfRowLayout.insertion(at: ShelfRowLayout.stride, count: files.count) == 1
                      && ShelfRowLayout.insertion(at: ShelfRowLayout.width(files.count), count: files.count) == files.count,
                      "drop positions include gaps and both ends")

            let scroll = ShelfScrollContainer()
            scroll.frame = CGRect(x: 0, y: 0, width: 280, height: 114)
            scroll.documentView = NSView(frame: .zero)
            scroll.updateWidth(ShelfRowLayout.width(files.count))
            scroll.layoutSubtreeIfNeeded()
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0),
                  let scrollEvent = NSEvent(cgEvent: event) else { throw AuditFailure(message: "create mouse wheel event") }
            scroll.scrollWheel(with: scrollEvent)
            try check(scroll.hasHorizontalScroller && scroll.contentView.bounds.minX > 0, "vertical wheel must advance the native horizontal viewport")
        }
        await run("Screenshot files arrive on the shelf once and copy as an image") {
            let directory = root.resolvingSymlinksInPath().appendingPathComponent("Screenshots", isDirectory: true).standardizedFileURL
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let suite = TestSettings.suite("Kladovka.ScreenshotAudit." + UUID().uuidString)
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let shelf = ShelfStore(defaults: defaults)
            let monitor = ScreenshotMonitor(directory: { directory })
            defer { monitor.stop() }
            let oldFile = try file("existing-shelf-file.txt", "existing")
            shelf.add([oldFile])
            var received: [URL] = []
            monitor.onCapture = { url in received.append(url); shelf.add([url], atFront: true) }

            let context = CGContext(data: nil, width: 20, height: 15, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(gray: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 15))
            let bitmap = context.makeImage()!
            let marker = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
            @MainActor func mark(_ url: URL) throws {
                let result = marker.withUnsafeBytes {
                    setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, $0.count, 0, 0)
                }
                try check(result == 0, "set screenshot metadata")
            }
            @MainActor func image(_ filename: String, as type: UTType = .png) throws -> URL {
                let url = directory.appendingPathComponent(filename)
                let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(destination, bitmap, nil)
                try check(CGImageDestinationFinalize(destination), "create screenshot fixture")
                return url
            }
            let oldScreenshot = try image("Screenshot old.png")
            try mark(oldScreenshot)
            monitor.start()
            _ = try image("Screenshot ordinary image.png")
            let screenshot = try image("Снимок экрана.png")
            try mark(screenshot)
            try mark(oldScreenshot) // An attribute event on a pre-existing capture must be ignored.
            for _ in 0..<30 where received.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
            try check(received == [screenshot] && shelf.items == [screenshot, oldFile],
                      "add only the new system screenshot first (received \(received.map(\.lastPathComponent)))")
            try check(ShelfStore(defaults: defaults).items == shelf.items, "restore screenshot from saved shelf")
            try check(ShelfImage.thumbnail(screenshot)?.width == 20, "thumbnail is a preview of the image")
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let original = try Data(contentsOf: screenshot)
            try check(ShelfImage.copy(screenshot, to: pasteboard) && pasteboard.data(forType: .png) == original, "paste the original PNG bytes")
            let jpeg = try image("Capture in another format.jpg", as: .jpeg)
            try check(ShelfImage.copy(jpeg, to: pasteboard), "copy non-PNG screenshot as PNG")
            try check(pasteboard.data(forType: .png).flatMap { NSImage(data: $0) } != nil, "converted clipboard image decodes")

            shelf.dragBegan(); shelf.dragEnded(shelf.dragURLs(screenshot), operation: [])
            try check(shelf.items.first == screenshot, "cancelled drag keeps screenshot")
            shelf.dragBegan(); shelf.dragEnded(shelf.dragURLs(screenshot), operation: .copy)
            try mark(screenshot)
            try await Task.sleep(nanoseconds: 400_000_000)
            try check(received == [screenshot] && shelf.items == [oldFile], "completed drag removes only the shelf entry without re-importing it")
            let after = try Data(contentsOf: screenshot)
            try check(after == original, "source screenshot preserved")
        }
        await run("Screenshot notice opens the matching shelf tile and stays quiet in presentation mode") {
            let suite = TestSettings.suite("Kladovka.ScreenshotPeekAudit." + UUID().uuidString)
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = AppModel(shelf: ShelfStore(defaults: defaults))
            defer { model.media.stop(); model.downloads.stop(); model.recording.stop() }
            var shown: Peek?
            UserDefaults.standard.register(defaults: [Prefs.screenshotsOnShelf: true, Prefs.screenshotsCopied: true])
            var copiedShots: [URL] = []
            model.copyScreenshot = { copiedShots.append($0) }
            var openRequests = 0
            model.onPresent = { shown = $0 }
            model.onToggleRequest = { if $0 { openRequests += 1 } }
            let first = try file("screenshot-one.png", "one"), second = try file("screenshot-two.png", "two")
            var selection = ScreenshotSelection()
            selection.begin(at: .zero)
            try check(!selection.finish(at: CGPoint(x: 1, y: 1)), "a click cannot finish an area capture")
            selection.begin(at: .zero)
            try check(selection.finish(at: CGPoint(x: 10, y: 20)), "an area drag can trigger the early card")
            selection.toggleWindowMode()
            selection.begin(at: .zero)
            try check(selection.finish(at: .zero), "a click can finish a window capture")
            model.screenshotSaving()
            let early = shown
            try check(early?.style == .screenshot && early?.action == nil && model.shelf.items.isEmpty,
                      "the early card cannot open a file that macOS has not yet saved")
            model.peek = early
            model.screenshotSaved(first)
            let firstNotice = shown
            try check(firstNotice?.id == early?.id && firstNotice?.action != nil,
                      "saving upgrades the same screenshot card")
            model.peek = nil
            model.screenshotSaved(second)
            try check(firstNotice?.style == .screenshot && firstNotice?.action != nil && shown?.subtitle != nil,
                      "each finished screenshot has its own actionable notice")
            firstNotice?.action?()
            try check(model.tab == .shelf && model.shelfReveal?.url == first && openRequests == 1,
                      "the action reveals the clicked screenshot even when a newer one exists")
            try check(copiedShots == (Prefs.bool(Prefs.screenshotsCopied) ? [first, second] : []), "each screenshot is copied exactly when the setting is on")
            model.presentationActive = true
            shown = nil
            let third = try file("screenshot-three.png", "three")
            model.screenshotSaved(third)
            model.present(Peek(style: .timer, title: "Timer", subtitle: "", icon: "timer", tint: .white))
            firstNotice?.action?()
            try check(model.shelf.items == [third, second, first] && shown == nil && openRequests == 1,
                      "presentation hides notices and their actions while continuing to save screenshots")
            model.presentationActive = false
            model.screenshotSaved(try file("screenshot-four.png", "four"))
            try check(shown?.style == .screenshot, "fresh notices resume when presentation ends")
            var surfaceStates: [Bool] = []
            model.onCaptureVisibilityChanged = { [weak model] in
                if let model { surfaceStates.append(model.captureOverlaysHidden) }
            }
            model.recording.update(active: true)
            shown = nil
            let fourth = try file("during-capture.png", "capture")
            model.screenshotSaved(fourth)
            try check(model.captureOverlaysHidden && model.showsCompactRecording && model.shelf.items.first == fourth && shown == nil,
                      "native recording shows only compact controls while keeping screenshots on the shelf")
            model.presentationActive = true
            try check(!model.showsCompactRecording, "presentation mode hides the recording controls as well")
            model.presentationActive = false
            model.recording.update(active: false, finished: false)
            try check(!model.captureOverlaysHidden && !model.showsCompactRecording && surfaceStates == [true, false],
                      "surface visibility restores after a native recording ends")
            model.recording.update(active: true)
            model.recording.update(active: false)
            try check(model.mode == .collapsed && model.peek == nil, "search for saved recordings without showing a waiting card")
        }
        await run("Audio WAV → AIFF, M4A, FLAC; source preserved") {
            let src = root.appendingPathComponent("audio.wav")
            var wav = Data()
            func tag(_ s: String) { wav.append(Data(s.utf8)) }
            func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { wav.append(contentsOf: $0) } }
            func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { wav.append(contentsOf: $0) } }
            tag("RIFF"); u32(36 + 44100 * 2); tag("WAVEfmt "); u32(16); u16(1); u16(1)
            u32(44100); u32(88200); u16(2); u16(16); tag("data"); u32(88200)
            wav.append(Data(repeating: 0, count: 88200)); try wav.write(to: src)
            for action in ["aud.aiff", "aud.m4a", "aud.flac"] {
                let out = try await Converter.perform(action, src) { _ in }
                try check(try Data(contentsOf: out).count > 0, "empty audio: " + action)
            }
            try check(try Data(contentsOf: src) == wav, "source changed")
        }
        await run("PNG → JPG, selectable rotation, resize; original preserved") {
            let src = root.appendingPathComponent("image.png")
            let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 0.5, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
            let dest = CGImageDestinationCreateWithURL(src as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
            try check(CGImageDestinationFinalize(dest), "fixture")
            let original = try Data(contentsOf: src)
            let service = ConverterService()
            var offered: [URL] = []
            service.onChooseRotation = { files, _ in offered = files }
            service.run(ImageRotation.action, [src])
            try check(offered == [src] && service.running == 0, "rotation opens a chooser before writing")
            let cases: [(String, ImageRotation?, Int, Int)] = [
                ("to.jpg", nil, 120, 80), ("img.rotate", .right, 80, 120), ("img.rotate", .left, 80, 120),
                ("img.rotate", .halfTurn, 120, 80), ("img.half", nil, 60, 40)
            ]
            var rotated = Set<Data>()
            for (action, angle, w, h) in cases {
                let out = try await Converter.perform(action, src, rotation: angle) { _ in }
                guard let source = CGImageSourceCreateWithURL(out as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { throw AuditFailure(message: "unreadable output: " + action) }
                try check(image.width == w && image.height == h, "dimensions: " + action)
                if angle != nil { rotated.insert(try Data(contentsOf: out)) }
            }
            try check(rotated.count == 3, "asymmetric image must rotate differently for all three angles")
            try check(try Data(contentsOf: src) == original, "original changed")
        }
        await run("CSV → TSV → CSV with Cyrillic and quoted separators") {
            let src = try file("table.csv", "name,value\n\"Москва, РФ\",42\n")
            let tsv = try await Converter.perform("tab.tsv", src) { _ in }
            try check(try String(contentsOf: tsv, encoding: .utf8) == "name\tvalue\nМосква, РФ\t42\n", "TSV content")
            let csv = try await Converter.perform("tab.csv", tsv) { _ in }
            try check(try String(contentsOf: csv, encoding: .utf8) == "name,value\n\"Москва, РФ\",42\n", "CSV content")
        }
        await run("CSV single empty quoted field preserved") {
            try check(Converter.parseTable("\"\"", delimiter: ",") == [[""]], "empty cell is lost")
        }
        await run("Single-file ZIP preserves contents without extra parent folder") {
            let src = try file("archive source.txt", "Привет\nTest")
            let archive = try await Converter.perform("zip", src) { _ in }
            let folder = try await Converter.perform("unzip", archive) { _ in }
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
            print("ZIP extraction: \(folder.lastPathComponent), directory=\(isDirectory.boolValue)")
            try check(isDirectory.boolValue, "single-file ZIP extracts to a file without original extension")
            let entries = FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []
            print("ZIP entries: \(entries)")
            guard let relative = entries.first(where: { $0.hasSuffix("/" + src.lastPathComponent) || $0 == src.lastPathComponent })
            else { throw AuditFailure(message: "archived file missing") }
            try check(try Data(contentsOf: folder.appendingPathComponent(relative)) == Data(contentsOf: src), "archive contents")
            try check(entries.contains(src.lastPathComponent), "unexpected parent directory included in single-file ZIP")
            try check(try Data(contentsOf: folder.appendingPathComponent(src.lastPathComponent)) == Data(contentsOf: src), "archive contents")
        }
        await run("Multiple files ZIP roundtrip with Unicode names") {
            let a = try file("Первый.txt", "one"), b = try file("Второй.txt", "two")
            let archive = try Converter.performMulti("zip", [a, b])
            let folder = try await Converter.perform("unzip", archive) { _ in }
            for src in [a, b] {
                try check(try Data(contentsOf: folder.appendingPathComponent(src.lastPathComponent)) == Data(contentsOf: src), "archive contents")
            }
        }
        await run("GZIP roundtrip; original filename restored") {
            let src = try file("gzip-source.txt", "Привет gzip")
            let archive = try await Converter.perform("arc.gz", src) { _ in }
            let out = try await Converter.perform("unzip", archive) { _ in }
            try check(try Data(contentsOf: out) == Data(contentsOf: src), "gzip contents")
            try check(out.pathExtension == "txt", "restored file has no .txt extension: " + out.lastPathComponent)
        }
        await run("Missing source and unknown action return errors") {
            do { _ = try await Converter.perform("to.png", root.appendingPathComponent("missing.jpg")) { _ in }
                throw AuditFailure(message: "missing source accepted")
            } catch is ConvertError { }
            do { _ = try await Converter.perform("unknown", root.appendingPathComponent("missing")) { _ in }
                throw AuditFailure(message: "unknown action accepted")
            } catch is ConvertError { }
        }
        await run("Regression: permission denial cannot loop") { try await RegressionChecks.reminders() }
        await run("Regression: stale weather, city change, zero coordinates, stop") { try await RegressionChecks.weather() }
        await run("Regression: next meeting notified during current meeting") { try RegressionChecks.calendar() }
        await run("Regression: partial cleanup, retry, running cache protection") { try RegressionChecks.cleanup(root: root) }
        await run("Regression: successful and cancelled shelf group drag") { try RegressionChecks.shelf(root: root) }
        await run("Regression: wheel geometry, stable targets, metadata generations and single delivery") { try await RegressionChecks.wheel() }
        await run("Regression: wheel trim, MOV and MP4 export, original preservation and cancellation") { try await RegressionChecks.videoTrim(root: root) }
        await run("Regression: anchored conversion progress, late updates and stop behavior") { try await RegressionChecks.conversionProgress(root: root) }
        await run("Regression: RAM categories reconcile independently of process RSS") { try RegressionChecks.memoryBreakdown() }
        await run("Regression: immediate headphones card, delayed battery, disconnect, parsing") { try await RegressionChecks.headphones() }
        await run("Regression: immediate battery read, partial charge, late case, retries and cancellation") { try await RegressionChecks.headphonesBatteryRefresh() }
        await run("Regression: calendar grid, leap day, first weekday, DST and event overlap") { try RegressionChecks.calendarPanel() }
        await run("Regression: native recording detection, clock, stop failure and permissions") { try await RegressionChecks.systemRecording() }
        await run("Regression: AirPods movie selection, real playback, pause and teardown") { try await RegressionChecks.headphoneAnimation(root: root) }
        await run("Regression: caffeinate-d toggle, no duplicates, cleanup and error recovery") { try RegressionChecks.stayAwake() }
        await run("Regression: activity priorities, empty state and precise circle hit testing") { try RegressionChecks.activities() }
        await run("Regression: download checkmark, expiry, cancellation and new download") { try await RegressionChecks.downloadCompletion(root: root) }
        await run("Regression: lock-screen visibility, login/clock clearance and non-key panel") { try RegressionChecks.lockScreen() }
        await run("Regression: lock-screen Space placement, wake repair, failures and cleanup") { try RegressionChecks.lockScreenSpace() }
        await run("Regression: timer pause, resume, extend and stop across surfaces") { try RegressionChecks.timerPause() }
        await run("Audit fixes: ZIP operands, meeting domains, exact battery device, atomic credentials") { try await runAuditDataChecks() }
        await run("Converter fixes: encodings, subtitles, tables, Markdown, EPUB, TAR, SVG and damaged archives") { try await runConverterFixChecks() }
        await run("Audit fixes: recording priority, visible failures and result recovery") { try await runAuditRecordingChecks() }
        await run("Audit fixes: weather states, battery thresholds and UI locale") { try await runAuditUXChecks() }
        await run("Live test regression: stable lock surface without repeated native placement") { try await runAuditLockChecks() }
        print("RESULT: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
