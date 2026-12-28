import AppKit
import SwiftUI
import PDFKit
import ImageIO
import UniformTypeIdentifiers

struct WheelCheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class WheelCheckReporter {
    private(set) var passed = 0
    let report: (String) -> Void
    init(report: @escaping (String) -> Void = { _ in }) { self.report = report }
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw WheelCheckFailure(message: message) }
        passed += 1
        report(message)
    }
}

struct WheelFixtureSet {
    let image: URL
    let pdf: URL
    let subtitle: URL
    let text: URL
    let binary: URL
    let folder: URL

    @MainActor static func make(in root: URL) throws -> Self {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let image = root.appendingPathComponent("photo.png")
        guard let context = CGContext(data: nil, width: 180, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw WheelCheckFailure(message: "Cannot create the wheel image fixture")
        }
        context.setFillColor(NSColor.systemIndigo.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 180, height: 120))
        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(image as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw WheelCheckFailure(message: "Cannot create the wheel PNG fixture")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { throw WheelCheckFailure(message: "Cannot write PNG fixture") }
        let pdf = root.appendingPathComponent("scan.pdf")
        let document = PDFDocument()
        guard let page = PDFPage(image: NSImage(cgImage: cgImage, size: NSSize(width: 180, height: 120))) else {
            throw WheelCheckFailure(message: "Cannot create the wheel PDF fixture")
        }
        document.insert(page, at: 0)
        guard document.write(to: pdf) else { throw WheelCheckFailure(message: "Cannot write PDF fixture") }
        let subtitle = root.appendingPathComponent("caption.srt")
        try Data("1\n00:00:00,000 --> 00:00:01,000\nTest\n".utf8).write(to: subtitle)
        let text = root.appendingPathComponent("note.txt"), binary = root.appendingPathComponent("data.bin")
        try Data("Test text".utf8).write(to: text)
        try Data([1, 2, 3, 4]).write(to: binary)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Self(image: image, pdf: pdf, subtitle: subtitle, text: text, binary: binary, folder: folder)
    }
}

/// Continuations deliberately ignore cancellation: an old filesystem/inspection
/// operation may finish after a new drag starts, so the model must reject it.
actor WheelDeferredResult<Value: Sendable> {
    private var pending: [Int: CheckedContinuation<Value, Never>] = [:]
    private(set) var requests: [[URL]] = []
    private(set) var completed: Set<Int> = []
    func request(_ urls: [URL]) async -> Value {
        let index = requests.count
        requests.append(urls)
        let result = await withCheckedContinuation { pending[index] = $0 }
        completed.insert(index)
        return result
    }
    func resolve(_ index: Int, with value: Value) { pending.removeValue(forKey: index)?.resume(returning: value) }
}

