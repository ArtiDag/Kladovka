import AppKit
import SwiftUI

// MARK: - Очистка диска

/// Что можно убрать: кэш программы (папка в ~/Library/Caches) или старые загрузки.
struct CleanItem: Identifiable, Equatable {
    let id: String          // путь
    let title: String
    let detail: String
    let size: UInt64
    let urls: [URL]
    let inUse: Bool         // программа запущена — её кэш не трогаем
    let defaultOn: Bool
}

/// Только в Корзину — ничего не удаляется насовсем, всё можно вернуть.
/// Системные кэши (com.apple.*) не трогаем, кэш запущенных программ — тоже.
enum Cleanup {
    static func scan(running: [(id: String, name: String)]) -> (items: [CleanItem], trash: UInt64?) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var items: [CleanItem] = []

        let caches = home.appendingPathComponent("Library/Caches")
        for dir in (try? fm.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? [] {
            let folder = dir.lastPathComponent
            guard !folder.hasPrefix("com.apple."), !folder.hasPrefix(".") else { continue }
            let size = size(of: dir)
            guard size >= 5_000_000 else { continue }
            let app = appName(folder)
            let inUse = cacheIsInUse(dir, running: running)
            items.append(CleanItem(id: dir.path, title: app ?? folder,
                                   detail: inUse ? tr("программа запущена — закрой её", "app is running — quit it first") : tr("кэш программы", "app cache"),
                                   size: size, urls: [dir], inUse: inUse, defaultOn: true))
        }
        items.sort { $0.size > $1.size }
        items = Array(items.prefix(14))

        // Загрузки старше 30 дней — по умолчанию не отмечены: там могут быть нужные файлы.
        let downloads = home.appendingPathComponent("Downloads")
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .contentModificationDateKey]
        var old: [URL] = []
        var oldSize: UInt64 = 0
        for f in (try? fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? [] {
            let v = try? f.resourceValues(forKeys: keys)
            guard let d = v?.addedToDirectoryDate ?? v?.contentModificationDate, d < cutoff else { continue }
            old.append(f)
            oldSize += size(of: f)
        }
        if oldSize > 0 {
            items.insert(CleanItem(id: downloads.path, title: tr("Старые загрузки", "Old downloads"),
                                   detail: tr("\(old.count) \(filesRu(old.count)) старше 30 дней", "\(old.count) files older than 30 days"),
                                   size: oldSize, urls: old, inUse: false, defaultOn: false), at: 0)
        }

        let trash = home.appendingPathComponent(".Trash")
        let trashSize = fm.isReadableFile(atPath: trash.path) ? size(of: trash) : nil
        return (items, trashSize)
    }

    struct MoveResult {
        var moved: [URL: UInt64] = [:]
        var failed: Set<URL> = []
        var movedSize: UInt64 { moved.values.reduce(0, +) }
    }

    static func cacheIsInUse(_ url: URL, running: [(id: String, name: String)]) -> Bool {
        let cacheRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        guard url.deletingLastPathComponent().standardizedFileURL == cacheRoot.standardizedFileURL else { return false }
        let folder = url.lastPathComponent
        let app = appName(folder)
        return running.contains { r in
            r.id == folder || (!r.name.isEmpty && (r.name.localizedCaseInsensitiveContains(folder)
                || folder.localizedCaseInsensitiveContains(r.name) || app == r.name))
        }
    }

