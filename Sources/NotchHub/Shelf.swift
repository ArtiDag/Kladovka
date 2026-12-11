import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Полка: файлы, перетащенные в чёлку. Хранятся ссылки, сами файлы остаются на месте.
@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [URL] = []
    /// Выделенные ⌘-кликом плитки: тащить можно сразу несколько.
    @Published private(set) var selection: Set<URL> = []
    /// Файл тащат с полки наружу — чёлка в это время не сворачивается.
    @Published private(set) var isDraggingOut = false
    var onDragEnded: (@MainActor () -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let paths = defaults.stringArray(forKey: Prefs.shelfItems) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ urls: [URL], atFront: Bool = false) {
        var seen = Set(items)
        let added = urls.filter { $0.isFileURL && seen.insert($0).inserted }
        guard !added.isEmpty else { return }
        if atFront { items.insert(contentsOf: added, at: 0) }
        else { items.append(contentsOf: added) }
        save()
    }

    /// Slot is measured before removing the dragged items from the row.
    func reorder(_ urls: [URL], at slot: Int) -> Bool {
        let moving = Set(urls)
        guard !moving.isEmpty, (0...items.count).contains(slot), moving.isSubset(of: Set(items)) else { return false }
        let group = items.filter { moving.contains($0) }
        let index = items.prefix(slot).count { !moving.contains($0) }
        var reordered = items.filter { !moving.contains($0) }
        reordered.insert(contentsOf: group, at: index)
        if reordered != items { items = reordered; save() }
        return true
    }

    /// Порядок выделенных файлов — как на полке: перетаскиваются именно в этом порядке.
    func selectedInOrder() -> [URL] { items.filter { selection.contains($0) } }

    /// Выделенных больше одного и этот файл среди них — тащим всю группу, иначе одну плитку.
    func dragURLs(_ url: URL) -> [URL] {
        selection.count > 1 && selection.contains(url) ? selectedInOrder() : [url]
    }

    func toggleSelection(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        selection.remove(url)
        save()
    }

    func clear() {
        items = []
        selection = []
        save()
    }

    func dragBegan() { isDraggingOut = true }

    /// Файл забрали (положили на Рабочий стол, в папку, в мессенджер) — убираем его с полки.
    func dragEnded(_ urls: [URL], operation: NSDragOperation) {
        isDraggingOut = false
        let removed = Set(urls.filter { !operation.isEmpty || !FileManager.default.fileExists(atPath: $0.path) })
        items.removeAll { removed.contains($0) }
        selection.subtract(removed)
        save()
        onDragEnded?()
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func airDrop(_ urls: [URL]) {
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
    }

    private func save() {
        defaults.set(items.map(\.path), forKey: Prefs.shelfItems)
    }
}

enum ShelfImage {
    static func supports(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    static func thumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 132]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @MainActor
    static func copy(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { return false }
        let png: Data
        if CGImageSourceGetType(source) as String? == UTType.png.identifier {
            guard let data = try? Data(contentsOf: url) else { return false }
            png = data
        } else {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return false }
            CGImageDestinationAddImageFromSource(destination, source, 0, nil)
            guard CGImageDestinationFinalize(destination) else { return false }
            png = data as Data
        }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
