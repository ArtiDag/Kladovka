import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum PanelNavigationKey {
    static let tabs = "panelNavigation.tabs.v1"
    static let actions = "panelNavigation.actions.v1"
    static let hidden = "panelNavigation.hidden.v1"
    static let dragType = UTType(exportedAs: "app.notchhub.panel-navigation-item", conformingTo: .data)
}

enum PanelNavigationItem: String, CaseIterable, Identifiable {
    case home, shelf, monitor, calendar, notes, quick, mail, awake, timer

    var id: String { rawValue }
    var isTab: Bool { tab != nil }
    var canHide: Bool { self != .home }
    var tab: PanelTab? {
        switch self {
        case .home: return .home
        case .shelf: return .shelf
        case .monitor: return .monitor
        case .calendar: return .calendar
        case .notes: return .notes
        case .quick: return .quick
        default: return nil
        }
    }
    var title: String {
        switch self {
        case .home: return tr("Главная", "Home")
        case .shelf: return tr("Полка", "Shelf")
        case .monitor: return tr("Монитор", "Monitor")
        case .calendar: return tr("Календарь", "Calendar")
        case .notes: return tr("Заметки", "Notes")
        case .quick: return tr("Инструменты", "Tools")
        case .mail: return tr("Почта", "Mail")
        case .awake: return tr("Не выключать экран", "Keep display awake")
        case .timer: return tr("Таймер", "Timer")
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house"
        case .shelf: return "tray"
        case .monitor: return "speedometer"
        case .calendar: return "calendar"
        case .notes: return "square.and.pencil"
        case .quick: return "square.grid.2x2"
        case .mail: return "envelope"
        case .awake: return "cup.and.saucer"
        case .timer: return "timer"
        }
    }
}

/// A small, versioned preference model shared by the header and its independent editor.
@MainActor
final class PanelNavigationPreferences: ObservableObject {
    static let shared = PanelNavigationPreferences()
    static let defaultTabs: [PanelNavigationItem] = [.home, .shelf, .monitor, .calendar, .notes, .quick]
    static let defaultActions: [PanelNavigationItem] = [.mail, .awake, .timer]

    @Published private(set) var tabs: [PanelNavigationItem]
    @Published private(set) var actions: [PanelNavigationItem]
    @Published private(set) var hidden: Set<PanelNavigationItem>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tabs = Self.validOrder(defaults.stringArray(forKey: PanelNavigationKey.tabs), fallback: Self.defaultTabs)
        actions = Self.validOrder(defaults.stringArray(forKey: PanelNavigationKey.actions), fallback: Self.defaultActions)
        hidden = Set((defaults.stringArray(forKey: PanelNavigationKey.hidden) ?? [])
            .compactMap(PanelNavigationItem.init(rawValue:)).filter(\.canHide))
    }

    private static func validOrder(_ saved: [String]?, fallback: [PanelNavigationItem]) -> [PanelNavigationItem] {
        var result: [PanelNavigationItem] = []
        for raw in saved ?? [] {
            if let item = PanelNavigationItem(rawValue: raw), fallback.contains(item), !result.contains(item) {
                result.append(item)
            }
        }
        // Новый значок встаёт рядом с тем, после которого задуман, а не в конец.
        for (i, item) in fallback.enumerated() where !result.contains(item) {
            let previous = fallback[..<i].last { result.contains($0) }.flatMap { result.firstIndex(of: $0) }
            if saved == nil || previous == nil { result.append(item) } else { result.insert(item, at: previous! + 1) }
        }
        return result
    }

    func setVisible(_ visible: Bool, item: PanelNavigationItem) {
        guard item.canHide else { return }
        if visible { hidden.remove(item) } else { hidden.insert(item) }
        save()
    }

    func move(_ item: PanelNavigationItem, to target: PanelNavigationItem) {
        guard item != target, item.isTab == target.isTab else { return }
        var order = item.isTab ? tabs : actions
        guard let from = order.firstIndex(of: item), let to = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        order.insert(item, at: to)
        if item.isTab { tabs = order } else { actions = order }
        save()
    }

    func reset() {
        tabs = Self.defaultTabs
        actions = Self.defaultActions
        hidden = []
        save()
    }

    private func save() {
        defaults.set(tabs.map(\.rawValue), forKey: PanelNavigationKey.tabs)
        defaults.set(actions.map(\.rawValue), forKey: PanelNavigationKey.actions)
        defaults.set(hidden.map(\.rawValue).sorted(), forKey: PanelNavigationKey.hidden)
    }
}

