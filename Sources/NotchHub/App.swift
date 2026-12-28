import AppKit
import ServiceManagement
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // без иконки в Dock
        app.mainMenu = editMenu()
        // Установщик обновления просит закрыться сигналом. Уходим как обычно, а не обрываемся на полуслове.
        signal(SIGTERM, SIG_IGN)
        let quit = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        quit.setEventHandler { NSApp.terminate(nil) }
        quit.resume()
        withExtendedLifetime(quit) { app.run() }
    }

    /// Меню не видно (иконки в Dock нет), но без него в полях ввода не работают ⌘C, ⌘V, ⌘X, ⌘A и ⌘Z.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let menu = NSMenu(), app = NSMenuItem(), item = NSMenuItem()
        app.submenu = NSMenu()
        item.submenu = edit
        menu.addItem(app); menu.addItem(item)
        return menu
    }

    private let hotkeys = HotkeyCommand.allCases.map(GlobalHotkey.init)
    private var model: AppModel!
    private var notch: NotchController!
    private var wheel: WheelController!
    private var lockScreen: LockScreenController!
    private let presentationDesktop = PresentationDesktop()
    private let conversionWindows = ConversionProgressWindows()
    private let fileEditWindow = FileEditWindow()
    private var sessionLocked = false
    private var statusItem: NSStatusItem?
    private var observers: [NSObjectProtocol] = []
    private var pendingDefaults = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Уже запущена копия (другая папка, тот же bundle id) — вторая панель над чёлкой не нужна.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let running = others.first {
            running.activate()
            Log.write("Вторая копия завершилась: уже запущена pid \(running.processIdentifier)")
            NSApp.terminate(nil)
            return
        }
        let firstRun = Prefs.isFirstRun()
        Prefs.register()
        NotesStore.backup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Kladovka").appendingPathComponent("notes.json")   // у каждой копии своя папка
        model = AppModel()
        model.converter.onAnchoredJob = { [weak self] job, point in
            self?.conversionWindows.track(job, at: point, reveal: AppModel.reveal)
        }
        model.converter.onChooseVideoEdit = { [weak self] tool, url, point in
            guard let self, !self.model.captureOverlaysHidden, !self.sessionLocked else { return }
            self.fileEditWindow.show(tool, url: url, at: point) { [weak self] edit in
                self?.model.converter.run(tool.action, [url], videoEdit: edit, at: point ?? NSEvent.mouseLocation)
            }
        }
        model.converter.onChooseRotation = { [weak self] files, point in
            guard let self, !self.model.captureOverlaysHidden, !self.sessionLocked else { return }
            self.fileEditWindow.showRotation(files, at: point) { [weak self] rotation in
                self?.model.converter.run(ImageRotation.action, files, rotation: rotation, at: point ?? NSEvent.mouseLocation)
            }
        }
        model.stayAwake.applyStartupPreference()
        if Prefs.watchesScreenshots { model.screenshots.start() }
        notch = NotchController(model: model)
        model.onOpenSettings = { [weak self] in self?.openSettings() }
        model.onTogglePresentation = { [weak self] in self?.togglePresentation() }
        model.onCaptureVisibilityChanged = { [weak self] in self?.refreshCaptureSurfaces() }
        model.recording.onFinished = { [weak self] in self?.setPresentation(false) }
        notch.show()
        lockScreen = LockScreenController(model: model)
        lockScreen.onLockChanged = { [weak self] locked in
            guard let self else { return }
            self.sessionLocked = locked
            self.notch.setSessionLocked(locked)
            self.wheel?.setSessionLocked(locked)
            self.refreshConversionVisibility()
        }
        model.onPreviewLockScreen = { [weak self] in self?.lockScreen.showPreview() }
        // ffmpeg опрашиваем заранее, в фоне: иначе первое открытие зон ждёт, пока он запустится
        Task.detached(priority: .utility) { Converter.loadEncoders() }
        wheel = WheelController()
        wheel.onRun = { [weak self] action, urls, point in self?.model.converter.run(action, urls, at: point) }
        wheel.hintHidden = { [weak self] in self?.model.isExpanded == true }   // над чёлкой выбирают из зон, а не из колеса
        wheel.start()
        lockScreen.start()
        setupStatusItem()
        for hotkey in hotkeys { hotkey.onPress = { [weak self] in self?.hotkeyPressed(hotkey.command) } }
        registerHotkeys()
        UpdateChecker.shared.onNew = { [weak self] version in
            guard let self, !self.sessionLocked else { return false }
            return self.model.announceUpdate(version) { UpdateChecker.shared.openPage() }
        }
        UpdateChecker.shared.start()

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.notch.reposition()
                self.lockScreen.refresh()
                if self.model.presentationActive { self.presentationDesktop.show() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.defaultsChanged() }
        })
        if firstRun { WelcomeWindowController.shared.show(model: model) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        presentationDesktop.hide()
        lockScreen?.stop()
        model?.stayAwake.stop()
        model?.media.stop()
        model?.downloads.stop()
        model?.screenshots.stop()
        model?.recording.stop()
        model?.quick.notes.stop()
        hotkeys.forEach { $0.unregister() }
    }

    private func defaultsChanged() {
        guard !pendingDefaults else { return }
        pendingDefaults = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.pendingDefaults = false
                self.updateStatusItem()   // язык мог смениться
                self.registerHotkeys()
                self.notch.checkFullscreen()
                self.model.objectWillChange.send()       // optional rows and panel height change together
                self.lockScreen.refresh()
                self.model.recording.refresh()
                if Prefs.watchesScreenshots { self.model.screenshots.start() }
                else { self.model.screenshots.stop() }
            }
        }
    }

    private func registerHotkeys() {
        let wanted = HotkeyCommand.assigned()
        for hotkey in hotkeys where hotkey.current != wanted[hotkey.command] { hotkey.unregister() }   // сочетания могли поменяться местами
        let refused = Set(hotkeys.filter { !$0.set(wanted[$0.command]) }.map(\.command))
        if HotkeyStatus.shared.refused != refused { HotkeyStatus.shared.refused = refused }
    }

    private func hotkeyPressed(_ command: HotkeyCommand) {
        guard !notch.ignoresShortcuts else { return }
        let open: PanelTab = command == .notes ? .notes : .quick
        switch command {
        case .expand: notch.hotkeyPressed()
        case .notes, .tools:
            if model.isExpanded, model.tab == open { notch.setExpanded(false, pinned: false) }
            else if command == .notes { model.openQuickInput(.notes) }
            else { model.openQuickInput() }
        }
    }

    // MARK: Строка меню

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarBrandIcon.makeImage()
        item.button?.toolTip = tr("Кладовка", "Kladovka")
        item.button?.setAccessibilityLabel(tr("Кладовка", "Kladovka"))
        statusItem = item
        updateStatusItem()
    }

    private func updateStatusItem() {
        statusItem?.menu = makeMenu()
        // Always keep the off switch reachable during a presentation.
        statusItem?.isVisible = model.presentationActive || Prefs.bool(Prefs.showMenuBarIcon)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        if !model.captureOverlaysHidden {
            menu.addItem(NSMenuItem(title: tr("Развернуть чёлку", "Expand notch"), action: #selector(toggleNotch), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: tr("Заметки", "Notes"), action: #selector(openNotes), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: tr("Калькулятор и переводчик", "Calculator and translator"), action: #selector(openQuick), keyEquivalent: ""))
        }
        let presentationTitle = model.presentationActive ? tr("Завершить режим показа", "End presentation mode")
            : tr("Включить режим показа", "Start presentation mode")
        let presentation = NSMenuItem(title: presentationTitle, action: #selector(togglePresentation), keyEquivalent: "")
        presentation.state = model.presentationActive ? .on : .off
        menu.addItem(presentation)
        menu.addItem(NSMenuItem(title: tr("Настройки…", "Settings…"), action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: tr("Предпросмотр экрана блокировки", "Preview lock screen cards"), action: #selector(previewLockScreen), keyEquivalent: ""))
        let login = NSMenuItem(title: tr("Запускать при входе", "Launch at Login"), action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: tr("Выйти из Кладовки", "Quit Kladovka"), action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        return menu
    }

    @objc private func toggleNotch() { notch.setExpanded(!model.isExpanded, pinned: true) }
    @objc private func openNotes() { model.openQuickInput(.notes) }
    @objc private func openQuick() { model.openQuickInput() }
    @objc private func togglePresentation() { setPresentation(!model.presentationActive) }
    @objc private func openSettings() { SettingsWindowController.shared.show(model: model) }
    @objc private func previewLockScreen() { lockScreen.showPreview() }
    @objc private func quit() { NSApp.terminate(nil) }

    private func setPresentation(_ active: Bool) {
        guard model.presentationActive != active else { return }
        model.presentationActive = active
        if active { presentationDesktop.show() }
        else { presentationDesktop.hide() }
        refreshCaptureSurfaces()
    }

    private func refreshCaptureSurfaces() {
        notch.refreshSurfaceVisibility()
        wheel.setCaptureHidden(model.captureOverlaysHidden)
        refreshConversionVisibility()
        lockScreen.refresh()
        updateStatusItem()
    }

    private func refreshConversionVisibility() {
        let hidden = sessionLocked || model.captureOverlaysHidden
        conversionWindows.setHidden(hidden)
        fileEditWindow.setHidden(hidden)
    }

    @objc private func toggleLogin() {
        let s = SMAppService.mainApp
        do {
            if s.status == .enabled {
                try s.unregister()
                UserDefaults.standard.set(false, forKey: Prefs.stayAwakeAtLaunch)
            } else { try s.register() }
            if s.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            NSAlert(error: error).runModal()
        }
        statusItem?.menu = makeMenu()
    }
}