@MainActor
enum WheelRegressionChecks {
    static func wait(_ condition: () async -> Bool, _ message: String) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        throw WheelCheckFailure(message: message)
    }

    static func actionPoint(_ index: Int, count: Int, in bounds: CGRect) -> CGPoint {
        let angle = Double(index) * 2 * .pi / Double(count)
        return CGPoint(x: bounds.midX + 120 * sin(angle), y: bounds.midY - 120 * cos(angle))
    }

    static func geometry(_ reporter: WheelCheckReporter) throws {
        for count in 1...WheelGeometry.maxSectors {
            let size = WheelGeometry.size(for: count)
            for origin in [CGPoint.zero, CGPoint(x: 37, y: 51)] {
                let bounds = CGRect(origin: origin, size: size)
                let model = WheelModel(describe: { _ in "" }, inspect: { _ in [] })
                model.actions = (0..<count).map { ConvertAction(id: "geometry.\($0)", title: "\($0)", symbol: "circle") }
                let receiver = WheelDropView(frame: CGRect(origin: .zero, size: size), model: model)
                receiver.bounds = bounds
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                try reporter.check(WheelGeometry.target(at: center, in: bounds, count: count) == .center,
                                   "\(count) actions: initial pointer is in the cancel area")
                for index in 0..<count {
                    let point = actionPoint(index, count: count, in: bounds)
                    let sector = WheelGeometry.sectorPath(index: index, count: count, in: bounds)
                    try reporter.check(sector.contains(point)
                                       && WheelGeometry.target(at: point, in: bounds, count: count) == .sector(index),
                                       "\(count) actions: painted action \(index) and hit test agree")
                    let native = CGPoint(x: point.x, y: bounds.minY + bounds.maxY - point.y)
                    try reporter.check(receiver.target(at: native) == .sector(index),
                                       "\(count) actions: AppKit bottom-left coordinates reach the same painted action \(index)")
                    let label = WheelGeometry.labelFrame(index: index, count: count, height: 48, in: bounds, sector: sector)
                    let padded = label.insetBy(dx: -WheelGeometry.labelInset, dy: -WheelGeometry.labelInset)
                    let fits = [padded.minX, padded.midX, padded.maxX].allSatisfy { x in
                        [padded.minY, padded.midY, padded.maxY].allSatisfy { y in sector.contains(CGPoint(x: x, y: y)) }
                    }
                    try reporter.check(label.width >= 48 && fits, "\(count) actions: label \(index) maintains room on all sides")
                }
                try reporter.check(WheelGeometry.target(at: CGPoint(x: bounds.minX - 1, y: bounds.midY), in: bounds, count: count) == .none,
                                   "\(count) actions: outside bounds rejects drop")
                try reporter.check(WheelGeometry.target(at: CGPoint(x: .nan, y: bounds.midY), in: bounds, count: count) == .none,
                                   "\(count) actions: non-finite point rejects drop")
                if count > 1 {
                    let gapAngle = .pi / Double(count)
                    let gap = CGPoint(x: bounds.midX + 120 * sin(gapAngle), y: bounds.midY - 120 * cos(gapAngle))
                    let hit = WheelGeometry.target(at: gap, in: bounds, count: count)
                    try reporter.check(hit == .sector(0) || hit == .sector(1),
                                       "\(count) actions: the thin gap belongs to an adjacent action")
                }
                try reporter.check(size == WheelGeometry.wheelSize, "\(count) actions: circular wheel size stays consistent")
                try reporter.check(WheelGeometry.target(at: CGPoint(x: bounds.midX, y: bounds.midY - 195), in: bounds, count: count) == .sector(0),
                                   "\(count) actions: a slight overshoot still selects the action")
                try reporter.check(WheelGeometry.target(at: CGPoint(x: bounds.minX + 5, y: bounds.minY + 5), in: bounds, count: count) == .none,
                                   "\(count) actions: window corners select nothing")
                try reporter.check(WheelGeometry.target(at: CGPoint(x: bounds.midX, y: bounds.midY - 67), in: bounds, count: count) == .sector(0),
                                   "\(count) actions: selection starts right outside the cancel area")
                let dead = (0..<720).contains { step in
                    let angle = Double(step) * .pi / 360
                    return [66.0, 120, 176, 190].contains { radius in
                        WheelGeometry.target(at: CGPoint(x: bounds.midX + radius * cos(angle), y: bounds.midY + radius * sin(angle)),
                                             in: bounds, count: count) == .none
                    }
                }
                try reporter.check(!dead, "\(count) actions: the ring has no dead zones")
            }
        }
        let bounds = CGRect(origin: .zero, size: WheelGeometry.wheelSize)
        try reporter.check(WheelGeometry.target(at: CGPoint(x: 190, y: 70), in: bounds, count: 7) == .none,
                           "Unsupported sector count cannot create an actionable target")
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for point in [CGPoint(x: 700, y: 450), CGPoint(x: 1, y: 1), CGPoint(x: 1439, y: 899), CGPoint(x: 1, y: 899)] {
            let frame = WheelGeometry.panelFrame(around: point, in: screen)
            let radius = WheelGeometry.outerRadius
            let ring = CGRect(x: frame.midX - radius, y: frame.minY + WheelGeometry.barHeight + WheelGeometry.wheelSize.height / 2 - radius,
                              width: radius * 2, height: radius * 2)
            try reporter.check(screen.contains(ring) && frame.minY >= 0, "The ring and mode bar stay on screen near \(point)")
        }
    }

    static func catalog(_ fixtures: WheelFixtureSet, _ reporter: WheelCheckReporter) async throws {
        for urls in [[fixtures.image], [fixtures.pdf], [fixtures.subtitle], [fixtures.image, fixtures.pdf],
                     [fixtures.text, fixtures.binary], [fixtures.folder]] {
            for mode: ConvertMode in [.formats, .tools, .actions] {
                let actions = Catalog.wheelActions(for: urls, mode: mode)
                try reporter.check(actions.count <= 6 && Set(actions.map(\.id)).count == actions.count,
                                   "Wheel catalog is unique and capped at six actions")
            }
        }
        try reporter.check(!Catalog.wheelActions(for: [fixtures.image], mode: .formats).contains { $0.id == "to.png" },
                           "Existing image format is hidden")
        let single = Catalog.wheelActions(for: [fixtures.subtitle], mode: .formats)
        try reporter.check(single.count == 1 && single.first?.id == "sub.vtt", "Subtitle conversion keeps its single useful action")
        try reporter.check(Converter.canCombinePDF([fixtures.image, fixtures.pdf]), "Image + PDF can be combined")
        try reporter.check(!Converter.canCombinePDF([fixtures.text, fixtures.binary]) && !Converter.canCombinePDF([fixtures.folder]),
                           "Non-image/PDF and directory inputs cannot be combined as PDF")
        let mixed = Catalog.wheelActions(for: [fixtures.text, fixtures.binary], mode: .formats)
        try reporter.check(!mixed.contains { $0.id.hasPrefix("multi.pdf") }, "Mixed TXT + BIN no longer advertises a failing combined PDF")
        try reporter.check(!Catalog.wheelActions(for: [fixtures.folder], mode: .formats).contains { $0.id == "arc.gz" },
                           "Directory no longer advertises unsupported GZIP")
        try reporter.check(Catalog.filtered(Catalog.actions(.other, count: 1, mode: .formats), for: []).isEmpty,
                           "Empty file list has no available conversion actions")
        let full = Catalog.filtered(Catalog.actions(.image, count: 1, mode: .formats), for: [fixtures.image])
        let wheel = Catalog.wheelActions(for: [fixtures.image], mode: .formats)
        for urls in [[fixtures.image], [fixtures.pdf], [fixtures.text], [fixtures.image, fixtures.pdf]] {
            for mode in ConvertMode.allCases {
                let pages = Catalog.wheelPages(for: urls, mode: mode)
                try reporter.check(Set(pages.map(\.count)).count <= 1, "All pages have the same number of sectors")
                if pages.count > 1 {
                    try reporter.check(pages.allSatisfy { $0.last?.id == Catalog.moreID && Set($0.map(\.id)).count == $0.count },
                                       "More keeps its slot on every page")
                }
            }
        }
        let paged = Set(Catalog.wheelPages(for: [fixtures.image], mode: .formats).joined().map(\.id)).subtracting([Catalog.moreID])
        try reporter.check(paged == Set(full.map(\.id)), "Every available image format is reachable from the wheel")
        try reporter.check(Catalog.wheelActions(for: [fixtures.pdf], mode: .formats).first?.id == "pdf.compress",
                           "PDF compression is directly available on the first wheel")
        let defaults = UserDefaults.standard
        let previousArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain) }
        var arguments = previousArguments
        arguments["converterUsage"] = Dictionary(uniqueKeysWithValues: full.enumerated().map { ($0.element.id, $0.offset * 10_000) })
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        try reporter.check(Catalog.wheelActions(for: [fixtures.image], mode: .formats).map(\.id) == wheel.map(\.id),
                           "Process-local usage history cannot reorder the wheel")
        defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain)
        try reporter.check(FileDragView.sourceOperations(for: .withinApplication).contains(.copy)
                           && FileDragView.sourceOperations(for: .outsideApplication).contains(.copy),
                           "File drags allow copying to our own wheel and external destinations")
        try reporter.check(!Converter.acceptsContent(actionID: "pdf.txt", urls: [fixtures.pdf])
                           && Converter.acceptsContent(actionID: "pdf.png", urls: [fixtures.pdf]),
                           "Scanned PDF rejects text extraction but permits image conversion")
        try reporter.check(!Converter.acceptsContent(actionID: "multi.pdf", urls: [fixtures.text, fixtures.binary]),
                           "Final preflight rejects incompatible combined PDF inputs")
        let service = ConverterService()
        var composed = false, started = false
        var failure: String?
        service.onCompose = { _ in composed = true }
        service.onStart = { _, _ in started = true }
        service.onFail = { _, message in failure = message }
        let previousUsage = defaults.dictionary(forKey: "converterUsage")
        defer {
            if !NSDictionary(dictionary: previousUsage ?? [:]).isEqual(to: defaults.dictionary(forKey: "converterUsage") ?? [:]) {
                if let previousUsage { defaults.set(previousUsage, forKey: "converterUsage") }
                else { defaults.removeObject(forKey: "converterUsage") }
            }
        }
        service.run(ConvertAction(id: "multi.pdf", title: "PDF", symbol: "doc.on.doc"), [fixtures.text, fixtures.binary])
        try reporter.check(!composed && !started && failure?.contains("PDF") == true,
                           "Invalid PDF combination is rejected before opening the composer or starting work")
        try reporter.check(NSDictionary(dictionary: previousUsage ?? [:]).isEqual(to: defaults.dictionary(forKey: "converterUsage") ?? [:]),
                           "Rejected PDF combination does not update usage preferences")
        do {
            _ = try await Converter.perform("arc.gz", fixtures.folder) { _ in }
            throw WheelCheckFailure(message: "GZIP accepted a directory")
        } catch let error as ConvertError {
            try reporter.check(error.message.localizedCaseInsensitiveContains("папк") || error.message.localizedCaseInsensitiveContains("folder"),
                               "Direct directory GZIP failure explains the unsupported input")
        }
        let originalImage = try Data(contentsOf: fixtures.image), originalPDF = try Data(contentsOf: fixtures.pdf)
        let combined = try Converter.performMulti("multi.pdf.keep", [fixtures.image, fixtures.pdf])
        try reporter.check(PDFDocument(url: combined)?.pageCount == 2, "Valid image + PDF combination creates both pages")
        try reporter.check(try Data(contentsOf: fixtures.image) == originalImage && Data(contentsOf: fixtures.pdf) == originalPDF,
                           "Combining PDF preserves both original files")
    }

    static func gesture(_ reporter: WheelCheckReporter) throws {
        try reporter.check(WheelGestureState.mode(for: .shift) == .formats, "Shift selects formats")
        try reporter.check(WheelGestureState.mode(for: [.shift, .option]) == .tools, "Shift + Option selects tools")
        try reporter.check(WheelGestureState.mode(for: [.shift, .command]) == .actions && WheelGestureState.mode(for: .control) == nil,
                           "Shift + Command selects actions; Control alone is no longer used")
        let swapped = WheelShortcuts().assigning(.shift, to: .actions)
        try reporter.check(swapped.actions == .shift && swapped.formats == .shiftCommand && swapped.tools == .shiftOption
                           && swapped.mode(for: .shift) == .actions, "Assigning a used combination swaps the two modes")
        for mode in ConvertMode.allCases {
            for keys in WheelKeys.allCases {
                let value = WheelShortcuts().assigning(keys, to: mode)
                try reporter.check(value[mode] == keys && Set(ConvertMode.allCases.map { value[$0] }).count == 3
                                   && ConvertMode.allCases.allSatisfy { value.mode(for: value[$0].flags) == $0 },
                                   "Every assignment stays unique and reachable")
            }
        }
        let suite = TestSettings.suite("app.notchhub.wheel-checks." + UUID().uuidString)
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        swapped.save(store)
        try reporter.check(WheelShortcuts.load(store) == swapped, "Shortcuts survive a relaunch")
        store.set(WheelKeys.shift.rawValue, forKey: Prefs.wheelKeysTools)
        try reporter.check(WheelShortcuts.load(store) == WheelShortcuts(), "Conflicting stored shortcuts restore the defaults")

        try reporter.check(WheelDropView.operation(for: [.copy, .generic, .move]) == .copy
                           && WheelDropView.operation(for: .generic) == .generic
                           && WheelDropView.operation(for: .link) == .link
                           && WheelDropView.operation(for: [.move, .delete]) == [],
                           "The wheel accepts a drag narrowed by modifiers and never asks the source to move a file")
        try reporter.check(!FileDragView.sourceOperations(for: .withinApplication).intersection(.generic).isEmpty,
                           "A shelf drag remains acceptable while Command is held")

        var gesture = WheelGestureState()
        try reporter.check(!gesture.canPresent, "Wheel cannot open before a mouse drag begins")
        gesture.begin()
        try reporter.check(gesture.canPresent, "A new drag can present the wheel")
        gesture.cancel()
        try reporter.check(!gesture.canPresent, "Escape cancellation suppresses the current drag")
        gesture.begin()
        try reporter.check(gesture.canPresent, "A later drag can reopen after cancellation")
        gesture.end()
        try reporter.check(!gesture.canPresent, "Mouse release ends the current gesture")
    }

    static func shelfHandoff(_ reporter: WheelCheckReporter) throws {
        var routing = FileDragRouting(changeCount: 10)
        routing.mouseDown(changeCount: 11) // previous drag's file URLs remain on the pasteboard
        try reporter.check(!routing.acceptsExternalDrag(changeCount: 11, containsFiles: true, ownSourceActive: false),
                           "Local mouse-down snapshots stale pasteboard contents before the drag threshold")
        try reporter.check(routing.acceptsExternalDrag(changeCount: 11, containsFiles: true,
                                                        ownSourceActive: false, nativeEntry: true),
                           "A native file destination recognizes a repeated drag with the same pasteboard revision")
        try reporter.check(!routing.acceptsExternalDrag(changeCount: 11, containsFiles: true,
                                                         ownSourceActive: true, nativeEntry: true)
                           && !routing.acceptsExternalDrag(changeCount: 11, containsFiles: true,
                                                            ownSourceActive: false, mouseIsDown: false, nativeEntry: true),
                           "A native destination cannot reclassify a shelf drag or a released mouse")

        let source = FileDragView(frame: CGRect(x: 0, y: 0, width: 84, height: 104))
        var began = false
        source.onBegin = { began = true }
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [],
                                            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let smallMove = NSEvent.mouseEvent(with: .leftMouseDragged, location: NSPoint(x: 11, y: 11), modifierFlags: [],
                                                 timestamp: 1, windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 11, y: 11), modifierFlags: [],
                                          timestamp: 2, windowNumber: 0, context: nil, eventNumber: 3, clickCount: 1, pressure: 0) else {
            throw WheelCheckFailure(message: "Cannot create isolated source input fixtures")
        }
        // Call the isolated view's handlers; no event is posted to macOS and no
        // NSDraggingSession starts below its three-point movement threshold.
        source.mouseDown(with: down)
        defer { source.mouseUp(with: up) }
        try reporter.check(FileDragView.ownsCurrentShelfDrag, "Shelf source owns input immediately on mouse-down")
        source.mouseDragged(with: smallMove)
        try reporter.check(!began && FileDragView.ownsCurrentShelfDrag,
                           "Sub-threshold motion retains source ownership before native dragging starts")
        try reporter.check(!routing.acceptsExternalDrag(changeCount: 12, containsFiles: true,
                                                        ownSourceActive: FileDragView.ownsCurrentShelfDrag),
                           "A shelf gesture cannot be reclassified as external when its pasteboard changes")
        try reporter.check(!FileDragRouting.showsExternalDropZones(incomingFiles: true, ownSourceActive: true),
                           "Stale incoming files cannot replace an active shelf source with drop zones")
        source.mouseUp(with: up)
        try reporter.check(!FileDragView.ownsCurrentShelfDrag, "Mouse-up releases a shelf press that never became a drag")
        try reporter.check(!routing.acceptsExternalDrag(changeCount: 12, containsFiles: true, ownSourceActive: false, mouseIsDown: false),
                           "Queued drag motion cannot reopen drop zones after native mouse release")
        routing.mouseDown(changeCount: 12)
        try reporter.check(routing.acceptsExternalDrag(changeCount: 13, containsFiles: true, ownSourceActive: false)
                           && FileDragRouting.showsExternalDropZones(incomingFiles: true, ownSourceActive: false),
                           "A later real external file drag still opens drop zones")
        var session = ExternalDragSession()
        let old = session.begin()
        let current = session.begin()
        try reporter.check(!session.clear(expected: old) && session.id == current,
                           "Delayed cleanup from an older external drag cannot clear a new drag")
        session.clear() // shelf source takes ownership and discards external state
        try reporter.check(!session.clear(expected: current) && session.id == nil,
                           "Delayed external cleanup cannot act after a shelf source takes ownership")
    }

    static func settledModel(_ urls: [URL], mode: ConvertMode = .formats,
                             blocked: Set<String> = []) async throws -> WheelModel {
        let model = WheelModel(describe: { _ in "Fixture metadata" }, inspect: { _ in blocked })
        model.load(urls, mode: mode)
        try await wait({ model.info == "Fixture metadata" && !model.isValidating }, "Wheel fixture metadata did not settle")
        return model
    }

    static func stableInspection(_ fixtures: WheelFixtureSet, _ reporter: WheelCheckReporter) async throws {
        let descriptions = WheelDeferredResult<String>()
        let inspections = WheelDeferredResult<Set<String>>()
        let model = WheelModel(describe: { await descriptions.request($0) }, inspect: { await inspections.request($0) })
        model.load([fixtures.pdf], mode: .formats)
        try await wait({
            let described = await descriptions.requests.count
            let inspected = await inspections.requests.count
            return described == 1 && inspected == 1
        }, "Inspection loaders did not start independently")
        let initialIDs = model.actions.map(\.id)
        guard let index = model.actions.firstIndex(where: { $0.id == "pdf.txt" }) else {
            throw WheelCheckFailure(message: "PDF text slot missing before validation")
        }
        let txt = model.actions[index]
        let bounds = CGRect(origin: .zero, size: WheelGeometry.size(for: model.actions.count))
        let point = actionPoint(index, count: model.actions.count, in: bounds)
        model.updateHover(.center)
        model.updateHover(.sector(index))
        try reporter.check(model.isValidating && !model.isEnabled(txt), "Content-sensitive PDF slot is disabled while inspection is pending")
        try reporter.check(model.consumeDrop(.sector(index), urls: [fixtures.pdf]) == nil,
                           "Pending PDF content validation cannot execute an action")
        await descriptions.resolve(0, with: "8 KB")
        await inspections.resolve(0, with: ["pdf.txt", "pdf.docx", "pdf.rtf", "pdf.html"])
        try await wait({ !model.isValidating && model.info == "8 KB" }, "PDF inspection did not finish")
        try reporter.check(model.actions.map(\.id) == initialIDs, "Inspection never removes or reorders visible sectors")
        try reporter.check(WheelGeometry.target(at: point, in: bounds, count: model.actions.count) == .sector(index)
                           && model.actions[index].id == "pdf.txt", "The same pointer position remains TXT rather than changing to JPG")
        try reporter.check(!model.isEnabled(model.actions[index]) && !(model.unavailableReason(model.actions[index]) ?? "").isEmpty,
                           "Unsupported text slot remains in place with a visible reason")
        model.updateHover(.center)
        try reporter.check(model.consumeDrop(.sector(index), urls: [fixtures.pdf]) == nil, "A blocked slot cannot be delivered after inspection")
        model.setMode(.tools)
        try reporter.check(!model.isArmed, "Changing wheel mode requires arming again")
        model.updateHover(.center)
        model.setMode(.formats)
        try reporter.check(model.actions.map(\.id) == initialIDs && !model.isArmed,
                           "Returning to a mode restores its original positions and requires rearming")
        model.cancel()
    }

    static func generations(_ fixtures: WheelFixtureSet, _ reporter: WheelCheckReporter) async throws {
        for sameURL in [false, true] {
            let descriptions = WheelDeferredResult<String>()
            let inspections = WheelDeferredResult<Set<String>>()
            let model = WheelModel(describe: { await descriptions.request($0) }, inspect: { await inspections.request($0) })
            model.load([fixtures.pdf], mode: .formats)
            try await wait({
                let a = await descriptions.requests.count, b = await inspections.requests.count
                return a == 1 && b == 1
            }, "First metadata generation did not start")
            let oldID = model.sessionID
            let currentURLs = sameURL ? [fixtures.pdf] : [fixtures.image]
            model.load(currentURLs, mode: .formats)
            try await wait({
                let a = await descriptions.requests.count, b = await inspections.requests.count
                return a == 2 && b == 2
            }, "Second metadata generation did not start")
            try reporter.check(model.sessionID != oldID, "Reload creates a new generation even when URLs are identical")
            await descriptions.resolve(1, with: "Current file size")
            await inspections.resolve(1, with: [])
            try await wait({ model.info == "Current file size" && !model.isValidating }, "Current metadata did not settle")
            await descriptions.resolve(0, with: "Stale folder size")
            await inspections.resolve(0, with: ["pdf.txt", "to.jpg"])
            try await wait({
                let a = await descriptions.completed.contains(0), b = await inspections.completed.contains(0)
                return a && b
            }, "Older metadata did not finish its controlled loader")
            await Task.yield()
            try reporter.check(model.urls == currentURLs && model.info == "Current file size" && model.blocked.isEmpty,
                               sameURL ? "Older metadata cannot overwrite a repeated same-file session" : "Older file metadata cannot overwrite the current file")
            model.cancel()
        }
        let descriptions = WheelDeferredResult<String>()
        let inspections = WheelDeferredResult<Set<String>>()
        let model = WheelModel(describe: { await descriptions.request($0) }, inspect: { await inspections.request($0) })
        model.load([fixtures.pdf], mode: .formats)
        try await wait({
            let a = await descriptions.requests.count, b = await inspections.requests.count
            return a == 1 && b == 1
        }, "Cancellation fixture did not start")
        model.cancel()
        await descriptions.resolve(0, with: "Late cancelled size")
        await inspections.resolve(0, with: ["pdf.txt"])
        try await wait({
            let a = await descriptions.completed.contains(0), b = await inspections.completed.contains(0)
            return a && b
        }, "Cancelled metadata did not finish its controlled loader")
        await Task.yield()
        try reporter.check(!model.isActive && !model.isValidating && model.sessionID == nil
                           && model.urls.isEmpty && model.actions.isEmpty && model.info.isEmpty && model.blocked.isEmpty,
                           "Cancelled asynchronous work cannot revive the wheel or its metadata")
    }

    static func deliveries(_ fixtures: WheelFixtureSet, _ reporter: WheelCheckReporter) async throws {
        let empty = WheelModel(describe: { _ in "Unused" }, inspect: { _ in [] })
        empty.load([], mode: .formats)
        try reporter.check(!empty.isActive && empty.urls.isEmpty && empty.actions.isEmpty,
                           "An empty drag cannot activate the wheel")
        empty.load([URL(string: "https://example.invalid/photo.png")!], mode: .formats)
        try reporter.check(!empty.isActive, "Non-file input cannot activate the wheel")
        let deduplicated = WheelModel(describe: { _ in "Fixture metadata" }, inspect: { _ in [] })
        deduplicated.load([fixtures.image, fixtures.image], mode: .formats)
        try await wait({ !deduplicated.isValidating }, "Deduplicated file fixture did not settle")
        try reporter.check(deduplicated.urls == [fixtures.image], "Repeated selected URLs are processed only once")
        deduplicated.cancel()
        let unarmed = try await settledModel([fixtures.image])
        guard let jpgIndex = unarmed.actions.firstIndex(where: { $0.id == "to.jpg" }) else {
            throw WheelCheckFailure(message: "JPEG action missing from PNG wheel")
        }
        try reporter.check(!unarmed.isArmed && unarmed.consumeDrop(.sector(jpgIndex), urls: [fixtures.image]) == nil,
                           "An action cannot execute before the pointer moves deliberately")
        unarmed.updateHover(.sector(jpgIndex), at: CGPoint(x: 10, y: 10))
        unarmed.updateHover(.sector(jpgIndex), at: CGPoint(x: 13, y: 10))
        try reporter.check(!unarmed.isArmed, "A trembling pointer beside a screen edge does not select")
        unarmed.updateHover(.sector(jpgIndex), at: CGPoint(x: 19, y: 10))
        try reporter.check(unarmed.isArmed && unarmed.canAccept(.sector(jpgIndex)), "A short deliberate movement selects without visiting the center")
        unarmed.cancel()
        let pages = try await settledModel([fixtures.image])
        if let more = pages.actions.firstIndex(where: { $0.id == Catalog.moreID }) {
            let first = pages.actions.map(\.id)
            pages.updateHover(.center)
            pages.updateHover(.sector(more))
            try reporter.check(pages.consumeDrop(.sector(more), urls: [fixtures.image]) == nil, "Dropping on More runs nothing")
            pages.advanceDwell(at: 0); pages.advanceDwell(at: 0.2)
            try reporter.check(pages.actions.map(\.id) == first, "Passing over More does not turn the page")
            pages.advanceDwell(at: 0.4)
            let second = pages.actions.map(\.id)
            try reporter.check(second != first && pages.isMore(.sector(more)) && pages.isArmed, "Resting on More turns the page in place")
            pages.advanceDwell(at: 5)
            try reporter.check(pages.actions.map(\.id) == second, "One visit turns one page")
            pages.updateHover(.center); pages.advanceDwell(at: 6)
            pages.updateHover(.sector(more)); pages.advanceDwell(at: 7); pages.advanceDwell(at: 8)
            try reporter.check(pages.actions.map(\.id) == first, "The next visit returns to the first page")
        } else { throw WheelCheckFailure(message: "The PNG wheel should need a second page") }
        pages.cancel()
        for (target, payload, label) in [
            (WheelModel.Target.center, [fixtures.image], "cancel target"),
            (.none, [fixtures.image], "empty target"),
            (.sector(-1), [fixtures.image], "negative sector"),
            (.sector(999), [fixtures.image], "out-of-range sector"),
            (.sector(jpgIndex), [], "empty payload"),
            (.sector(jpgIndex), [fixtures.pdf], "different payload"),
            (.sector(jpgIndex), [fixtures.image, fixtures.pdf], "additional unselected file"),
            (.sector(jpgIndex), [URL(string: "https://example.invalid/photo.png")!], "non-file payload")
        ] {
            let model = try await settledModel([fixtures.image])
            model.updateHover(.center)
            try reporter.check(model.consumeDrop(target, urls: payload) == nil, "Drop guard rejects \(label)")
            model.cancel()
        }
        let normalized = try await settledModel([fixtures.image])
        normalized.updateHover(.center)
        let aliasDirectory = fixtures.image.deletingLastPathComponent().appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: aliasDirectory, withIntermediateDirectories: true)
        let alias = URL(fileURLWithPath: aliasDirectory.path + "/../" + fixtures.image.lastPathComponent)
        try reporter.check(normalized.consumeDrop(.sector(jpgIndex), urls: [alias])?.id == "to.jpg"
                           && normalized.urls == [fixtures.image],
                           "Canonical matching accepts equivalent paths while retaining the original selected URL")
        normalized.cancel()
        let model = try await settledModel([fixtures.image, fixtures.pdf], mode: .actions)
        let first = model.actions[0]
        model.updateHover(.center)
        let selected = model.consumeDrop(.sector(0), urls: [fixtures.pdf, fixtures.image])
        try reporter.check(selected?.id == first.id, "Selected file sets match independently of payload ordering")
        try reporter.check(model.consumeDrop(.sector(0), urls: [fixtures.image, fixtures.pdf]) == nil,
                           "Duplicate native drop delivery cannot execute a second action")
        model.cancel()
        model.load([fixtures.image], mode: .formats)
        try await wait({ !model.isValidating && model.info == "Fixture metadata" }, "Repeated delivery fixture did not settle")
        try reporter.check(!model.isArmed, "A new session does not inherit the old armed state")
        model.updateHover(.center)
        let repeatedIndex = model.actions.firstIndex(where: { $0.id == "to.jpg" })!
        try reporter.check(model.consumeDrop(.sector(repeatedIndex), urls: [fixtures.image])?.id == "to.jpg",
                           "A later session can deliver its own action after rearming")
        model.cancel()
    }

    @discardableResult static func run(root: URL, report: @escaping (String) -> Void = { _ in }) async throws -> Int {
        let previousLanguage = Lang.modeForTests
        Lang.modeForTests = "ru"
        defer { Lang.modeForTests = previousLanguage }
        let reporter = WheelCheckReporter(report: report)
        let fixtures = try WheelFixtureSet.make(in: root)
        try geometry(reporter)
        try await catalog(fixtures, reporter)
        try gesture(reporter)
        try shelfHandoff(reporter)
        try await stableInspection(fixtures, reporter)
        try await generations(fixtures, reporter)
        try await deliveries(fixtures, reporter)
        return reporter.passed
    }
}