struct ExpandedHeader: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var preferences = PanelNavigationPreferences.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tabs: [PanelNavigationItem] {
        // A file drop or meeting shortcut can open an otherwise hidden section.
        preferences.tabs.filter { !preferences.hidden.contains($0) || $0.tab == model.tab }
    }
    private var actions: [PanelNavigationItem] {
        preferences.actions.filter { item in
            if item == .mail && !MailButton.isNeeded(model.mail) { return false }
            return !preferences.hidden.contains(item)
                || (item == .awake && model.stayAwake.isActive)
                || (item == .timer && model.timer.isRunning)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let center = model.geometry.hasNotch ? model.geometry.notchWidth + 12 : 24
            let rightCount = actions.count + 1
            let timerExtra = actions.contains(.timer) && model.timer.isRunning
                ? PanelHeaderMetrics.runningTimerWidth - PanelHeaderMetrics.slot : 0
            let rightWidth = CGFloat(rightCount) * PanelHeaderMetrics.slot
                + CGFloat(max(0, rightCount - 1)) * PanelHeaderMetrics.spacing + timerExtra
            let leftWidth = CGFloat(tabs.count) * PanelHeaderMetrics.slot
                + CGFloat(max(0, tabs.count - 1)) * PanelHeaderMetrics.spacing
            // Only a running timer adds width. Both groups otherwise share the
            // same slots and spacing; the camera exclusion zone stays intact.
            let compact = max(leftWidth, rightWidth) > (geometry.size.width - center) / 2
            let slot = compact ? PanelHeaderMetrics.compactSlot : PanelHeaderMetrics.slot
            let gap = compact ? PanelHeaderMetrics.compactSpacing : PanelHeaderMetrics.spacing
            HStack(spacing: 0) {
                HStack(spacing: gap) {
                    ForEach(tabs) { item in
                        if let tab = item.tab {
                            TabButton(symbol: item.symbol, title: item.title, active: model.tab == tab,
                                      badge: item == .shelf ? model.shelf.items.count : item == .notes ? model.quick.notes.unseen : 0) {
                                select(tab)
                                // A narrower destination must not dismiss itself
                                // while the pointer is still at the old tab position.
                                model.onToggleRequest?(true)
                                if tab == .quick || tab == .notes { model.focusQuickInput() }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: center).accessibilityHidden(true)
                HStack(spacing: gap) {
                    ForEach(actions) { item in utility(item, slot: slot) }
                    Button { model.onOpenSettings?() } label: {
                        PanelHeaderIcon("gearshape")
                    }
                        .buttonStyle(PressStyle())
                        .help(tr("Настройки · правый клик — настроить панель", "Settings · right-click to customize the panel"))
                        .accessibilityLabel(tr("Настройки", "Settings"))
                        .contextMenu { panelMenu }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .environment(\.panelHeaderSlotWidth, slot)
            .frame(height: geometry.size.height)
        }
        .padding(.horizontal, 19)   // рисунок крайнего значка встаёт на линию содержимого
        .contentShape(Rectangle())
        .contextMenu { panelMenu }
        .onChange(of: preferences.hidden) { hidden in
            if let current = preferences.tabs.first(where: { $0.tab == model.tab }), hidden.contains(current) {
                select(.home)
            }
        }
    }

    @ViewBuilder private func utility(_ item: PanelNavigationItem, slot: CGFloat) -> some View {
        switch item {
        case .mail: MailButton(model: model, mail: model.mail, pause: model.mailPause).frame(width: slot)
        case .awake: HeaderStayAwake(service: model.stayAwake).frame(width: slot)
        case .timer:
            HeaderTimer(timer: model.timer)
                .frame(width: model.timer.isRunning ? PanelHeaderMetrics.runningTimerWidth : slot)
        default: EmptyView()
        }
    }

    @ViewBuilder private var panelMenu: some View {
        Button(tr("Настроить панель…", "Customize panel…")) {
            PanelCustomizationWindow.shared.show()
        }
        Button(tr("Включить режим показа", "Start presentation mode")) { model.onTogglePresentation?() }
    }

    private func select(_ tab: PanelTab) {
        if tab != .shelf { model.clearShelfReveal() }
        withAnimation(reduceMotion ? nil : NotchController.open) { model.tab = tab }
    }
}

@MainActor
final class PanelCustomizationWindow {
    static let shared = PanelCustomizationWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 456, height: 590),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = SettingsDesign.windowNSColor
            window.contentView = NSHostingView(rootView: PanelNavigationEditor { [weak self] in self?.window?.close() })
            window.center()
            self.window = window
        }
        window?.title = tr("Настроить панель", "Customize panel")
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct PanelNavigationEditor: View {
    @ObservedObject private var preferences = PanelNavigationPreferences.shared
    @AppStorage(Prefs.language) private var language = "auto"
    @StateObject private var dragged = Box<PanelNavigationItem?>(nil)
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(tr("Расположи элементы как удобно", "Arrange the panel your way"))
                        .font(SettingsDesign.title)
                    Text(tr("Перетаскивай строки внутри группы или используй стрелки. Выключатель скрывает значок; изменения сохраняются сразу.",
                            "Drag rows within each group or use the arrows. Turn a switch off to hide its icon. Changes save immediately."))
                        .font(SettingsDesign.help).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                    group(tr("Разделы слева", "Sections on the left"), items: preferences.tabs)
                    group(tr("Действия справа", "Actions on the right"), items: preferences.actions)
                    Text(tr("Главная и настройки всегда доступны. Активные таймер, режим «Не выключать экран» и кнопка остановки записи остаются видимыми.",
                            "Home and Settings are always available. A running timer, active Keep Display Awake, and the recording stop button stay visible."))
                        .font(SettingsDesign.help).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.trailing, 2)
            }
            .scrollIndicators(.visible)
            HStack {
                Button(tr("Сбросить порядок и видимость", "Reset order and visibility")) { preferences.reset() }.buttonStyle(GlassButtonStyle())
                Spacer()
                Button(tr("Готово", "Done"), action: close).buttonStyle(SilverButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 456, height: 590)
        .overlayScrollbars()
        .id(language)
    }

    private func group(_ title: String, items: [PanelNavigationItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: TextSize.body, weight: .semibold))
            VStack(spacing: 1) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    PanelNavigationEditorRow(item: item,
                        visible: !preferences.hidden.contains(item),
                        canMoveUp: index > 0, canMoveDown: index < items.count - 1,
                        setVisible: { preferences.setVisible($0, item: item) },
                        moveUp: { if index > 0 { preferences.move(item, to: items[index - 1]) } },
                        moveDown: { if index + 1 < items.count { preferences.move(item, to: items[index + 1]) } },
                        dragged: $dragged.value,
                        drop: { source in preferences.move(source, to: item) })
                }
            }
            .background(RoundedRectangle(cornerRadius: Radius.medium).fill(Color.primary.opacity(0.04)))
        }
    }
}

