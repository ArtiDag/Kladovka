import AppKit
import SwiftUI

private final class PreviewWindowDelegate: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApplication.shared.terminate(nil) }
}

private struct NativeAuditView: View {
    let calendar: CalendarMonth
    let day: Date
    let events: [CalendarEntry]
    @StateObject private var position = Box(0.5)
    var body: some View {
        VStack(spacing: 16) {
            CalendarPanelContent(month: calendar, selected: day, events: events, hasAccess: true)
                .frame(height: 284)
            Divider()
            Text("Проверка клавиатуры и VoiceOver: \(Int(position.value * 100))%")
            SeekBar(fraction: position.value) { position.value = $0 }.frame(width: 420, height: 30)
            Button("Закрыть проверку") { NSApplication.shared.terminate(nil) }
        }.padding(24).frame(width: 720, height: 470).background(.black).foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
    }
}

private struct ThinScrollAuditView: View {
    var body: some View {
        ScrollViewReader { reader in
            ThinScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<24, id: \.self) { row in
                        Text(row == 23 ? "Последняя строка · 24" : "Строка \(row + 1)")
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 22)
                            .id(row)
                    }
                }.padding(.trailing, 12)
            }
            .task {
                try? await Task.sleep(nanoseconds: 100_000_000)
                reader.scrollTo(23, anchor: .bottom)
            }
        }
        .padding(12)
        .background(.black)
        .foregroundStyle(.white)
    }
}

/// Value-only fixtures use the same control sections as the live pages. No
/// calendar, player, mail client or account database is constructed for these.
@MainActor
private func flatSettingsFixture(_ section: SettingsSection, addingMail: Binding<Bool> = .constant(false),
                                 musicSource: Binding<MusicSource> = .constant(.automatic)) -> AnyView {
    switch section {
    case .general:
        return AnyView(GeneralSettingsPage())
    case .activities:
        return AnyView(NotchSettingsPage(
            music: MusicSettingsContent(musicPeek: .constant(true), mediaKeys: .constant(false), source: musicSource,
                                        playerName: tr("Яндекс Музыка · длинное название плеера", "Music player with a long display name")),
            recording: ScreenRecordingSettingsContent(enabled: .constant(true), hasPermission: false),
            calendar: CalendarSettingsContent(enabled: .constant(true), calendars: (0..<5).map { index in
                CalendarSettingsItem(id: "calendar-\(index)",
                                     title: tr("Длинное название рабочего календаря \(index + 1)", "Long work calendar title \(index + 1)"),
                                     account: "calendar.team.very.long.address@example.com", color: index.isMultiple(of: 2) ? .blue : .purple)
            }),
            notifications: NotificationSettingsContent(airpods: .constant(true), downloads: .constant(true),
                                                        reminders: .constant(true), batteryWarnings: .constant(true),
                                                        remindersAuthorized: false)))
    case .mail:
        let entry: AnyView? = addingMail.wrappedValue ? AnyView(MailAccountFormContent(
            provider: .constant(.custom), email: .constant("preview.account.with.a.long.address@example.com"),
            password: .constant("synthetic-preview-password"), host: .constant("imap.mail.example.com"),
            error: tr("Тестовая ошибка: не удалось подключиться к серверу. Проверь адрес и повтори попытку.",
                      "Test error: the server could not be reached. Check the address and retry."),
            cancel: { addingMail.wrappedValue = false }, inline: true)) : nil
        return AnyView(MailAccountsContent(enabled: .constant(true), notify: .constant(true), badge: .constant("dot"),
            accounts: [MailSettingsAccount(email: "design.team@example.com", detail: tr("Непрочитанных: 3", "Unread: 3"), tint: .blue),
                       MailSettingsAccount(email: "very.long.account.name@company.example.com",
                                           detail: tr("Не удалось подключиться к серверу", "The server could not be reached"),
                                           tint: .purple, hasError: true, removable: true)],
            issues: [MailSettingsIssue(id: "fixture", message: tr("Включи Кладовку в списке «Полный доступ к диску»", "Turn on Kladovka in the Full Disk Access list"),
                                       actionTitle: tr("Открыть список…", "Open the list…"))],
            entry: entry, pause: tr("Пауза до завтра, 9:00", "Paused until tomorrow, 9:00 AM"), add: { addingMail.wrappedValue.toggle() }) {
                MailConnectionSettingsContent(fromApple: .constant(true), launchApple: .constant(false),
                    fromCache: .constant(true))
            })
    case .widgets:
        var weather = WidgetsSettingsSnapshot()
        weather.city = tr("Очень длинное название города · Регион, Страна", "A very long city name · Region, Country")
        weather.didSearch = true
        weather.geoResults = (0..<4).map { index in
            GeoResult(city: "City \(index + 1)",
                      title: tr("Длинное название города \(index + 1) · Область, Страна", "Long city result \(index + 1) · Region, Country"),
                      lat: Double(index), lon: Double(index))
        }
        weather.temp = 0
        weather.caption = tr("Пасмурно, небольшой снег", "Cloudy with light snow")
        weather.lastUpdated = Date(timeIntervalSince1970: 1_795_000_000)
        weather.forecastIsStale = true
        weather.forecastError = tr("Не получилось обновить погоду. Сохранены предыдущие данные.",
                                   "Weather could not be updated. Previous data is retained.")
        return AnyView(WidgetsSettingsContent(weatherOn: .constant(true), atmosphere: .constant("auto"),
                                              query: .constant("Long city"), weather: weather))
    default:
        return AnyView(EmptyView())
    }
}

