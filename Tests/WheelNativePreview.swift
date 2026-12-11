import AppKit
import SwiftUI

@MainActor
private final class WheelNativeState: ObservableObject {
    let fixtures: WheelFixtureSet
    let model = WheelModel(describe: { _ in "Тестовый файл" }, inspect: { _ in [] })
    let resultURL: URL
    @Published var single = true
    @Published var actionCount = 0
    @Published var fileOnShelf = true
    @Published var operation = "не было"
    @Published var lastAction = "—"
    @Published var event = "Готово к перетаскиванию"
    weak var sourceView: FileDragView?
    private var sourceMouseDowns = 0
    private var sourceMouseDrags = 0

    init(fixtures: WheelFixtureSet, resultURL: URL) {
        self.fixtures = fixtures
        self.resultURL = resultURL
        reset(single: true)
    }

    var sourceURL: URL { single ? fixtures.subtitle : fixtures.image }

    func reset(single: Bool? = nil) {
        if let single { self.single = single }
        actionCount = 0
        fileOnShelf = true
        operation = "не было"
        lastAction = "—"
        event = "Готово к перетаскиванию"
        sourceMouseDowns = 0
        sourceMouseDrags = 0
        model.load([sourceURL], mode: .formats)
        // This fixture checks native source/destination negotiation separately
        // from activation modifiers; the controller's neutral-area gate is
        // exercised by the positive state regressions.
        model.updateHover(.center)
        save()
    }

    func started() { event = "Файл перетаскивается"; save() }

    func observeMouse(_ event: NSEvent) {
        guard let sourceView, sourceView.window === event.window,
              sourceView.convert(sourceView.bounds, to: nil).contains(event.locationInWindow) else { return }
        if event.type == .leftMouseDown { sourceMouseDowns += 1; save() }
        else if event.type == .leftMouseDragged {
            sourceMouseDrags += 1
            if sourceMouseDrags == 1 { save() }
        }
    }

    func dropped(_ target: WheelModel.Target, urls: [URL]) -> Bool {
        guard let action = model.consumeDrop(target, urls: urls) else { return false }
        actionCount += 1
        lastAction = action.id
        event = "Действие принято один раз"
        save()
        return true
    }

    func ended(_ urls: [URL], operation: NSDragOperation) {
        self.operation = operation.isEmpty ? "none" : "\(operation.rawValue)"
        // Match ShelfStore's policy: a successful external operation would
        // remove the entry; an internal wheel copy must be reported as none
        // by the production FileDragView preservation marker.
        if !operation.isEmpty { fileOnShelf = false }
        event = actionCount > 0 ? "Действие принято, перетаскивание завершено" : "Перетаскивание отменено"
        save()
    }

    private func save() {
        let result: [String: Any] = ["actions": actionCount, "fileOnShelf": fileOnShelf,
                                     "reportedOperation": operation, "lastAction": lastAction,
                                     "event": event, "mode": single ? "one" : "six",
                                     "source": sourceURL.path, "sourceMouseDowns": sourceMouseDowns,
                                     "sourceMouseDrags": sourceMouseDrags,
                                     "sourceBounds": sourceView.map { NSStringFromRect($0.bounds) } ?? "not attached"]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: resultURL, options: .atomic)
        }
    }
}

@MainActor
private struct WheelNativeSource: NSViewRepresentable {
    @ObservedObject var state: WheelNativeState
    func makeNSView(context: Context) -> FileDragView {
        let view = FileDragView(frame: CGRect(x: 0, y: 0, width: 300, height: 134))
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Тестовый файл для перетаскивания")
        state.sourceView = view
        return view
    }
    func updateNSView(_ view: FileDragView, context: Context) {
        view.urls = [state.sourceURL]
        view.onBegin = { state.started() }
        view.onEnd = { state.ended($0, operation: $1) }
    }
}

@MainActor
private struct WheelNativeReceiver: NSViewRepresentable {
    @ObservedObject var state: WheelNativeState
    func makeNSView(context: Context) -> WheelDropView {
        let view = WheelDropView(frame: CGRect(origin: .zero, size: state.model.presentationSize), model: state.model)
        view.onDrop = { state.dropped($0, urls: $1) }
        return view
    }
    func updateNSView(_ view: WheelDropView, context: Context) {
        view.onDrop = { state.dropped($0, urls: $1) }
    }
}

@MainActor
private struct WheelNativeView: View {
    @ObservedObject var state: WheelNativeState
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Проверка перетаскивания в колесо").font(.system(size: 18, weight: .semibold))
                Text("Перетащи файл слева на действие, в центр или в зазор. Действие только фиксируется в проверке.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 48) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Файл на полке").font(.headline)
                    ZStack {
                        RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.055))
                        if state.fileOnShelf {
                            VStack(spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: state.sourceURL.path))
                                    .resizable().frame(width: 54, height: 54)
                                Text(state.sourceURL.lastPathComponent).font(.system(size: 12))
                            }
                            WheelNativeSource(state: state)
                                .frame(width: 300, height: 134)
                                .allowsHitTesting(true)
                        } else {
                            Text("Файл убран с полки").foregroundStyle(.red)
                        }
                    }.frame(height: 134)
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Действий: \(state.actionCount)")
                        Text("Файл на полке: \(state.fileOnShelf ? "да" : "нет")")
                        Text("Операция: \(state.operation)")
                        Text("Выбрано: \(state.lastAction)")
                        Text(state.event).font(.system(size: 11)).foregroundStyle(.secondary)
                    }.font(.system(size: 13).monospacedDigit())
                    Button("Сбросить") { state.reset() }
                    Text("Между проверками нажми «Сбросить». Модификаторы и открытие колеса здесь не проверяются.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }.frame(width: 300)
                VStack(spacing: 12) {
                    HStack {
                        Button("Один вариант") { state.reset(single: true) }
                        Button("Шесть вариантов") { state.reset(single: false) }
                    }
                    ZStack {
                        WheelView(model: state.model)
                            .overlay(WheelNativeReceiver(state: state)
                                .frame(width: state.model.presentationSize.width, height: state.model.presentationSize.height))
                    }.frame(width: 380, height: 380)
                }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Закрыть проверку") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(22)
        .frame(width: 900, height: 600)
    }
}

@MainActor
private final class WheelNativeWindowDelegate: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApplication.shared.terminate(nil) }
}

@MainActor
enum WheelNativePreview {
    static func run() async throws {
        let base: URL
        if Bundle.main.bundleIdentifier == "app.notchhub.WheelCheck" {
            base = Bundle.main.bundleURL.deletingLastPathComponent()
        } else {
            base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build")
        }
        let fixtures = try WheelFixtureSet.make(in: base.appendingPathComponent("wheel-native-fixtures"))
        let state = WheelNativeState(fixtures: fixtures, resultURL: base.appendingPathComponent("wheel-native-result.json"))
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Kladovka — проверка колеса"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WheelNativeView(state: state))
        let delegate = WheelNativeWindowDelegate()
        window.delegate = delegate
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        let mouseObserver = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { event in
            MainActor.assumeIsolated { state.observeMouse(event) }
            return event
        }
        defer { if let mouseObserver { NSEvent.removeMonitor(mouseObserver) } }
        try await WheelRegressionChecks.wait({ !state.model.isValidating }, "Native wheel fixture did not settle")
        withExtendedLifetime((state, delegate)) { app.run() }
    }
}