    static func moveToTrash(_ urls: [URL],
                            running: () -> [(id: String, name: String)] = {
                                NSWorkspace.shared.runningApplications.map { ($0.bundleIdentifier ?? "", $0.localizedName ?? "") }
                            },
                            move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> MoveResult {
        var result = MoveResult()
        for u in Set(urls) {
            // Программа могла запуститься уже после сканирования.
            guard !cacheIsInUse(u, running: running()) else { result.failed.insert(u); continue }
            let bytes = size(of: u)
            do { try move(u); result.moved[u] = bytes }
            catch { result.failed.insert(u) }
        }
        return result
    }

    static func size(of url: URL) -> UInt64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return UInt64((try? url.resourceValues(forKeys: keys).totalFileAllocatedSize) ?? 0) }
        var total: UInt64 = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true })
        while let f = e?.nextObject() as? URL {
            if let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true { total += UInt64(v.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// `com.tinyspeck.slackmacgap` → «Slack», если программа установлена.
    private static func appName(_ folder: String) -> String? {
        guard folder.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: folder) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// «1 файл», «3 файла», «5 файлов».
    static func filesRu(_ n: Int) -> String {
        let d = n % 10, dd = n % 100
        if d == 1 && dd != 11 { return "файл" }
        if (2...4).contains(d) && !(12...14).contains(dd) { return "файла" }
        return "файлов"
    }
}

@MainActor
final class Cleaner: ObservableObject {
    @Published private(set) var items: [CleanItem] = []
    @Published private(set) var trash: UInt64?
    @Published private(set) var scanning = false
    @Published private(set) var cleaning = false
    @Published private(set) var result: String?
    @Published var selected: Set<String> = []
    @Published var confirming = false

    init(items: [CleanItem] = [], trash: UInt64? = nil) {
        self.items = items
        self.trash = trash
    }

    var chosen: [CleanItem] { items.filter { selected.contains($0.id) && !$0.inUse } }
    var chosenSize: UInt64 { chosen.reduce(0) { $0 + $1.size } }

    func scan() {
        guard !scanning, !cleaning else { return }
        scanning = true
        confirming = false
        let running = NSWorkspace.shared.runningApplications.map { (id: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "") }
        Task {
            let r = await Shell.background { Cleanup.scan(running: running) }
            items = r.items
            trash = r.trash
            selected = Set(r.items.filter { $0.defaultOn && !$0.inUse }.map(\.id))
            scanning = false
        }
    }

    func toggle(_ item: CleanItem) {
        guard !item.inUse, !cleaning else { return }
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
        confirming = false
    }

    func clean() {
        guard !cleaning, !scanning, !chosen.isEmpty else { return }
        let picked = chosen
        confirming = false
        cleaning = true
        Task {
            let outcome = await Shell.background { Cleanup.moveToTrash(picked.flatMap(\.urls)) }
            apply(outcome)
            cleaning = false
        }
    }

    func apply(_ outcome: Cleanup.MoveResult) {
        items = items.compactMap { item in
            let remaining = item.urls.filter { outcome.moved[$0] == nil }
            guard !remaining.isEmpty else { selected.remove(item.id); return nil }
            let movedSize = item.urls.reduce(UInt64(0)) { $0 + (outcome.moved[$1] ?? 0) }
            return CleanItem(id: item.id, title: item.title, detail: item.detail,
                             size: item.size.subtracting(movedSize), urls: remaining,
                             inUse: item.inUse, defaultOn: item.defaultOn)
        }
        if let current = trash { trash = current + outcome.movedSize }
        result = outcome.failed.isEmpty
            ? tr("В Корзине \(diskText(outcome.movedSize)). Место освободится, когда очистишь Корзину.", "\(diskText(outcome.movedSize)) moved to Trash. Empty the Trash to free the space.")
            : tr("Перемещено: \(outcome.moved.count), не получилось: \(outcome.failed.count) — заняты или нет доступа. Их можно попробовать снова.", "Moved: \(outcome.moved.count), failed: \(outcome.failed.count) — in use or access denied. You can retry them.")
    }

}

struct CleanupView: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(tr("Очистка диска", "Disk cleanup")).font(.system(size: TextSize.body, weight: .semibold))
                Spacer()
                Button { cleaner.scan() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: TextSize.mini, weight: .semibold)).foregroundStyle(.secondary)
                }
                .buttonStyle(PressStyle()).disabled(cleaner.scanning || cleaner.cleaning)
            }
            if cleaner.scanning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(tr("Считаю, что можно убрать…", "Looking for what can go…")).font(.system(size: TextSize.small)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            } else if cleaner.items.isEmpty {
                Text(tr("Убирать нечего — кэш программ меньше 5 МБ, старых загрузок нет.", "Nothing to clean up."))
                    .font(.system(size: TextSize.small)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ThinScrollView(axis: .vertical) {
                    VStack(alignment: .leading, spacing: 1) {
                        // Сначала то, что можно убрать сейчас.
                        ForEach(cleaner.items.filter { !$0.inUse }) { row($0) }
                        let busy = cleaner.items.filter(\.inUse)
                        if !busy.isEmpty {
                            Text(tr("Сейчас открыты, закрой, чтобы очистить", "Open now, quit them to clean up"))
                                .font(.system(size: TextSize.small, weight: .medium)).foregroundStyle(Theme.tertiary)
                                .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
                            ForEach(busy) { row($0) }
                        }
                    }
                        .padding(.bottom, 6)
                }
            }
            if cleaner.cleaning {
                ProgressView().controlSize(.small)
            }
            if let r = cleaner.result {
                Text(r).font(.system(size: TextSize.small)).foregroundStyle(Theme.green)
            } else if let t = cleaner.trash, t > 0 {
                Text(tr("В Корзине уже \(diskText(t)) — очисти её в Finder, чтобы освободить место.", "\(diskText(t)) already in the Trash — empty it in Finder to free the space."))
                    .font(.system(size: TextSize.small)).foregroundStyle(.secondary)
            }
            footer
        }
        .onAppear { if cleaner.items.isEmpty, cleaner.result == nil { cleaner.scan() } }
    }

    private func row(_ item: CleanItem) -> some View {
        let on = cleaner.selected.contains(item.id) && !item.inUse
        return HStack(spacing: 8) {
            Image(systemName: item.inUse ? "lock.fill" : (on ? "checkmark.circle.fill" : "circle"))
                .font(.system(size: TextSize.body))
                .foregroundStyle(item.inUse ? Theme.disabled : (on ? Theme.silver : Theme.tertiary))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).font(.system(size: TextSize.small, weight: .medium)).lineLimit(1)
                if !item.inUse { Text(item.detail).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            Text(diskText(item.size)).font(.system(size: TextSize.small)).monospacedDigit()
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .opacity(item.inUse ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture { cleaner.toggle(item) }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if cleaner.confirming {
                Text(tr("Переместить \(cleaner.chosen.count) в Корзину?", "Move \(cleaner.chosen.count) to Trash?")).font(.system(size: TextSize.small))
                Spacer()
                Button(tr("Отмена", "Cancel")) { cleaner.confirming = false }.buttonStyle(GlassButtonStyle())
                Button(tr("Да, в Корзину", "Yes, move")) { cleaner.clean() }.buttonStyle(DangerButtonStyle())
            } else {
                Text(tr("Выбрано: \(diskText(cleaner.chosenSize))", "Selected: \(diskText(cleaner.chosenSize))"))
                    .font(.system(size: TextSize.small)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(tr("В Корзину", "Move to Trash")) { cleaner.confirming = true }
                    .buttonStyle(SilverButtonStyle()).disabled(cleaner.chosenSize == 0)
            }
        }
        .disabled(cleaner.scanning || cleaner.cleaning)
    }
}