private struct FlatSettingsAuditView: View {
    @StateObject private var selection = Box(SettingsSection.general)
    @StateObject private var addingMail = Box(false)

    var body: some View {
        SettingsShell(selection: $selection.value) { section in
            flatSettingsFixture(section, addingMail: $addingMail.value)
        }
    }
}

/// Collects geometry from the production settings primitives. The opt-in
/// preference is disabled in the app; no duplicate layout is constructed here.
@MainActor
private final class SettingsAlignmentCapture {
    var samples: [SettingsAlignmentSample] = []

    func verify(name: String, destination: URL) throws -> Int {
        let samples = samples.filter { $0.frame.width > 0 && $0.frame.height > 0 }
        let tolerance: CGFloat = 1
        func fail(_ message: String) throws -> Never {
            throw NSError(domain: "SettingsAlignment", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "\(name): \(message)"])
        }
        func kind(_ role: SettingsAlignmentRole) -> String {
            switch role {
            case .sectionTitle: return "sectionTitle"
            case .rowTitle: return "rowTitle"
            case .caption: return "caption"
            case .controlColumn: return "controlColumn"
            case .control: return "control"
            case .disclosureTitle: return "disclosureTitle"
            }
        }
        let evidence: [[String: Any]] = samples.map {
            ["id": $0.id, "role": kind($0.role), "x": $0.frame.minX, "y": $0.frame.minY,
             "width": $0.frame.width, "height": $0.frame.height]
        }
        try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
            .write(to: destination.appendingPathComponent(name + "-alignment.json"))
        guard let firstHeading = samples.first(where: { $0.role == .sectionTitle }) else {
            try fail("the actual page emitted no section-heading geometry")
        }
        var checked = 0
        for sample in samples where [.sectionTitle, .rowTitle, .disclosureTitle].contains(sample.role) {
            checked += 1
            guard abs(sample.frame.minX - firstHeading.frame.minX) <= tolerance else {
                try fail("\(kind(sample.role)) '\(sample.id)' begins at \(sample.frame.minX), heading begins at \(firstHeading.frame.minX)")
            }
        }
        for caption in samples where caption.role == .caption {
            let titles = samples.filter { $0.role == .rowTitle && $0.id == caption.id }
            // A full-width note/error has no row title; it still shares the
            // section's text axis. A row caption is paired to its own title.
            let title = titles.min(by: { abs($0.frame.minY - caption.frame.minY) < abs($1.frame.minY - caption.frame.minY) }) ?? firstHeading
            checked += 1
            guard abs(caption.frame.minX - title.frame.minX) <= tolerance else {
                try fail("caption '\(caption.id)' begins at \(caption.frame.minX), its title begins at \(title.frame.minX)")
            }
        }
        let columns = samples.filter { $0.role == .controlColumn }
        guard let firstColumn = columns.first else {
            try fail("the actual page emitted no control-column geometry")
        }
        for column in columns {
            checked += 1
            guard abs(column.frame.maxX - firstColumn.frame.maxX) <= tolerance else {
                try fail("control column '\(column.id)' ends at \(column.frame.maxX), shared trailing edge is \(firstColumn.frame.maxX)")
            }
        }
        for control in samples where control.role == .control {
            let matches = columns.filter { $0.id == control.id }
            guard let column = matches.min(by: { abs($0.frame.midY - control.frame.midY) < abs($1.frame.midY - control.frame.midY) }) else {
                try fail("control '\(control.id)' has no captured column")
            }
            checked += 1
            guard abs(control.frame.maxX - column.frame.maxX) <= tolerance else {
                try fail("control '\(control.id)' ends at \(control.frame.maxX), its column ends at \(column.frame.maxX)")
            }
            guard control.frame.minX >= column.frame.minX - tolerance else {
                try fail("control '\(control.id)' extends outside its allocated column")
            }
        }
        for title in samples where title.role == .rowTitle {
            let matches = columns.filter { $0.id == title.id }
            guard let column = matches.min(by: { abs($0.frame.midY - title.frame.midY) < abs($1.frame.midY - title.frame.midY) }) else {
                continue // Custom content rows may provide a separate alignment ID.
            }
            checked += 1
            guard title.frame.maxX <= column.frame.minX + tolerance else {
                try fail("title '\(title.id)' overlaps the control column")
            }
        }
        return checked
    }
}

private struct PreviewHomeFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private extension View {
    func previewHomeFrame(_ row: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: PreviewHomeFramesKey.self, value: [row: geometry.frame(in: .global)])
        })
    }
}

@MainActor
private final class PreviewHomeFrames {
    var values: [String: CGRect] = [:]

    func verify(name: String, size: CGSize, destination: URL) throws {
        func check(_ value: Bool, _ message: String) throws {
            if !value { throw NSError(domain: "HomePreviewGeometry", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "\(name): \(message)"]) }
        }
        for (row, frame) in values {
            try check(frame.minX >= -0.5 && frame.maxX <= size.width + 0.5
                      && frame.minY >= -0.5 && frame.maxY <= size.height + 0.5,
                      "\(row) extends beyond the reserved panel: \(frame), panel \(size)")
        }
        if let weather = values["weather"] {
            try check(abs(weather.height - PanelLayout.weatherHeight) < 0.5,
                      "Weather no longer fits its reserved row")
            if let music = values["music"] {
                try check(weather.maxY < music.minY, "Weather must be above music, directly below navigation")
            }
        }
        if let music = values["music"], let meeting = values["meeting"] {
            try check(music.maxY < meeting.minY, "Meeting must remain below music")
        }
        let json: [[String: Any]] = values.sorted { $0.key < $1.key }.map {
            ["row": $0.key, "x": $0.value.minX, "y": $0.value.minY,
             "width": $0.value.width, "height": $0.value.height]
        }
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            .write(to: destination.appendingPathComponent(name + "-geometry.json"))
        print("PASS weather/Home geometry: \(name), \(values.count) rows fit reserved bounds and order")
    }
}

