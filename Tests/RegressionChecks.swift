import AppKit
import EventKit
import AVFoundation
import ImageIO
import IOKit.pwr_mgt

private struct RegressionFailure: Error { let message: String }
private func require(_ value: Bool, _ message: String) throws {
    if !value { throw RegressionFailure(message: message) }
}

@MainActor private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
        if predicate() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    throw RegressionFailure(message: "Timed out waiting for async result")
}

@MainActor private final class ForecastStub {
    var requests: [(Double, Double, CheckedContinuation<WeatherService.Forecast?, Never>)] = []
    func fetch(_ lat: Double, _ lon: Double) async -> WeatherService.Forecast? {
        await withCheckedContinuation { requests.append((lat, lon, $0)) }
    }
}

@MainActor private final class BatteryStub {
    var requests: [(String, CheckedContinuation<HeadphonesBattery?, Never>)] = []
    func fetch(_ name: String) async -> HeadphonesBattery? {
        await withCheckedContinuation { requests.append((name, $0)) }
    }
}

@MainActor enum RegressionChecks {
    static func mediaSnapshots() async throws {
        func png(_ color: NSColor) throws -> Data {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 8,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw RegressionFailure(message: "Could not create isolated artwork fixture")
            }
            for y in 0..<8 { for x in 0..<16 { bitmap.setColor(color, atX: x, y: y) } }
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw RegressionFailure(message: "Could not encode isolated artwork fixture")
            }
            return data
        }
        func pixels(_ image: NSImage) throws -> (CGImage, [CGFloat]) {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw RegressionFailure(message: "Could not inspect decoded artwork pixels")
            }
            let bitmap = NSBitmapImageRep(cgImage: cg)
            guard bitmap.bitsPerSample == 8, bitmap.samplesPerPixel == 4 else {
                throw RegressionFailure(message: "Expected a directly inspectable RGBA8 artwork bitmap")
            }
            // colorAt returns Generic/Calibrated RGB on this macOS even when
            // cgImage embeds sRGB/P3. Read sample values without a second color
            // transform; the CGImage's profile is checked separately below.
            var rgba = [Int](repeating: 0, count: 4)
            bitmap.getPixel(&rgba, atX: 0, y: 0)
            try require(rgba[3] == 255, "Opaque artwork fixture unexpectedly changed alpha")
            return (cg, rgba.prefix(3).map { CGFloat($0) / 255 })
        }
        func luminance(_ rgb: [CGFloat]) -> Double {
            let linear = rgb.map { value -> Double in
                let value = Double(value)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        let red = try png(NSColor(deviceRed: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        let blue = try png(NSColor(deviceRed: 0.1, green: 0.2, blue: 0.8, alpha: 1))
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3),
              let p3Context = CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8,
                bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let p3Fill = CGColor(colorSpace: p3, components: [0.65, 0.35, 0.25, 1]) else {
            throw RegressionFailure(message: "Could not create wide-gamut fixture")
        }
        p3Context.setFillColor(p3Fill)
        p3Context.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        guard let p3CG = p3Context.makeImage() else { throw RegressionFailure(message: "Could not create profiled source image") }
        let p3Bitmap = NSBitmapImageRep(cgImage: p3CG)
        var sourceSamples = [Int](repeating: 0, count: 4)
        p3Bitmap.getPixel(&sourceSamples, atX: 0, y: 0)
        let rawRGB = sourceSamples.prefix(3).map { CGFloat($0) / 255 }
        guard let p3Data = p3Bitmap.representation(using: .png, properties: [:]),
              let p3Container = CGImageSourceCreateWithData(p3Data as CFData, nil),
              let p3Source = CGImageSourceCreateImageAtIndex(p3Container, 0, nil),
              p3Source.colorSpace?.name == CGColorSpace.displayP3,
              let quantizedInput = CGColor(colorSpace: p3, components: rawRGB + [1]),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let expected = quantizedInput.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components,
              let converted = MediaService.decodedArtwork(p3Data) else {
            throw RegressionFailure(message: "Profiled PNG fixture or production decoder failed")
        }
        let (convertedCG, convertedRGB) = try pixels(converted)
        let expectedRGB = Array(expected.prefix(3))
        try require(convertedCG.width == 16 && convertedCG.height == 8 && convertedCG.bitsPerComponent == 8
                    && convertedCG.colorSpace?.name == CGColorSpace.sRGB && converted.representations.count == 1,
                    "Artwork normalization lost aspect/pixels or did not produce one 8-bit sRGB representation")
        try require(zip(expectedRGB, rawRGB).contains { abs($0 - $1) > 0.01 },
                    "Wide-gamut fixture does not distinguish color conversion from retagging")
        try require(zip(convertedRGB, expectedRGB).allSatisfy { abs($0 - $1) <= 2.0 / 255.0 },
                    "Artwork was retagged instead of color-converted from Display P3 into sRGB")
        let media = MediaService(automaticallyStart: false, emptyGrace: 0.02, source: .automatic)
        defer { media.stop() }
        var track = NowPlaying()
        track.title = "YouTube track A"; track.artist = "Channel A"; track.duration = 120
        track.elapsed = 10; track.rate = 1; track.playing = true; track.pid = 1001; track.artwork = red
        media.applySnapshot(track)
        guard let first = media.artwork else { throw RegressionFailure(message: "Initial valid artwork was not decoded") }
        let (firstCG, firstRGB) = try pixels(first)
        let firstLuminance = luminance(firstRGB)
        try require(firstCG.width == 16 && firstCG.height == 8 && firstCG.bitsPerComponent == 8
                    && firstCG.colorSpace?.name == CGColorSpace.sRGB,
                    "Live ingestion did not retain the non-square source in 8-bit sRGB")
        func stablePixels(_ message: String) throws {
            guard let artwork = media.artwork else { throw RegressionFailure(message: message + ": artwork is nil") }
            let (_, rgb) = try pixels(artwork)
            try require(artwork === first && zip(rgb, firstRGB).allSatisfy { abs($0 - $1) < 0.000_001 }
                        && abs(luminance(rgb) - firstLuminance) < 0.000_001, message)
        }
        try require(media.hasTrack && media.title == track.title, "Initial media metadata was lost")

        track.elapsed = 11
        media.applySnapshot(track)
        try stablePixels("Identical artwork bytes changed image identity or luminance during a time update")

        // Observed Chrome MediaRemote pattern: title/artist/PID and artwork
        // bytes stay stable, but ContentItemIdentifier rotates as a 36-char UUID
        // every second, with sparse-art and same-art payloads in between.
        for index in 0..<16 {
            let identifier = UUID().uuidString
            let key = index < 12 ? "kMRMediaRemoteNowPlayingInfoContentItemIdentifier"
                                 : "kMRMediaRemoteNowPlayingInfoUniqueIdentifier"
            var raw: [String: Any] = [
                "kMRMediaRemoteNowPlayingInfoTitle": track.title,
                "kMRMediaRemoteNowPlayingInfoArtist": track.artist,
                "kMRMediaRemoteNowPlayingInfoDuration": 120,
                "kMRMediaRemoteNowPlayingInfoElapsedTime": 11 + index,
                "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1,
                key: identifier]
            if !index.isMultiple(of: 2) { raw["kMRMediaRemoteNowPlayingInfoArtworkData"] = red }
            var update = NowPlaying.from(mediaRemote: raw)
            try require(update.trackID == identifier && identifier.count == 36,
                        "Raw MediaRemote UUID metadata was not decoded")
            update.pid = track.pid
            if index.isMultiple(of: 4) { update.artworkUnchanged = true }
            media.applySnapshot(update)
            try stablePixels("Rotating MediaRemote UUID with sparse/same artwork changed the current image or luminance")
        }

        track.artwork = nil
        media.applySnapshot(track)
        try stablePixels("A sparse same-track update changed image identity or luminance")
        track.artworkUnchanged = true; track.playing = false; track.rate = 0
        media.applySnapshot(track)
        try require(media.artwork === first && !media.isPlaying, "Pause/unchanged-art metadata flickered the artwork")
        try stablePixels("Pause metadata changed artwork pixels/luminance")

        var progressing = track
        progressing.playing = true; progressing.rate = 1; progressing.timestamp = Date(timeIntervalSinceNow: -4)
        media.applySnapshot(progressing)
        let position = media.elapsed(at: Date())
        var sparsePause = progressing
        sparsePause.playing = false; sparsePause.rate = 0; sparsePause.elapsed = 0; sparsePause.elapsedProvided = false
        media.applySnapshot(sparsePause)
        try require(abs(media.elapsed(at: Date()) - position) < 0.5 && media.elapsed(at: Date()) >= 14.5,
                    "A sparse pause jumped back to the previous elapsed-time snapshot")
        try stablePixels("Sparse pause changed artwork pixels/luminance")

        var sparse = track
        sparse.artist = ""; sparse.pid = nil; sparse.album = "Album arrived later"
        media.applySnapshot(sparse)
        try stablePixels("Missing artist/source or late album metadata changed artwork pixels/luminance")
        var invalid = track
        invalid.artwork = Data("not an image".utf8); invalid.artworkUnchanged = false
        media.applySnapshot(invalid)
        try stablePixels("An invalid image payload changed valid same-track artwork pixels/luminance")

        media.applySnapshot(nil)
        try require(media.artwork === first && media.hasTrack, "A transient empty payload immediately blanked the player")
        media.applySnapshot(track)
        try await Task.sleep(nanoseconds: 40_000_000)
        try require(media.artwork === first && media.hasTrack, "A cancelled empty-state deadline cleared resumed metadata")
        media.applySnapshot(nil)
        try await eventually { !media.hasInfo && media.artwork == nil }
        try require(media.title.isEmpty && !media.isPlaying && media.accent == nil,
                    "Confirmed empty media retained stale text, playing state or artwork tint")
        media.applySnapshot(track)
        try require(media.artwork != nil, "The same track could not restore cached unchanged artwork after a brief stop")

        var next = track
        next.title = "YouTube track B"
        media.applySnapshot(next)
        try require(media.artwork == nil && media.accent == nil,
                    "A real track change reused the previous track's artworkUnchanged image")
        next.artwork = blue; next.artworkUnchanged = false
        media.applySnapshot(next)
        guard let second = media.artwork else { throw RegressionFailure(message: "The new track's artwork was not decoded") }
        try require(second !== first, "A new artwork payload retained the previous image")
        media.applySnapshot(next)
        try require(media.artwork === second, "Repeated new-track artwork created another NSImage")
        next.pid = 1002; next.artwork = nil; next.artworkUnchanged = true
        media.applySnapshot(next)
        try require(media.artwork == nil, "A different player with the same track text inherited old artwork")
        next.trackID = "video-one"; next.artwork = blue; next.artworkUnchanged = false
        media.applySnapshot(next)
        guard let sameTextArtwork = media.artwork else { throw RegressionFailure(message: "Artwork after a real source change did not load") }
        next.trackID = "video-two"; next.artwork = nil; next.artworkUnchanged = true
        media.applySnapshot(next)
        try require(media.artwork === sameTextArtwork,
                    "A metadata identifier change alone cleared identical track/source artwork")
        next.trackID = "video-three"; next.artwork = red; next.artworkUnchanged = false
        media.applySnapshot(next)
        guard let changedCover = media.artwork else { throw RegressionFailure(message: "A genuinely new cover payload was ignored") }
        let (_, changedRGB) = try pixels(changedCover)
        try require(changedCover !== sameTextArtwork
                    && zip(changedRGB, firstRGB).allSatisfy { abs($0 - $1) < 0.000_001 },
                    "Ignoring volatile IDs prevented a real artwork-byte update with unchanged text")
        next.artist = "Channel B"; next.artwork = nil; next.artworkUnchanged = true
        media.applySnapshot(next)
        try require(media.artwork == nil && media.accent == nil,
                    "A genuine artist change retained the previous track's image")

        var gate = MediaUpdateGate()
        guard let oldDirect = gate.beginDirectRequest(), let newDirect = gate.beginDirectRequest() else {
            throw RegressionFailure(message: "Direct metadata requests were unavailable before bridge activation")
        }
        try require(!gate.acceptDirect(oldDirect) && gate.acceptDirect(newDirect),
                    "An older direct request could replace a newer result")
        let bridgeA = UUID(), bridgeB = UUID()
        gate.beginBridge(session: bridgeA)
        try require(gate.acceptBridge(session: bridgeA, sequence: 10) && gate.bridgeActive,
                    "Current bridge payload was rejected")
        try require(!gate.acceptDirect(newDirect) && gate.beginDirectRequest() == nil,
                    "Direct metadata could overwrite the active bridge")
        try require(!gate.acceptBridge(session: bridgeA, sequence: 10)
                    && !gate.acceptBridge(session: bridgeA, sequence: 9)
                    && gate.acceptBridge(session: bridgeA, sequence: 11),
                    "Duplicate or out-of-order bridge payloads could overwrite newer state")
        gate.beginBridge(session: bridgeB)
        try require(!gate.acceptBridge(session: bridgeA, sequence: 12) && !gate.endBridge(session: bridgeA),
                    "A replaced bridge session could update or stop its successor")
        try require(gate.acceptBridge(session: bridgeB, sequence: 1) && gate.endBridge(session: bridgeB)
                    && !gate.bridgeActive, "A restarted bridge did not reset its sequence/fallback state")
        guard let fallback = gate.beginDirectRequest() else { throw RegressionFailure(message: "Direct fallback stayed blocked after bridge exit") }
        try require(gate.acceptDirect(fallback), "A valid direct fallback result was rejected after bridge exit")
        guard let pending = gate.beginDirectRequest() else { throw RegressionFailure(message: "Could not create pending fallback request") }
        gate.invalidate()
        try require(!gate.acceptDirect(pending) && !gate.acceptBridge(session: bridgeB, sequence: 2),
                    "Stopped media accepted a late direct or bridge callback")
        let stoppedTitle = media.title
        media.stop()
        media.applySnapshot(track)
        try require(media.title == stoppedTitle && media.artwork == nil,
                    "Stopped MediaService applied a late snapshot after shutdown")
    }

    static func musicSourceSelection() async throws {
        let domain = TestSettings.suite("kladovka-music-source-audit-" + UUID().uuidString)
        guard let defaults = UserDefaults(suiteName: domain), let yandexID = MusicSource.yandex.bundleID else {
            throw RegressionFailure(message: "Could not construct isolated music-source preferences")
        }
        defer { defaults.removePersistentDomain(forName: domain) }
        try require(MusicSource.saved(in: defaults) == .automatic,
                    "An existing installation without the new preference lost Automatic behavior")
        defaults.set("unsupported-future-source", forKey: Prefs.musicSource)
        try require(MusicSource.saved(in: defaults) == .automatic,
                    "An unknown saved source did not safely restore Automatic behavior")
        defaults.set(MusicSource.yandex.rawValue, forKey: Prefs.musicSource)
        try require(MusicSource.saved(in: defaults) == .yandex,
                    "The selected Yandex source was not restored from its serialized preference")

        let mainPID: pid_t = 101, browserPID: pid_t = 202, helperPID: pid_t = 303
        let resolver: (pid_t) -> String? = { pid in
            switch pid {
            case mainPID, helperPID: return yandexID
            case browserPID: return "com.google.Chrome"
            default: return nil
            }
        }
        let media = MediaService(automaticallyStart: false, emptyGrace: 0.02, source: .automatic,
                                 bundleIDForPID: resolver)
        defer { media.stop() }
        try require(media.source == .automatic && media.commandTargetBundleID == nil && media.allowsGlobalCommands,
                    "Automatic source no longer uses the system player/control route")
        var browser = NowPlaying()
        browser.title = "Browser video"; browser.artist = "Video channel"
        browser.pid = browserPID; browser.sourceBundleID = "com.google.Chrome"
        browser.playing = true; browser.rate = 1; browser.duration = 120; browser.elapsed = 12
        media.applySnapshot(browser)
        try require(media.hasTrack && media.title == browser.title,
                    "Automatic source stopped accepting browser playback")
        media.applySnapshot(nil)
        media.setSource(.yandex)
        try require(media.source == .yandex && !media.hasInfo && media.title.isEmpty
                    && media.artwork == nil && !media.isPlaying,
                    "Changing to Yandex retained a foreign track or its playback state")
        try require(media.commandTargetBundleID == yandexID && media.playerToOpenBundleID == yandexID
                    && !media.allowsGlobalCommands,
                    "Pinned source did not bind both launch and control routes exclusively to Yandex")
        media.applySnapshot(browser)
        try require(!media.hasInfo && media.title.isEmpty,
                    "Pinned Yandex accepted a browser snapshot")
        var unknown = browser
        unknown.sourceBundleID = nil; unknown.pid = nil; unknown.title = "Unidentified media"
        media.applySnapshot(unknown)
        try require(!media.hasInfo, "Pinned Yandex accepted media with no trusted source identity")

        let artwork = NSImage(size: NSSize(width: 16, height: 8), flipped: false) { rect in
            NSColor(deviceRed: 0.25, green: 0.4, blue: 0.7, alpha: 1).setFill()
            rect.fill(); return true
        }
        guard let data = artwork.tiffRepresentation else {
            throw RegressionFailure(message: "Could not create isolated selected-player artwork")
        }
        var track = NowPlaying()
        track.title = "Yandex track"; track.artist = "Music artist"
        track.sourceBundleID = yandexID; track.pid = nil
        track.playing = true; track.rate = 1; track.duration = 200; track.elapsed = 20; track.artwork = data
        media.applySnapshot(track)
        guard let first = media.artwork else { throw RegressionFailure(message: "Selected Yandex artwork was not decoded") }
        try require(media.hasTrack && media.title == track.title && media.isPlaying,
                    "A targeted Yandex snapshot without a global PID was rejected")
        try await Task.sleep(nanoseconds: 40_000_000)
        try require(media.artwork === first && media.hasTrack,
                    "The old Automatic empty-state deadline cleared the newly selected Yandex track")
        media.setSource(.yandex)
        try require(media.artwork === first && media.hasTrack,
                    "Selecting the already active source unnecessarily reset its artwork")
        media.applySnapshot(browser)
        media.applySnapshot(unknown)
        try require(media.title == track.title && media.artwork === first && media.isPlaying,
                    "A foreign or unidentified update replaced the pinned player's card")
        var conflicting = browser
        conflicting.pid = mainPID
        media.applySnapshot(conflicting)
        try require(media.title == track.title && media.artwork === first,
                    "A foreign explicit bundle identity was incorrectly rescued by a matching PID")

        var rawYandex = track
        rawYandex.sourceBundleID = nil; rawYandex.pid = mainPID; rawYandex.artwork = nil; rawYandex.artworkUnchanged = true
        media.applySnapshot(rawYandex)
        try require(media.title == track.title && media.artwork === first,
                    "A trusted Yandex PID could not provide source identity for a sparse snapshot")
        // A renderer PID is accepted only after the production resolver has
        // normalized its enclosing application, rather than by a bundle prefix.
        rawYandex.pid = helperPID; rawYandex.artwork = data
        media.applySnapshot(rawYandex)
        try require(media.hasTrack && media.title == track.title,
                    "An owning-application-normalized Yandex helper was rejected")
        media.applySnapshot(nil)
        media.applySnapshot(browser)
        try await eventually { !media.hasInfo && media.artwork == nil }
        try require(media.title.isEmpty && !media.isPlaying,
                    "Foreign playback kept a confirmed empty Yandex card alive")
        media.applySnapshot(track)
        try require(media.hasTrack && media.artwork != nil,
                    "Yandex did not resume after a confirmed empty snapshot")
        var next = track
        next.title = "Next Yandex track"
        media.applySnapshot(next)
        var trackChanges = 0
        media.onTrackChange = { trackChanges += 1 }
        media.setSource(.automatic)
        try require(media.source == .automatic && !media.hasInfo && media.artwork == nil
                    && media.commandTargetBundleID == nil && media.allowsGlobalCommands,
                    "Switching back to Automatic retained pinned state or its command restriction")
        media.applySnapshot(browser)
        try require(media.hasTrack && media.title == browser.title,
                    "Automatic source did not restore ordinary browser playback")
        try await Task.sleep(nanoseconds: 750_000_000)
        try require(trackChanges == 0,
                    "A delayed track-change callback from the previous source escaped after switching")
    }

    static func calendarPanel() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Helsinki")!
        calendar.firstWeekday = 2
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let leap = CalendarMonth(containing: date(2028, 2, 15), calendar: calendar)
        try require(leap.days.count == 42 && calendar.component(.weekday, from: leap.days[0]) == 2,
                    "month grid ignores first weekday")
        try require(leap.days.contains(date(2028, 2, 29)), "leap day missing")
        try require(calendar.component(.month, from: leap.shifted(by: -2)) == 12, "year navigation failed")
        calendar.firstWeekday = 1
        let sunday = CalendarMonth(containing: date(2028, 2, 15), calendar: calendar)
        try require(calendar.component(.weekday, from: sunday.days[0]) == 1 && sunday.weekdays.count == 7,
                    "Sunday calendar uses Monday layout")
        func event(_ id: String, _ start: Date, _ end: Date, _ allDay: Bool = false) -> CalendarEntry {
            CalendarEntry(id: id, eventID: id, title: id, start: start, end: end, allDay: allDay,
                          calendarID: "test", color: .systemBlue, link: nil)
        }
        let morning = event("morning", date(2026, 3, 29, 9), date(2026, 3, 29, 10))
        let allDay = event("all-day", date(2026, 3, 29), date(2026, 3, 30), true)
        let overnight = event("overnight", date(2026, 3, 28, 23), date(2026, 3, 29, 1))
        let ending = event("ending", date(2026, 3, 28, 23), date(2026, 3, 29))
        let found = CalendarMonth.events([morning, ending, overnight, allDay], on: date(2026, 3, 29), calendar: calendar)
        try require(found.map(\.id) == ["all-day", "overnight", "morning"], "day overlap, exclusive end or ordering failed")
        try require(!allDay.occurs(on: date(2026, 3, 30), calendar: calendar), "all-day event spills into following day")
        try require(morning.calendarURL?.host == "ekevent" && morning.calendarURL?.path.hasSuffix("/morning") == true,
                    "Calendar URL lost event identifier")
        let march = CalendarMonth(containing: date(2026, 3, 15), calendar: calendar)
        try require(Set(march.days.map { calendar.startOfDay(for: $0) }).count == 42, "DST duplicates/skips dates")
    }

    static func systemRecording() async throws {
        try require(RecordingControlMatch.isStop(label: "Stop Screen Recording", role: kAXMenuBarItemRole, enabled: true),
                    "native English stop not detected")
        try require(RecordingControlMatch.isStop(label: "Остановить запись экрана", role: kAXButtonRole, enabled: true),
                    "native Russian stop not detected")
        try require(!RecordingControlMatch.isStop(label: "Record", role: kAXButtonRole, enabled: true), "toolbar mistaken for recording")
        try require(!RecordingControlMatch.isStop(label: "Stop Screen Recording", role: kAXButtonRole, enabled: false),
                    "disabled stop mistaken for active recording")
        var allowed = true, enabled = true, active = true
        var reads = 0, stops = 0, transitions: [Bool] = []
        let monitor = SystemRecordingMonitor(observe: false, enabled: { enabled }, permission: { allowed },
                                             read: { reads += 1; return active }, stop: { stops += 1; return false })
        monitor.onChange = { transitions.append($0) }
        monitor.stopRecording()
        try require(stops == 0, "inactive recording sent Stop")
        monitor.refresh()
        try await eventually { monitor.isRecording && reads == 1 }
        let start = monitor.startedAt!
        try require(monitor.elapsed(at: start.addingTimeInterval(65)) == 65, "recording clock incorrect")
        monitor.refresh()
        try await eventually { reads == 2 }
        try require(monitor.startedAt == start && transitions == [true], "poll reset recording clock")
        monitor.stopRecording()
        try await eventually { stops == 1 && !monitor.isStopping }
        try require(monitor.isRecording && monitor.error != nil, "failed stop reported completion")
        let readsBeforeDisabled = reads
        allowed = false; monitor.refresh()
        try require(!monitor.hasPermission && !monitor.isRecording && transitions == [true, false], "permission revoke left recording active")
        allowed = true; enabled = false; active = false; monitor.refresh()
        try require(reads == readsBeforeDisabled, "disabled watcher read native UI")
        monitor.stop()
    }

    static func lockScreenSpace() throws {
        var calls: [String] = []
        var levelResult: Int32 = 0
        let api = LockScreenSpace.API(
            connection: { calls.append("connection"); return 42 },
            create: { calls.append("create:\($0)"); return 123 },
            level: { calls.append("level:\($0):\($1):\($2)"); return levelResult },
            show: { calls.append("show:\($0):\($1)") },
            adopt: { calls.append("adopt:\($0):\($1):\($2)") },
            hide: { calls.append("hide:\($0):\($1)") },
            destroy: { calls.append("destroy:\($0):\($1)") })
        let space = LockScreenSpace(api: api)
        try require(!space.present(windowNumber: -1) && calls.isEmpty, "invalid window created a Space")
        try require(space.present(windowNumber: 987), "initial lock Space presentation failed")
        try require(calls == ["connection", "create:42", "level:42:123:400", "show:42:123", "adopt:42:123:987"],
                    "lock Space must be shown above the shield before adopting the window")
        calls = []
        try require(space.present(windowNumber: 987, force: true), "wake repair failed")
        try require(calls == ["show:42:123", "adopt:42:123:987"], "wake repair did not re-show AND re-adopt")
        calls = []; space.hide(); space.hide()
        try require(calls == ["hide:42:123", "destroy:42:123"], "unlock leaked or double-destroyed a Space")
        calls = []; levelResult = 1002
        try require(!space.present(windowNumber: 987), "failed level change reported success")
        try require(calls.last == "destroy:42:123" && !calls.contains("show:42:123"), "failed setup leaked/shows a Space")
        levelResult = 0
        try require(space.present(windowNumber: 987) && space.lastError == nil, "recovery retained stale failure")
        space.hide()
        let unavailable = LockScreenSpace(api: nil)
        try require(!unavailable.isAvailable && !unavailable.present(windowNumber: 987), "unsupported API was invoked")
        unavailable.hide()
    }

    static func lockScreen() throws {
        for locked in [false, true] {
            for active in [false, true] {
                for awake in [false, true] {
                    for enabled in [false, true] {
                        for content in [false, true] {
                            let policy = LockScreenVisibility(locked: locked, sessionActive: active, displayAwake: awake,
                                                              enabled: enabled, hasContent: content)
                            if !locked || !active || !awake || !enabled || !content {
                                try require(!policy.shouldShow, "lock surface shown outside the intended session")
                            } else { try require(policy.shouldShow, "active lock surface hidden") }
                        }
                    }
                }
            }
        }
        for screen in [CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: 0, y: 0, width: 1440, height: 900),
                       CGRect(x: -1920, y: 900, width: 1920, height: 1080), CGRect(x: 0, y: 0, width: 3840, height: 2160)] {
            let layout = LockScreenLayout(screen: screen)
            for player in [false, true] {
                for timer in [false, true] {
                    for awake in [false, true] where player || timer || awake {
                        let frame = layout.frame(size: layout.size(player: player, timer: timer, awake: awake))
                        try require(screen.contains(frame), "lock cards outside screen")
                        try require(frame.minY >= screen.minY + 150, "lock cards overlap reserved login area")
                        try require(frame.maxY <= screen.maxY - 100, "lock cards overlap reserved clock area")
                    }
                }
            }
        }
        try require(!LockScreenSnapshot().hasContent && LockScreenSnapshot.demo.hasContent, "empty lock surface or demo state wrong")
        let panel = LockScreenPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 200),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.canBecomeVisibleWithoutLogin = true
        try require(panel.canBecomeVisibleWithoutLogin && !panel.canBecomeKey && !panel.canBecomeMain,
                    "lock cards can take keyboard focus from password field")
        panel.close()
    }

    static func timerPause() throws {
        let timer = FocusTimer()
        var finished = 0
        timer.onFinish = { _ in finished += 1 }
        timer.start(minutes: 5)
        timer.pause()
        let paused = timer.remaining(at: Date())
        try require(timer.isRunning && timer.isPaused && timer.endsAt == nil, "pause lost active timer")
        try require(timer.remaining(at: Date().addingTimeInterval(3600)) == paused, "paused timer continued counting")
        timer.pause()
        try require(timer.pausedRemaining == paused, "second pause changed time")
        timer.extend(by: 60)
        try require(timer.pausedRemaining == paused + 60 && timer.total == 360, "extend while paused")
        timer.resume()
        let end = timer.endsAt
        timer.resume()
        try require(!timer.isPaused && timer.endsAt == end && timer.isRunning, "resume restarted the timer")
        try require(timer.remaining(at: Date().addingTimeInterval(60)) < paused + 1, "resumed timer not counting down")
        timer.pause(); timer.stop()
        try require(!timer.isRunning && !timer.isPaused && timer.pausedRemaining == nil && finished == 0,
                    "pause/stop emitted completion or left paused state")
        timer.start(minutes: 1)
        timer.pause(); timer.extend(by: -60)
        try require(finished == 1 && !timer.isRunning, "paused timer completion did not occur exactly once")
    }

    static func activities() throws {
        for timer in [false, true] {
            for download in [false, true] {
                for awake in [false, true] {
                    let slots = ActivitySlots.select(timer: timer, download: download, awake: awake)
                    let visible = [slots.left, slots.right].compactMap { $0 }
                    try require(visible.count <= 2, "more than two activity bubbles")
                    try require(!visible.contains(.timer) || timer, "inactive timer appeared")
                    try require(!visible.contains(.download) || download, "inactive download appeared")
                    try require(!visible.contains(.awake) || awake, "inactive keep-awake appeared")
                    if timer { try require(slots.right == .timer, "timer changed side") }
                    if download { try require(visible.contains(.download), "download hidden behind keep-awake") }
                    if timer && download { try require(!visible.contains(.awake), "keep-awake displaced a task") }
                    let layout = ActivityLayout(coreSize: CGSize(width: 197, height: 32), slots: slots)
                    try require(layout.frames.count == visible.count, "empty side reserved space")
                    for frame in layout.frames {
                        try require(layout.contains(CGPoint(x: frame.midX, y: frame.midY)), "bubble cannot receive clicks")
                        try require(!layout.contains(CGPoint(x: frame.minX, y: frame.minY)), "transparent corner intercepts menu")
                    }
                    try require(!layout.contains(CGPoint(x: 197 / 2 + 4, y: 16)), "gap intercepts menu")
                }
            }
        }
        let idle = ActivitySlots.select(timer: false, download: false, awake: false)
        try require(idle.left == nil && idle.right == nil, "idle bubbles still visible")
        for size in [CGSize(width: 197, height: 24), CGSize(width: 212, height: 37)] {
            let controls = RecordingControlsLayout(coreSize: size)
            try require(controls.timerFrame.maxX < -size.width / 2 && controls.stopFrame.minX > size.width / 2,
                        "recording controls overlap the notch")
            let bubble = ActivityLayout(coreSize: size, slots: ActivitySlots.select(timer: true, download: false, awake: false))
            try require(controls.stopFrame.height == bubble.diameter, "Stop differs in size from the other circles")
            try require(controls.stopFrame.minY >= 0 && controls.stopFrame.maxY <= size.height,
                        "Stop should fit on the menu bar without expanding the notch")
            try require(controls.containsStop(CGPoint(x: controls.stopFrame.midX, y: controls.stopFrame.midY)),
                        "Stop does not receive clicks")
            try require(!controls.containsStop(CGPoint(x: controls.stopFrame.minX, y: controls.stopFrame.minY))
                        && !controls.containsStop(CGPoint(x: controls.timerFrame.midX, y: controls.timerFrame.midY))
                        && !controls.containsStop(CGPoint(x: 0, y: size.height / 2)),
                        "the timer, the notch or the transparent corner intercepts clicks")
        }
    }

    static func downloadCompletion(root: URL) async throws {
        let service = DownloadsMonitor(automaticallyStart: false, completionDuration: 0.04)
        let url = root.appendingPathComponent("download-test.zip")
        try Data([1]).write(to: url)
        let progress = Progress(totalUnitCount: 100)
        var finishes = 0
        service.onFinish = { _ in finishes += 1 }
        service.track(progress, url: url)
        try require(service.items.count == 1 && service.fraction == 0, "download did not start")
        progress.completedUnitCount = 100
        service.untrack(progress, url: url)
        try require(service.items.isEmpty && service.completedURL == url && finishes == 1, "completion did not become a checkmark")
        service.untrack(progress, url: url)
        try require(finishes == 1, "duplicate completion")
        try await eventually { service.completedURL == nil }

        let cancelled = Progress(totalUnitCount: 100)
        service.track(cancelled, url: url)
        cancelled.cancel()
        service.untrack(cancelled, url: url)
        try require(service.completedURL == nil && finishes == 1, "cancelled download showed success")

        let next = Progress(totalUnitCount: 1)
        service.track(next, url: url); next.completedUnitCount = 1; service.untrack(next, url: url)
        try require(service.completedURL != nil, "second completion missing")
        let active = Progress(totalUnitCount: 100)
        service.track(active, url: url)
        try require(service.completedURL == nil && !service.items.isEmpty, "new download kept the old checkmark")
        service.stop()
        try require(service.completedURL == nil && service.items.isEmpty, "disabled monitor left bubbles visible")
    }

    static func stayAwake() throws {
        let suite = TestSettings.suite("Kladovka.StayAwakeAudit." + UUID().uuidString)
        let startupDefaults = UserDefaults(suiteName: suite)!
        defer { startupDefaults.removePersistentDomain(forName: suite) }
        var created = 0
        var released: [IOPMAssertionID] = []
        var service: StayAwakeService? = StayAwakeService(create: {
            created += 1
            return (kIOReturnSuccess, IOPMAssertionID(created))
        }, release: { released.append($0) })
        service?.applyStartupPreference(startupDefaults)
        try require(service?.isActive == false && created == 0, "keep-awake enabled without the startup preference")
        startupDefaults.set(true, forKey: Prefs.stayAwakeAtLaunch)
        service?.applyStartupPreference(startupDefaults)
        service?.applyStartupPreference(startupDefaults)
        service?.start()
        try require(service?.isActive == true && created == 1, "startup preference must acquire exactly one display assertion")
        service?.toggle()
        service?.stop()
        try require(service?.isActive == false && released == [1], "toggle did not release exactly once")
        service?.toggle()
        service = nil
        try require(released == [1, 2], "deinit left a display assertion alive")

        var fail = true
        let recovery = StayAwakeService(create: {
            fail ? (kIOReturnError, 0) : (kIOReturnSuccess, 42)
        }, release: { released.append($0) })
        recovery.start()
        try require(!recovery.isActive && recovery.error != nil, "failed assertion was shown as active")
        fail = false
        recovery.toggle()
        try require(recovery.isActive && recovery.error == nil, "retry did not recover")
        recovery.stop()
        try require(released == [1, 2, 42], "released an invalid assertion")
    }

    static func videoTrim(root: URL) async throws {
        for (ext, type) in [("mov", AVFileType.mov), ("mp4", AVFileType.mp4)] {
            let source = root.appendingPathComponent("trim-input.\(ext)")
            try await makeTrimFixture(source, type: type)
            let sourceData = try Data(contentsOf: source)
            let selected = Catalog.wheelActions(for: [source], mode: .tools)
            try require(selected.first?.id == VideoTrim.actionID && selected.count <= 6, "Trim is directly available on the tool wheel")
            try require(Catalog.quick(.video, count: 1, urls: [source], blocked: []).first?.id == VideoTrim.actionID,
                        "A single video offers trim in the notch drop zones")
            try require(selected.contains { $0.id == VideoTrim.frameActionID }, "The tool wheel offers frame selection")
            try require(!Catalog.wheelActions(for: [source, source], mode: .tools).contains { $0.id == VideoTrim.actionID },
                        "Trim only accepts one clip")
            let sourceDuration = try await VideoTrim.duration(of: AVURLAsset(url: source))
            var range = VideoTrim.Range(start: 0, end: sourceDuration)
            range.move(.start, to: 10, duration: sourceDuration)
            try require(range.isValid(for: sourceDuration) && range.length >= 0.099, "dragging cannot cross the other handle")
            range = VideoTrim.Range(start: 0.25, end: 0.75)
            let saved = try await Converter.perform(VideoTrim.actionID, source, videoEdit: .trim(range)) { _ in }
            let savedDuration = try await VideoTrim.duration(of: AVURLAsset(url: saved))
            let preserved = try Data(contentsOf: source)
            try require(saved.pathExtension == ext && saved != source && preserved == sourceData, "trim preserves both source and container")
            try require(abs(savedDuration - range.length) < 0.09, "export matches selected range within one frame")

            let asset = AVURLAsset(url: source)
            let firstFrame = try await VideoTrim.frame(of: asset, at: 0.25)
            let lastFrame = try await VideoTrim.frame(of: asset, at: 0.75)
            let early = try await Converter.perform(VideoTrim.frameActionID, source, videoEdit: .frame(firstFrame.time.seconds)) { _ in }
            let late = try await Converter.perform(VideoTrim.frameActionID, source, videoEdit: .frame(lastFrame.time.seconds)) { _ in }
            let earlyImage = try Data(contentsOf: early), lateImage = try Data(contentsOf: late)
            try require(early.pathExtension == "png" && late.pathExtension == "png" && earlyImage != lateImage,
                        "choosing different times exports different PNG frames")

            let before = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
            let service = ConverterService()
            let drop = NSPoint(x: 90, y: 120)
            var openedTools: [VideoTrim.Tool] = []
            var job: ConversionJob?
            service.onChooseVideoEdit = { tool, url, point in
                if url == source, point == drop { openedTools.append(tool) }
            }
            service.onAnchoredJob = { pending, _ in job = pending; pending.stop() }
            service.run(VideoTrim.action, [source], at: drop)
            service.run(VideoTrim.frameAction, [source], at: drop)
            try require(openedTools == [.trim, .frame] && service.running == 0,
                        "wheel routes the source and drop point to both editors before exporting")
            service.run(VideoTrim.action, [source], videoEdit: .trim(range), at: drop)
            try await eventually { job?.result != nil }
            try require(job?.result?.stopped == true && job?.result?.files.isEmpty == true && service.running == 0,
                        "cancelled trim job exported a file or stayed pending")
            let after = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
            try require(before == after, "cancelled trim must leave no temporary output")
        }
    }

    private static func makeTrimFixture(_ url: URL, type: AVFileType) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        try require(writer.startWriting(), "couldn't start video fixture writer")
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<12 {
            for _ in 0..<100 where !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            guard let pool = adaptor.pixelBufferPool, input.isReadyForMoreMediaData else {
                writer.cancelWriting()
                throw RegressionFailure(message: "fixture did not become writable")
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw RegressionFailure(message: "couldn't create fixture frame") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let start = CVPixelBufferGetBaseAddress(buffer) { memset(start, Int32(frame * 18), CVPixelBufferGetDataSize(buffer)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try require(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 12)), "couldn't write fixture frame")
        }
        input.markAsFinished()
        await writer.finishWriting()
        try require(writer.status == .completed, "fixture writer did not finish")
    }

    static func conversionProgress(root: URL) async throws {
        let urls = [root.appendingPathComponent("a.mp4"), root.appendingPathComponent("b.mp4")]
        let job = ConversionJob(action: VideoTrim.action, files: urls, canCancelCurrent: true, canStopAfterCurrent: true)
        job.update(fileIndex: 0, fraction: 0.8)
        job.update(fileIndex: 0, fraction: 0.3)
        try require(job.fraction == 0.4, "progress went backwards")
        job.completeFile()
        job.update(fileIndex: 0, fraction: 0.5)
        try require(job.processed == 1 && job.fraction == 0.5, "late update changed the next file's progress")
        var cancellations = 0
        job.cancelCurrent = { cancellations += 1 }
        job.stop()
        job.stop()
        try require(job.stopRequested && cancellations == 1, "stop must cancel the active worker once")
        job.finish(.init(files: [urls[0]], unchanged: 0, failed: 0, firstError: nil, stopped: true, note: nil))
        try require(job.result?.files == [urls[0]], "stopping must keep completed outputs")

        let child = Task.detached { try await Shell.runCancellable("/bin/sleep", ["3"]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let requested = Date()
        child.cancel()
        do { _ = try await child.value; throw RegressionFailure(message: "cancelled subprocess reported success") }
        catch is CancellationError {}
        try require(Date().timeIntervalSince(requested) < 1.5, "cancellation did not stop the subprocess")
    }

    static func headphoneAnimation(root: URL) async throws {
        let fallback = root.appendingPathComponent("Banner-PID-8206-mov/Banner-PID-8206-Loop.mov")
        try FileManager.default.createDirectory(at: fallback.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: fallback)
        try require(HeadphonesAnimation.movie(for: HeadphonesBattery(name: "AirPods Pro"), resources: root) == fallback,
                    "older macOS animation fallback missing")
        try require(HeadphonesAnimation.movie(for: HeadphonesBattery(name: "Unknown"), resources: root) == nil,
                    "generic headphones got an unrelated animation")
        try require(HeadphonesAnimation.movie(for: HeadphonesBattery(name: "Custom Name", productID: 8206), resources: root) == fallback,
                    "Bluetooth product ID ignored")
        guard let actual = HeadphonesAnimation.movie(for: HeadphonesBattery(name: "AirPods Pro")) else {
            print("SKIP: system AirPods animation absent on this macOS; fallback lookup tested")
            return
        }
        let asset = AVURLAsset(url: actual)
        let duration = try await asset.load(.duration).seconds
        try require(duration > 0 && duration.isFinite, "system animation is not playable")
        let view = HeadphonesMovieView(frame: CGRect(x: 0, y: 0, width: 42, height: 42))
        defer { view.stop() }
        view.configure(url: actual, playing: true, onReady: { _ in })
        for _ in 0..<100 {
            if view.playbackTime > 0.1 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try require(view.playbackTime > 0.1, "animation player never advanced")
        view.configure(url: actual, playing: false, onReady: { _ in })
        let paused = view.playbackTime
        try await Task.sleep(nanoseconds: 100_000_000)
        try require(abs(view.playbackTime - paused) < 0.05, "Reduce Motion pause ignored")
        view.stop()
        try require(!view.isPlaying && view.playbackTime == 0, "hidden card kept its player alive")
    }

    static func headphonesBatteryRefresh() async throws {
        let stub = BatteryStub()
        let monitor = HeadphonesMonitor(observeOutput: false, enabled: { true }, batteryRetryDelays: [0, 0, 0],
                                        batteryReader: { await stub.fetch($0) })
        var connections: [HeadphonesBattery] = [], updates: [HeadphonesBattery] = []
        var resumed = Set<Int>()
        monitor.onConnect = { connections.append($0) }
        monitor.onBatteryUpdate = { updates.append($0) }
        defer {
            monitor.connectionChanged(device: 99, name: nil)
            for i in stub.requests.indices where !resumed.contains(i) { stub.requests[i].1.resume(returning: nil) }
        }
        monitor.connectionChanged(device: 1, name: "AirPods Pro")
        try require(connections.count == 1 && connections[0].minLevel == nil, "card waits for battery")
        try await eventually { stub.requests.count == 1 }
        stub.requests[0].1.resume(returning: nil); resumed.insert(0)
        try await eventually { stub.requests.count == 2 }
        try require(updates.isEmpty, "missing battery published fabricated levels")
        stub.requests[1].1.resume(returning: HeadphonesBattery(name: "AirPods Pro", left: 81, right: 80)); resumed.insert(1)
        try await eventually { updates.count == 1 && stub.requests.count == 3 }
        try require(updates[0].minLevel == 80 && updates[0].caseLevel == nil, "earbuds wait for case battery")
        stub.requests[2].1.resume(returning: HeadphonesBattery(name: "AirPods Pro", caseLevel: 62, productID: 8212)); resumed.insert(2)
        try await eventually { updates.count == 2 }
        try require(updates[1].left == 81 && updates[1].right == 80 && updates[1].caseLevel == 62,
                    "late case response erased earbud charge")
        try require(stub.requests.count == 3, "complete battery kept polling")
        let sample = updates[1]
        try require(sample.merging(HeadphonesBattery(name: "Other", caseLevel: 20)) == sample, "mixed different headphones")
        try require(sample.merging(HeadphonesBattery(name: sample.name, left: -1, caseLevel: 101)) == sample,
                    "invalid update replaced known charge")
        try require(sample.merging(HeadphonesBattery(name: sample.name, caseLevel: 0)).caseLevel == 0,
                    "empty case charge treated as missing")
        try require(!HeadphonesBattery(name: "AirPods Max").expectsCase, "AirPods Max waits for a charging case")
        try require(HeadphonesBattery(name: "Custom name", productID: 8212).expectsCase, "renamed AirPods lost case updates")

        let slowStub = BatteryStub()
        let cancelled = HeadphonesMonitor(observeOutput: false, enabled: { true }, batteryRetryDelays: [0],
                                          batteryReader: { await slowStub.fetch($0) })
        var staleUpdates = 0
        cancelled.onBatteryUpdate = { _ in staleUpdates += 1 }
        cancelled.connectionChanged(device: 5, name: "AirPods Pro")
        try await eventually { slowStub.requests.count == 1 }
        cancelled.connectionChanged(device: 6, name: nil)
        slowStub.requests[0].1.resume(returning: HeadphonesBattery(name: "AirPods Pro", left: 90))
        // Let the cancelled read return before checking that it did not schedule a retry.
        for _ in 0..<5 { await Task.yield() }
        try require(staleUpdates == 0 && slowStub.requests.count == 1, "disconnected device continued retrying")
    }

    static func headphones() async throws {
        let stub = BatteryStub()
        var enabled = true
        let monitor = HeadphonesMonitor(observeOutput: false, enabled: { enabled }, batteryRetryDelays: [],
                                        batteryReader: { await stub.fetch($0) })
        var connections: [HeadphonesBattery] = [], updates: [HeadphonesBattery] = []
        monitor.onConnect = { connections.append($0) }
        monitor.onBatteryUpdate = { updates.append($0) }
        var resumed = Set<Int>()
        defer {
            for i in stub.requests.indices where !resumed.contains(i) { stub.requests[i].1.resume(returning: nil) }
        }
        monitor.connectionChanged(device: 1, name: "AirPods Pro")
        try require(connections.count == 1 && connections[0].minLevel == nil, "connection must appear before battery read")
        try await eventually { stub.requests.count == 1 }
        monitor.connectionChanged(device: 2, name: nil)
        monitor.connectionChanged(device: 3, name: "AirPods Max")
        try await eventually { stub.requests.count == 2 }
        stub.requests[0].1.resume(returning: HeadphonesBattery(name: "AirPods Pro", single: 80)); resumed.insert(0)
        stub.requests[1].1.resume(returning: HeadphonesBattery(name: "AirPods Max", single: 70)); resumed.insert(1)
        try await eventually { updates.count == 1 }
        try require(updates[0].name == "AirPods Max", "disconnected device published late battery")
        monitor.connectionChanged(device: 3, name: "AirPods Max")
        try require(connections.count == 2, "duplicate connection notification")
        enabled = false
        monitor.connectionChanged(device: 4, name: "Test")
        try require(connections.count == 2, "disabled notifications still appear")

        let json: [String: Any] = ["SPBluetoothDataType": [["device_connected": [["User AirPods Pro": [
            "device_batteryLevelLeft": "81%", "device_batteryLevelRight": 80,
            "device_batteryLevelCase": "62%", "device_productID": "0x2014"]]]]]]
        let data = try JSONSerialization.data(withJSONObject: json)
        let battery = HeadphonesMonitor.parseBattery(data, for: "AirPods Pro")
        try require(battery?.name == "AirPods Pro" && battery?.minLevel == 80 && battery?.caseLevel == 62, "battery decode and stable device name")
        try require(battery?.symbol == "airpodspro", "wrong AirPods Pro icon")
        try require(battery?.productID == 8212, "Bluetooth product ID was not decoded")
        try require(HeadphonesBattery(name: "Studio Pro", single: 110).minLevel == nil, "invalid percentage shown")
        try require(HeadphonesBattery(name: "Studio Pro").symbol == "headphones", "generic Pro device uses AirPods icon")
    }

    static func reminders() async throws {
        var status: EKAuthorizationStatus = .denied
        var requests = 0
        var completion: ((Bool) -> Void)?
        let service = RemindersService(authorizationStatus: { status }, isEnabled: { true }, requestPermission: {
            requests += 1; completion = $0
        })
        service.start()
        try require(requests == 0, "denied permission must not prompt again")
        status = .restricted
        service.start()
        try require(requests == 0, "restricted permission must not prompt")
        status = .notDetermined
        service.start(); service.start()
        try require(requests == 1, "only one pending permission request")
        completion?(false)
        for _ in 0..<20 { await Task.yield() }
        try require(requests == 1, "denial callback must not request recursively")
        service.stop()
    }

    static func weather() async throws {
        let suite = TestSettings.suite("KladovkaWeatherRegression-" + UUID().uuidString)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stub = ForecastStub()
        let service = WeatherService(defaults: defaults, automaticallyStart: false,
                                     fetchForecast: { await stub.fetch($0, $1) })
        var resumed = Set<Int>()
        defer {
            service.stop()
            for i in stub.requests.indices where !resumed.contains(i) { stub.requests[i].2.resume(returning: nil) }
        }
        service.pick(GeoResult(city: "A", title: "A", lat: 10, lon: 20))
        try await eventually { stub.requests.count == 1 }
        service.pick(GeoResult(city: "B", title: "B", lat: 30, lon: 40))
        try await eventually { stub.requests.count == 2 }
        stub.requests[1].2.resume(returning: (12, "0", nil, 8, 14, true)); resumed.insert(1)
        try await eventually { service.temp == 12 }
        stub.requests[0].2.resume(returning: (-20, "71", 2, -25, -18, nil)); resumed.insert(0)
        for _ in 0..<20 { await Task.yield() }
        try require(service.city == "B" && service.temp == 12, "late A response replaced B weather")
        service.pick(GeoResult(city: "Zero", title: "Zero", lat: 0, lon: 0))
        try require(service.temp == nil, "changing city must clear old temperature")
        try await eventually { stub.requests.count == 3 }
        try require(stub.requests[2].0 == 0 && stub.requests[2].1 == 0, "zero coordinates are valid")
        service.stop()
        stub.requests[2].2.resume(returning: (30, "0", nil, 25, 35, true)); resumed.insert(2)
        for _ in 0..<20 { await Task.yield() }
        try require(service.temp == nil && !service.loading, "stopped request must not repopulate weather")
    }

    static func calendar() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let current = Meeting(id: "current", title: "Current", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(3600))
        let next = Meeting(id: "next", title: "Next", start: now.addingTimeInterval(240), end: now.addingTimeInterval(2400))
        let later = Meeting(id: "later", title: "Later", start: now.addingTimeInterval(600), end: now.addingTimeInterval(3000))
        try require(CalendarService.dueNotifications(in: [current, later, next], at: now, notified: []).map(\.id) == ["next"],
                    "ongoing meeting blocked the next notification")
        try require(CalendarService.dueNotifications(in: [current, next], at: now, notified: ["next"]).isEmpty,
                    "already notified meeting repeated")
        func featured(_ minutes: Double) -> String? {
            CalendarService.featured(in: [current, later, call], at: now.addingTimeInterval(minutes * 60))?.id
        }
        // Блок идёт с −10 до 60 мин, «later» — с 10 до 50, созвон — с 90 до 100.
        let call = Meeting(id: "call", title: "Call", start: now.addingTimeInterval(5400), end: now.addingTimeInterval(6000))
        try require([-1, 0, 20, 55, 70, 81, 95, 101].map(featured) == ["current", "later", "later", "current", "call", "call", "call", nil],
                    "wrong meeting on Home")
    }

    static func cleanup(root: URL) throws {
        let a = root.appendingPathComponent("clean-a"), b = root.appendingPathComponent("clean-b")
        try Data(repeating: 1, count: 10000).write(to: a)
        try Data(repeating: 2, count: 20000).write(to: b)
        let aSize = Cleanup.size(of: a), bSize = Cleanup.size(of: b)
        let outcome = Cleanup.moveToTrash([a, b], running: { [] }, move: {
            if $0 == b { throw RegressionFailure(message: "simulated access denial") }
        })
        try require(outcome.moved.keys.contains(a) && outcome.failed == [b], "wrong per-file move results")
        let item = CleanItem(id: "group", title: "Group", detail: "", size: aSize + bSize,
                             urls: [a, b], inUse: false, defaultOn: false)
        let cleaner = Cleaner(items: [item], trash: 100)
        cleaner.selected = ["group"]
        cleaner.apply(outcome)
        try require(cleaner.items.count == 1 && cleaner.items[0].urls == [b], "failed file disappeared")
        try require(cleaner.chosenSize == bSize && cleaner.trash == 100 + aSize, "failed size counted as moved")
        let retry = Cleanup.moveToTrash([b], running: { [] }, move: { _ in })
        cleaner.apply(retry)
        try require(cleaner.items.isEmpty && cleaner.selected.isEmpty && cleaner.trash == 100 + aSize + bSize, "retry results")

        let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.example.running")
        var attempted = false
        let blocked = Cleanup.moveToTrash([cache], running: { [("com.example.running", "Test")] }, move: { _ in attempted = true })
        try require(!attempted && blocked.failed == [cache], "cache of newly running app was moved")
    }

    static func shelf(root: URL) throws {
        let suite = TestSettings.suite("Kladovka.ShelfRegression." + UUID().uuidString)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = root.appendingPathComponent("drag-a"), b = root.appendingPathComponent("drag-b"), c = root.appendingPathComponent("drag-c")
        for u in [a, b, c] { try Data([1]).write(to: u) }
        let shelf = ShelfStore(defaults: defaults)
        shelf.add([a, b, c]); shelf.toggleSelection(a); shelf.toggleSelection(b)
        var completions = 0
        shelf.onDragEnded = { completions += 1 }
        let group = shelf.dragURLs(a)
        shelf.dragBegan(); shelf.dragEnded(group, operation: [])
        try require(shelf.items == [a, b, c] && shelf.selection == [a, b], "cancelled group removed")
        shelf.dragBegan(); shelf.dragEnded(group, operation: .copy)
        try require(shelf.items == [c] && shelf.selection.isEmpty && completions == 2, "successful group not removed together")
    }

    static func wheel() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kladovka-wheel-regression-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await WheelRegressionChecks.run(root: scratch)
    }

    static func memoryBreakdown() throws {
        let gb: UInt64 = 1024 * 1024 * 1024
        // RSS deliberately exceeds used physical RAM: shared pages must not change the RAM breakdown.
        var snapshot = SystemSnapshot(cpu: 0, cores: 10, memTotal: 32 * gb, memUsed: 21 * gb,
                                      memWired: 3 * gb, memCompressed: 4 * gb,
                                      diskTotal: 0, diskFree: 0, temps: Temperatures(), battery: nil,
                                      apps: [AppUsage(name: "Visible", cpu: 0, mem: 5 * gb, processes: [])], appsMem: 40 * gb)
        try require(snapshot.memApps == 14 * gb, "incorrect app RAM")
        try require(snapshot.memApps + snapshot.memWired + snapshot.memCompressed == snapshot.memUsed,
                    "RAM categories do not reconcile")
        try require(snapshot.memAvailable == 11 * gb, "incorrect remaining RAM")
        try require(snapshot.unlistedProcessMemory == 35 * gb, "hidden process RSS missing")
        snapshot.appsMem = 0
        try require(snapshot.memApps == 14 * gb && snapshot.unlistedProcessMemory == 0, "RSS leaked into physical RAM")
        snapshot.memUsed = 0
        try require(snapshot.memApps == 0 && snapshot.memAvailable == snapshot.memTotal, "underflow on empty reading")
    }
}