private struct PanelNavigationEditorRow: View {
    let item: PanelNavigationItem
    let visible: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let setVisible: (Bool) -> Void
    let moveUp: () -> Void
    let moveDown: () -> Void
    @Binding var dragged: PanelNavigationItem?
    let drop: (PanelNavigationItem) -> Void
    @StateObject private var targeted = Box(false)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            PanelHeaderIcon(item.symbol).frame(width: 20).accessibilityHidden(true)   // тот же рисунок, что в шапке
            Text(item.title).lineLimit(1)
            Spacer(minLength: 8)
            moveButton("chevron.up", title: tr("Выше: ", "Move up: ") + item.title, enabled: canMoveUp, action: moveUp)
            moveButton("chevron.down", title: tr("Ниже: ", "Move down: ") + item.title, enabled: canMoveDown, action: moveDown)
            Toggle(item.title, isOn: Binding(get: { visible }, set: setVisible))
                .labelsHidden().toggleStyle(SilverSwitch())
                .disabled(!item.canHide)
                .help(item.canHide ? tr("Показывать в панели", "Show in panel") : tr("Главная всегда доступна", "Home is always available"))
                .accessibilityLabel(tr("Показывать: ", "Show: ") + item.title)
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: Radius.small).fill(targeted.value && dragged?.isTab == item.isTab ? Theme.fillStrong : .clear))
        .contentShape(Rectangle())
        .onDrag {
            dragged = item
            return NSItemProvider(item: item.rawValue as NSString, typeIdentifier: PanelNavigationKey.dragType.identifier)
        }
        .onDrop(of: [PanelNavigationKey.dragType.identifier], isTargeted: $targeted.value) { _ in
            guard let source = dragged, source.isTab == item.isTab else { return false }
            drop(source)
            dragged = nil
            return true
        }
    }

    private func moveButton(_ symbol: String, title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: TextSize.mini, weight: .semibold)).frame(width: 22, height: 24)
        }
        .buttonStyle(.borderless).disabled(!enabled).help(title).accessibilityLabel(title)
    }
}