@MainActor
private func weatherPreviewFixtures(date: Date) -> [(String, WeatherStripSnapshot)] {
    var normal = WeatherStripSnapshot()
    normal.temperature = 1; normal.city = tr("Казань", "Kazan"); normal.condition = "2"
    normal.low = -1; normal.high = 3; normal.lastUpdated = date
    var longCity = normal
    longCity.temperature = 100; longCity.low = -99; longCity.high = 100
    longCity.city = tr("Петропавловск-Камчатский · Камчатский край, Россия",
                       "Llanfairpwllgwyngyll · Isle of Anglesey, United Kingdom")
    longCity.condition = "99"
    var noRange = normal
    noRange.temperature = -99; noRange.low = nil; noRange.high = nil; noRange.condition = "75"
    var lowOnly = normal
    lowOnly.low = -99; lowOnly.high = nil
    var highOnly = normal
    highOnly.low = nil; highOnly.high = 100
    var loading = WeatherStripSnapshot()
    loading.city = normal.city; loading.loading = true
    var error = WeatherStripSnapshot()
    error.city = normal.city
    error.error = tr("Нет соединения с сервером прогноза", "Could not connect to the forecast server")
    var stale = normal
    stale.stale = true; stale.error = error.error
    var retrying = stale
    retrying.loading = true
    return [("fresh", normal), ("long-city-extreme-range", longCity), ("no-range-cold", noRange),
            ("low-only", lowOnly), ("high-only", highOnly), ("loading", loading), ("error", error),
            ("stale", stale), ("retrying", retrying), ("unconfigured", WeatherStripSnapshot())]
}

/// Isolated visual fixtures; no real calendars, accounts, recordings or preferences are changed.
@main struct AuditPreviews {
    @MainActor static func main() async throws {
        Lang.modeForTests = "ru"
        UserDefaults.standard.register(defaults: [Prefs.hotkeyName: "⌃⇧K", Prefs.quickHotkeyName: "⌃⇧N", Prefs.toolsHotkeyName: "⌃⇧C"])
        if Bundle.main.bundleIdentifier == "app.notchhub.SettingsCheck" {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: SettingsSection.general.preferredHeight),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = tr("Настройки Kladovka — проверка", "Kladovka Settings — Check")
            window.toolbarStyle = .unified
            window.titlebarAppearsTransparent = true
            window.contentMinSize = NSSize(width: 520, height: 340)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: FlatSettingsAuditView())
            let closeDelegate = PreviewWindowDelegate()
            window.delegate = closeDelegate
            window.center()
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            withExtendedLifetime(closeDelegate) { app.run() }
            return
        }
        if CommandLine.arguments.contains("--editor-interactive") || Bundle.main.bundleIdentifier == "app.notchhub.DesignCheck" {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            PanelCustomizationWindow.shared.show()
            app.run()
            return
        }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let destination = root.appendingPathComponent("build/audit-previews")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        func art(_ light: Bool) -> NSImage {
            NSImage(size: NSSize(width: 800, height: 800), flipped: false) { rect in
                if light { NSColor.white.setFill(); rect.fill() }
                else { NSGradient(starting: .systemIndigo, ending: .systemPink)!.draw(in: rect, angle: 40) }
                NSColor.systemBlue.setStroke()
                let inset = rect.insetBy(dx: 30, dy: 30)
                let border = NSBezierPath(rect: inset); border.lineWidth = 12; border.stroke()
                return true
            }
        }
        func render<V: View>(_ view: V, size: CGSize, name: String) throws {
            let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
            guard let image = renderer.cgImage else { throw NSError(domain: "Preview", code: 1) }
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
                .write(to: destination.appendingPathComponent(name + ".png"))
        }
        // Scroll views and AppKit-backed materials need a native hosting view;
        // ImageRenderer alone can produce an empty list despite a correct live layout.
        func captureNative(_ view: NSView, name: String, background: CGColor? = nil) throws {
            view.layoutSubtreeIfNeeded()
            guard view.bounds.width > 0, view.bounds.height > 0,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw NSError(domain: "NativePreview", code: 1)
            }
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: image)
            }
            var bitmap = image
            if let background, let input = image.cgImage {
                guard let context = CGContext(data: nil, width: input.width, height: input.height,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    throw NSError(domain: "NativePreviewComposite", code: 1)
                }
                context.setFillColor(background)
                context.fill(CGRect(x: 0, y: 0, width: input.width, height: input.height))
                context.draw(input, in: CGRect(x: 0, y: 0, width: input.width, height: input.height))
                guard let output = context.makeImage() else { throw NSError(domain: "NativePreviewComposite", code: 2) }
                bitmap = NSBitmapImageRep(cgImage: output)
            }
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "NativePreview", code: 2)
            }
            try png.write(to: destination.appendingPathComponent(name + ".png"))
        }
        func renderNative<V: View>(_ view: V, size: CGSize, name: String, settle: Double = 0.12,
                                   windowBackground: Bool = false, scrollToBottom: Bool = false) async throws {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            // Match the native AppKit sidebar to the explicit SwiftUI dark
            // scheme used by these fixtures, rather than mixing appearances.
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            let alignment = SettingsAlignmentCapture()
            let homeFrames = PreviewHomeFrames()
            let isSettings = name.hasPrefix("settings-flat-")
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
                .environment(\.colorScheme, .dark)
                .environment(\.captureSettingsAlignment, isSettings)
                .onPreferenceChange(SettingsAlignmentPreferenceKey.self) { alignment.samples = $0 }
                .onPreferenceChange(PreviewHomeFramesKey.self) { homeFrames.values = $0 })
            window.contentView = host
            defer { window.close() }
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            // Yield the main actor so onAppear tasks and the monitor's first
            // async sample can publish; a nested RunLoop does not guarantee it.
            try await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            host.layoutSubtreeIfNeeded()
            guard abs(host.bounds.width - size.width) < 0.5, abs(host.bounds.height - size.height) < 0.5 else {
                throw NSError(domain: "NativePreviewFrame", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Expected \(size), got \(host.bounds.size)"])
            }
            if isSettings {
                func scrollViews(_ view: NSView) -> [NSScrollView] {
                    let own = (view as? NSScrollView).map { [$0] } ?? []
                    return own + view.subviews.flatMap(scrollViews)
                }
                let scrollers = scrollViews(host)
                let count = scrollers.count
                guard count == 1 else {
                    throw NSError(domain: "SettingsScrollNesting", code: count,
                                  userInfo: [NSLocalizedDescriptionKey: "\(name): expected one page scroll container, found \(count)"])
                }
                if scrollToBottom, let scroll = scrollers.first, let document = scroll.documentView {
                    let y = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await Task.sleep(nanoseconds: 120_000_000)
                    host.layoutSubtreeIfNeeded()
                }
                if let scroll = scrollers.first, let document = scroll.documentView {
                    let viewport = scroll.contentView.bounds
                    guard document.bounds.width <= viewport.width + 1 else {
                        throw NSError(domain: "SettingsHorizontalOverflow", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "\(name): document width \(document.bounds.width) exceeds viewport \(viewport.width)"])
                    }
                    let visible = window.convertToScreen(scroll.contentView.convert(viewport, to: nil))
                    var visited = Set<ObjectIdentifier>()
                    var checked = 0
                    var accessibilityEvidence: [[String: Any]] = []
                    let hostScreen = window.convertToScreen(host.convert(host.bounds, to: nil))
                    let relevant: Set<NSAccessibility.Role> = [.button, .checkBox, .radioButton, .slider,
                                                               .textField, .staticText, .popUpButton, .comboBox,
                                                               NSAccessibility.Role(rawValue: "AXSwitch")]
                    func verifyAccessibilityBounds(_ object: Any) throws {
                        guard let element = object as? any NSAccessibilityProtocol else { return }
                        guard visited.insert(ObjectIdentifier(element as AnyObject)).inserted else { return }
                        let frame = element.accessibilityFrame()
                        if let role = element.accessibilityRole(), relevant.contains(role),
                           frame.width > 0, frame.height > 0,
                           frame.maxY > visible.minY + 1, frame.minY < visible.maxY - 1 {
                            checked += 1
                            accessibilityEvidence.append([
                                "role": role.rawValue, "label": element.accessibilityLabel() ?? "",
                                "x": frame.minX - hostScreen.minX,
                                "y": hostScreen.maxY - frame.maxY,
                                "width": frame.width, "height": frame.height
                            ])
                            guard frame.minX >= visible.minX - 1, frame.maxX <= visible.maxX + 1 else {
                                throw NSError(domain: "SettingsAccessibilityOverflow", code: checked,
                                              userInfo: [NSLocalizedDescriptionKey: "\(name): \(role.rawValue) '\(element.accessibilityLabel() ?? "")' frame \(frame) exceeds viewport \(visible)"])
                            }
                        }
                        for child in element.accessibilityChildren() ?? [] { try verifyAccessibilityBounds(child) }
                    }
                    try verifyAccessibilityBounds(document)
                    try JSONSerialization.data(withJSONObject: accessibilityEvidence, options: [.prettyPrinted, .sortedKeys])
                        .write(to: destination.appendingPathComponent(name + "-native-frames.json"))
                    let alignmentChecks = try alignment.verify(name: name, destination: destination)
                    print("PASS native settings page: \(name), one scroll container, horizontal bounds fit, \(checked) AX frames, \(alignmentChecks) actual alignment checks, \(Int(size.width))×\(Int(size.height))")
                }
            }
            if !homeFrames.values.isEmpty {
                try homeFrames.verify(name: name, size: size, destination: destination)
            }
            var background: CGColor?
            if windowBackground {
                host.effectiveAppearance.performAsCurrentDrawingAppearance {
                    background = window.backgroundColor.cgColor
                }
            }
            try captureNative(host, name: name, background: background)
            if name.hasPrefix("player-control-") {
                // Native offscreen hosting may finish text before its image/
                // shape layers. Geometry alone must not accept such a capture.
                func hasPlayerPixels() throws -> Bool {
                    let data = try Data(contentsOf: destination.appendingPathComponent(name + ".png"))
                    guard let bitmap = NSBitmapImageRep(data: data) else { return false }
                    let scale = CGFloat(bitmap.pixelsWide) / size.width
                    func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                        guard let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return 0 }
                        return max(color.redComponent, color.greenComponent, color.blueComponent) * color.alphaComponent
                    }
                    let art = brightness(PanelLayout.horizontalInset + PanelLayout.musicHeight / 2,
                                         PanelLayout.topInset + PanelLayout.musicHeight / 2)
                    let seek = (68...81).contains { y in
                        stride(from: 250, through: 490, by: 20).contains { x in
                            brightness(CGFloat(x), CGFloat(y)) > 0.04
                        }
                    }
                    return art > 0.1 && seek
                }
                var complete = try hasPlayerPixels()
                for _ in 0..<4 where !complete {
                    host.needsDisplay = true
                    host.displayIfNeeded()
                    try await Task.sleep(nanoseconds: 150_000_000)
                    try captureNative(host, name: name, background: background)
                    complete = try hasPlayerPixels()
                }
                guard complete else {
                    throw NSError(domain: "PlayerPreviewPixels", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "\(name): artwork or seek-bar pixels were not captured"])
                }
                print("PASS native player pixels: \(name), artwork and seek bar present")
            }
        }
        func panelBody<V: View>(_ view: V, opacity: Double = 1) -> some View {
            view.padding(.horizontal, PanelLayout.horizontalInset)
                .padding(.top, PanelLayout.topInset)
                .padding(.bottom, PanelLayout.bottomInset)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(ExpandedPanelSurface(opacity: opacity))
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
        }
        let generalOnly = CommandLine.arguments.contains("--settings-general-only")
        let settingsOnly = generalOnly || CommandLine.arguments.contains("--settings-only")
        let musicSourceOnly = CommandLine.arguments.contains("--music-source-only")
        let playerControlOnly = CommandLine.arguments.contains("--player-control-only")
        let weatherFontOnly = CommandLine.arguments.contains("--weather-font-only")
        let weatherOnly = weatherFontOnly || CommandLine.arguments.contains("--weather-only")
        func option(_ flag: String) -> String? {
            guard let index = CommandLine.arguments.firstIndex(of: flag),
                  CommandLine.arguments.indices.contains(index + 1) else { return nil }
            return CommandLine.arguments[index + 1]
        }
        let requestedSection: SettingsSection?
        if let raw = option("--settings-section") {
            guard let section = SettingsSection(rawValue: raw), SettingsSection.rootTabs.contains(section) else {
                throw NSError(domain: "SettingsPreviewOption", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Unknown root settings section: \(raw)"])
            }
            requestedSection = section
        } else { requestedSection = nil }
        var suffix = ""
        if let tag = option("--snapshot-tag"), !tag.isEmpty {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
            guard tag.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                throw NSError(domain: "SettingsPreviewOption", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Snapshot tag must use ASCII letters, digits, - or _"])
            }
            suffix = "-" + tag
        }
        func renderSettingsPages() async throws {
            let sections = generalOnly ? [SettingsSection.general] : requestedSection.map { [$0] } ?? SettingsSection.rootTabs
            let languages = generalOnly ? ["ru"] : ["ru", "en"]
            let widths: [CGFloat] = generalOnly ? [560] : [560, 520]
            var rendered = 0
            for language in languages {
                Lang.modeForTests = language
                for width in widths {
                    for section in sections {
                        let name = "settings-flat-\(section.rawValue)-\(language)-\(Int(width))"
                        try await renderNative(SettingsShell(selection: .constant(section)) { selected in
                            flatSettingsFixture(selected)
                        }, size: CGSize(width: width, height: 520), name: name + suffix,
                        settle: 0.3, windowBackground: true)
                        rendered += 1
                        if !generalOnly {
                            try await renderNative(SettingsShell(selection: .constant(section)) { selected in
                                flatSettingsFixture(selected)
                            }, size: CGSize(width: width, height: 520), name: name + "-bottom" + suffix,
                            settle: 0.3, windowBackground: true, scrollToBottom: true)
                            rendered += 1
                        }
                    }
                    if !generalOnly, requestedSection == nil || requestedSection == .mail {
                        let name = "settings-flat-mail-add-\(language)-\(Int(width))"
                        for bottom in [false, true] {
                            try await renderNative(SettingsShell(selection: .constant(.mail)) { selected in
                                flatSettingsFixture(selected, addingMail: .constant(true))
                            }, size: CGSize(width: width, height: 520), name: name + (bottom ? "-bottom" : "") + suffix,
                            settle: 0.3, windowBackground: true, scrollToBottom: bottom)
                            rendered += 1
                        }
                    }
                }
            }
            Lang.modeForTests = "ru"
            print("Rendered \(rendered) native settings previews: \(destination.path)")
        }
        func renderMusicSourcePreviews() async throws {
            var rendered = 0
            for language in ["ru", "en"] {
                Lang.modeForTests = language
                for width in [CGFloat(560), CGFloat(520)] {
                    for source in MusicSource.allCases {
                        let name = "settings-flat-music-source-\(source.rawValue)-\(language)-\(Int(width))" + suffix
                        try await renderNative(SettingsShell(selection: .constant(.activities)) { selected in
                            flatSettingsFixture(selected, musicSource: .constant(source))
                        }, size: CGSize(width: width, height: 520), name: name,
                        settle: 0.3, windowBackground: true)
                        rendered += 1
                    }
                }
            }
            Lang.modeForTests = "ru"
            print("Rendered \(rendered) focused native music-source settings previews: \(destination.path)")
        }
        func renderPlayerControlPreviews() async throws {
            var rendered = 0
            for language in ["ru", "en"] {
                Lang.modeForTests = language
                for state in ["idle", "busy", "error"] {
                    let hasError = state == "error"
                    let snapshot = LockScreenSnapshot(
                        title: tr("Название композиции в Яндекс Музыке", "Track title in Yandex Music"),
                        subtitle: hasError
                            ? tr("Яндекс Музыка не подтвердила команду", "Yandex Music did not confirm the command")
                            : tr("Исполнитель композиции", "Track artist"),
                        artwork: art(false), playing: false, duration: 240, elapsed: 30)
                    let card = MusicCardContent(snapshot: snapshot,
                        playerName: tr("Яндекс Музыка", "Yandex Music"),
                        isControllingPlayback: state == "busy")
                    try await renderNative(panelBody(card.previewHomeFrame("music")),
                        size: CGSize(width: PanelLayout.mediaWidth,
                                     height: PanelLayout.topInset + PanelLayout.musicHeight + PanelLayout.bottomInset),
                        name: "player-control-\(language)-\(state)" + suffix, settle: 0.35)
                    rendered += 1
                }
            }
            Lang.modeForTests = "ru"
            print("Rendered \(rendered) focused native player-control previews: \(destination.path)")
        }
        func renderWeatherPreviews() async throws {
            let date = Date(timeIntervalSince1970: 1_795_000_000)
            let widths = weatherFontOnly ? [PanelLayout.mediaWidth]
                : [PanelLayout.mediaWidth, PanelLayout.expandedWidth(tab: .home, notchWidth: 185)]
            var rendered = 0
            for language in ["ru", "en"] {
                Lang.modeForTests = language
                let allFixtures = weatherPreviewFixtures(date: date)
                let fixtures = weatherFontOnly ? allFixtures.filter { ["fresh", "long-city-extreme-range"].contains($0.0) } : allFixtures
                for width in widths {
                    for (state, snapshot) in fixtures {
                        try await renderNative(panelBody(WeatherStripContent(snapshot: snapshot).previewHomeFrame("weather")),
                            size: CGSize(width: width, height: PanelLayout.topInset + PanelLayout.weatherHeight + PanelLayout.bottomInset),
                            name: "weather-strip-\(language)-\(Int(width))-\(state)" + suffix)
                        rendered += 1
                    }
                }
                let meeting = Meeting(id: "weather-preview", title: tr("Обсуждение дизайна Кладовки", "Kladovka design review"),
                    start: date.addingTimeInterval(600), end: date.addingTimeInterval(3600),
                    link: URL(string: "https://meet.google.com/example"))
                let width = PanelLayout.expandedWidth(tab: .home, notchWidth: 185)
                for playing in [false, true] {
                    let music = LockScreenSnapshot(
                        title: playing ? tr("Очень длинное название композиции для проверки компоновки", "A long track title to check the compact player")
                                       : tr("Ничего не играет", "Nothing playing"),
                        subtitle: playing ? tr("Название исполнителя · Название альбома", "Artist name · Album name")
                                          : tr("Включи музыку в любом плеере", "Play music in any player"),
                        artwork: playing ? art(false) : nil, playing: playing, duration: playing ? 210 : 0, elapsed: playing ? 45 : 0)
                    for weatherVisible in weatherFontOnly ? [true] : [false, true] {
                        for meetingVisible in weatherFontOnly ? [false] : [false, true] {
                            let home = HomePanelContent(showsWeather: weatherVisible, showsMeeting: meetingVisible,
                                music: MusicCardContent(snapshot: music, hasTrack: playing).previewHomeFrame("music"),
                                weather: WeatherStripContent(snapshot: fixtures[0].1).previewHomeFrame("weather"),
                                meeting: MeetingBarContent(meeting: meeting, now: date).previewHomeFrame("meeting"))
                            let name = "weather-home-\(language)-\(playing ? "playing" : "empty")-weather-\(weatherVisible ? "on" : "off")-meeting-\(meetingVisible ? "on" : "off")"
                            try await renderNative(panelBody(home), size: CGSize(width: width,
                                height: PanelLayout.homeContentHeight(weather: weatherVisible, meeting: meetingVisible)), name: name + suffix)
                            rendered += 1
                        }
                    }
                }
            }
            Lang.modeForTests = "ru"
            print("Rendered \(rendered) focused native weather/Home previews: \(destination.path)")
        }
        if playerControlOnly {
            try await renderPlayerControlPreviews()
            return
        }
        if musicSourceOnly {
            try await renderMusicSourcePreviews()
            return
        }
        if settingsOnly {
            try await renderSettingsPages()
            return
        }
        if weatherOnly {
            try await renderWeatherPreviews()
            return
        }
        let date = Date(timeIntervalSince1970: 1_795_000_000)
        for light in [false, true] {
            for height in [600, 900] {
                let snapshot = LockScreenSnapshot(title: "Очень длинное название композиции для проверки переноса", subtitle: "Исполнитель",
                                                  artwork: art(light), playing: true, duration: 210, elapsed: 45)
                try render(LockScreenArtworkView(snapshot: snapshot, date: date),
                           size: CGSize(width: height == 600 ? 1024 : 1440, height: height),
                           name: "lock-\(light ? "light" : "dark")-\(height)")
            }
        }
        let calendar = Lang.calendar
        let start = calendar.startOfDay(for: date)
        let events = (0..<6).map { index in
            CalendarEntry(id: "event-\(index)", eventID: "event-\(index)", title: "Встреча \(index + 1)",
                          start: start.addingTimeInterval(Double(9 + index) * 3600),
                          end: start.addingTimeInterval(Double(10 + index) * 3600), allDay: false,
                          calendarID: "test", color: .systemBlue, link: URL(string: "https://meet.google.com/example"))
        }
        if CommandLine.arguments.contains("--interactive") {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 470),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Kladovka — проверка интерфейса"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: NativeAuditView(calendar: CalendarMonth(containing: date), day: start, events: events))
            window.center(); window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            app.run()
            return
        }
        try await renderNative(panelBody(CalendarPanelContent(month: CalendarMonth(containing: date), selected: start,
                                        events: Array(events.prefix(4)), hasAccess: true)
            ), size: CGSize(width: PanelLayout.width, height: PanelLayout.dataContentHeight), name: "calendar-four-events")
        try await renderNative(panelBody(CalendarPanelContent(month: CalendarMonth(containing: date), selected: start,
                                                        events: events, hasAccess: true)),
                         size: CGSize(width: PanelLayout.width, height: PanelLayout.dataContentHeight), name: "calendar-long-list")
        try await renderNative(panelBody(CalendarPanelContent(month: CalendarMonth(containing: date), selected: start,
                                                        events: [], hasAccess: true)),
                         size: CGSize(width: PanelLayout.width, height: PanelLayout.dataContentHeight), name: "calendar-empty")
        try await renderNative(panelBody(CalendarPanelContent(month: CalendarMonth(containing: date), selected: start,
                                                        events: [], hasAccess: false)),
                         size: CGSize(width: PanelLayout.width, height: PanelLayout.dataContentHeight), name: "calendar-no-access")
        for language in ["ru", "en"] {
            Lang.modeForTests = language
            var fixtureCalendar = Lang.calendar
            fixtureCalendar.firstWeekday = 2
            let december = fixtureCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
            let fixtureEvents = [CalendarEntry(id: "december-event", eventID: "fixture", title: "Design review",
                                               start: december, end: december.addingTimeInterval(3600), allDay: false,
                                               calendarID: "fixture", color: .systemPurple, link: nil)]
            let backdrop = ZStack {
                Color(white: 0.18)
                VStack(alignment: .leading, spacing: 15) {
                    ForEach(0..<8, id: \.self) { _ in Text("Текст рабочего окна под прозрачной панелью") }
                }.font(.system(size: 21)).foregroundStyle(.white.opacity(0.55))
            }
            try render(CalendarPanelContent(month: CalendarMonth(containing: december, calendar: fixtureCalendar),
                                             selected: december, events: fixtureEvents, hasAccess: true)
                .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16)
                .background(.black.opacity(0.8)).background(backdrop),
                       size: CGSize(width: 660, height: 284), name: "calendar-december-\(language)")
        }
        Lang.modeForTests = "ru"
        let suite = TestSettings.suite("Kladovka.LayoutPreview." + UUID().uuidString)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Хельсинки", forKey: Prefs.weatherTitle)
        defaults.set(60.17, forKey: Prefs.weatherLat)
        defaults.set(24.94, forKey: Prefs.weatherLon)
        let weather = WeatherService(defaults: defaults, automaticallyStart: false,
                                     fetchForecast: { _, _ in (12, "3", 0.4, 8, 14, true) }, now: { date })
        weather.refresh()
        for _ in 0..<200 where weather.refreshing { try await Task.sleep(nanoseconds: 1_000_000) }
        guard weather.temp == 12 else { throw NSError(domain: "WeatherFixture", code: 1) }
        let meeting = Meeting(id: "layout-preview", title: "Обсуждение дизайна Кладовки",
                              start: date.addingTimeInterval(600), end: date.addingTimeInterval(3600),
                              link: URL(string: "https://meet.google.com/example"))
        let music = LockScreenSnapshot(title: "Очень длинное название композиции для проверки компоновки",
                                       subtitle: "Название исполнителя · Название альбома",
                                       artwork: art(false), playing: false, duration: 210, elapsed: 45)
        for weatherVisible in [false, true] {
            for meetingVisible in [false, true] {
                let home = HomePanelContent(showsWeather: weatherVisible, showsMeeting: meetingVisible,
                                            music: MusicCardContent(snapshot: music),
                                            weather: WeatherStrip(weather: weather),
                                            meeting: MeetingBarContent(meeting: meeting, now: date))
                let size = CGSize(width: PanelLayout.mediaWidth,
                                  height: PanelLayout.homeContentHeight(weather: weatherVisible, meeting: meetingVisible))
                try await renderNative(panelBody(home), size: size,
                                 name: "home-weather-\(weatherVisible ? "on" : "off")-meeting-\(meetingVisible ? "on" : "off")")
            }
        }
        let busyBackdrop = ZStack {
            Color(white: 0.3)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<9, id: \.self) { index in
                    Text("\(index + 1). Текст рабочего окна под прозрачной панелью")
                        .font(.system(size: 21, weight: .medium))
                }
            }.foregroundStyle(.white)
        }
        let glassHome = HomePanelContent(showsWeather: true, showsMeeting: true,
                                         music: MusicCardContent(snapshot: music), weather: WeatherStrip(weather: weather),
                                         meeting: MeetingBarContent(meeting: meeting, now: date))
        let glassSize = CGSize(width: PanelLayout.mediaWidth, height: PanelLayout.homeContentHeight(weather: true, meeting: true))
        try await renderNative(ZStack(alignment: .top) {
            busyBackdrop.frame(width: glassSize.width, height: glassSize.height).clipped()
            panelBody(glassHome, opacity: 0.65)
        }.frame(width: glassSize.width, height: glassSize.height, alignment: .top)
            .clipShape(NotchShape(topRadius: 12, bottomRadius: 30)),
            size: glassSize, name: "home-glass-busy-background")
        let keys: [HotkeyCommand: String] = [.expand: "⌃⇧K", .notes: "⌃⇧N", .tools: "⌃⇧C"]
        let reminder = Note(text: "Позвонить в сервис насчёт гарантии на холодильник и записать номер заявки", created: Date(), remindAt: Date().addingTimeInterval(5400))
        for (name, notes) in [("home-empty", []), ("home-empty-with-reminder", [reminder])] as [(String, [Note])] {
            let next = HomeStart.reminder(notes)
            let content = VStack(spacing: PanelLayout.rowSpacing) {
                MusicCardContent(snapshot: LockScreenSnapshot(title: tr("Ничего не играет", "Nothing playing"), subtitle: "Music"), hasTrack: false, playerIcon: NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app"), playerName: "Music")
                if let next { HomeReminderRow(reminder: next) }
            }
            let music = PanelLayout.startHeight(reminder: next != nil)
            try await renderNative(panelBody(HomePanelContent(showsWeather: false, showsMeeting: false, musicHeight: music, music: content, weather: EmptyView(), meeting: EmptyView())),
                                   size: CGSize(width: PanelLayout.mediaWidth, height: PanelLayout.homeContentHeight(weather: false, meeting: false, music: music)), name: name)
        }
        for language in ["ru", "en"] {
            Lang.modeForTests = language
            for (name, page, opened, on, blocked) in [("start", 0, false, [], []), ("start-opened", 0, true, [], []), ("features", 1, true, [], []),
                                                      ("features-denied", 1, true, [.calendar, .downloads, .weather], [.downloads]), ("files", 2, true, [], [])]
                as [(String, Int, Bool, Set<WelcomeFeature>, Set<WelcomeFeature>)] {
                try await renderNative(WelcomeContent(page: .constant(page), opened: opened, keys: keys, on: on, blocked: blocked, wheel: WelcomeState.sampleWheel()),
                                       size: WelcomeContent.size, name: "welcome-\(name)-\(language)")
            }
            try await renderNative(WheelHintView(keys: "⇧").padding(12).background(Color(white: 0.6)), size: CGSize(width: 330, height: 56), name: "wheel-hint-\(language)")
        }
        Lang.modeForTests = "ru"
        var missingArtwork = music
        missingArtwork.artwork = nil
        try await renderNative(panelBody(HomePanelContent(showsWeather: false, showsMeeting: false,
                                                    music: MusicCardContent(snapshot: missingArtwork),
                                                    weather: EmptyView(), meeting: EmptyView())),
                         size: CGSize(width: PanelLayout.mediaWidth,
                                      height: PanelLayout.homeContentHeight(weather: false, meeting: false)),
                         name: "home-no-artwork")
        try await renderNative(panelBody(MonitorView()),
                               size: CGSize(width: PanelLayout.width, height: PanelLayout.dataContentHeight), name: "monitor", settle: 2)
        let header = HStack(spacing: 0) {
            HStack(spacing: PanelHeaderMetrics.spacing) {
                ForEach(PanelNavigationPreferences.defaultTabs) { item in
                    PanelHeaderIcon(item.symbol, selected: item == .home)
                }
            }
            Spacer()
            HStack(spacing: PanelHeaderMetrics.spacing) {
                ForEach(PanelNavigationPreferences.defaultActions) { item in PanelHeaderIcon(item.symbol) }
                PanelHeaderIcon("gearshape")
            }
        }
        .padding(.horizontal, 18)
        .background(.black)
        try await renderNative(header, size: CGSize(width: PanelLayout.mediaWidth, height: 36), name: "header-uniform-symbols")
        try await renderNative(ThinScrollAuditView(), size: CGSize(width: 320, height: 220), name: "thin-scroll-active", settle: 0.4)
        try await renderNative(ThinScrollAuditView(), size: CGSize(width: 320, height: 220), name: "thin-scroll-idle", settle: 1.4)
        try await renderSettingsPages()
        Lang.modeForTests = "ru"
        // Open the production editor without changing its order or toggles.
        PanelCustomizationWindow.shared.show()
        try await Task.sleep(nanoseconds: 180_000_000)
        guard let editorWindow = NSApplication.shared.windows.first(where: {
            $0.isVisible && $0.title == tr("Настроить панель", "Customize panel")
        }), let editor = editorWindow.contentView else {
            throw NSError(domain: "NavigationEditorPreview", code: 1)
        }
        // The hosting view is transparent; flatten against the actual window
        // background so PNG viewers do not display its low-alpha fills as white.
        // This preserves the real window appearance rather than forcing a theme.
        var editorBackground = NSColor.windowBackgroundColor.cgColor
        editorWindow.effectiveAppearance.performAsCurrentDrawingAppearance {
            editorBackground = editorWindow.backgroundColor.cgColor
        }
        try captureNative(editor, name: "navigation-editor", background: editorBackground)
        editorWindow.close()
        weather.stop()
        let monitor = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true }, read: { true }, stop: { false })
        monitor.update(active: true)
        monitor.stopRecording()
        for _ in 0..<100 where monitor.error == nil { await Task.yield() }
        try render(CompactRecordingControls(recording: monitor, coreSize: CGSize(width: 197, height: 32)),
                   size: CGSize(width: 344, height: 32), name: "recording-controls")
        monitor.update(active: false, finished: false); monitor.stop()
        print("Rendered audit previews: \(destination.path)")
    }
}
