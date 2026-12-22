import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: ClipboardStore!
    private var monitor: ClipboardMonitor!
    private var panelController: PanelController!
    private var settingsController: SettingsController!
    private var hotKeyController: HotKeyController!
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        store = ClipboardStore()
        if store.settings.searchOCRContent {
            store.ensureOCRCacheLoaded()
            store.backfillOCRIfNeeded()
        }
        monitor = ClipboardMonitor(store: store)
        hotKeyController = HotKeyController { [weak self] in
            self?.panelController.toggle()
        }
        hotKeyController.register(store.settings.customHotKey)
        settingsController = SettingsController(
            store: store,
            onHotKeyChange: { [weak self] hotKey in
                self?.hotKeyController.register(hotKey)
            },
            onIconChange: { [weak self] iconStyle in
                self?.applyMenuBarIcon(iconStyle)
            },
            onShowPanel: { [weak self] in
                self?.panelController.show()
            },
            onOpenStorage: {
                let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("ClipboardLite", isDirectory: true)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        )
        panelController = PanelController(store: store, monitor: monitor) { [weak self] in
            self?.settingsController.show()
        }
        monitor.start()
        setupStatusItem()
        setupMainMenu()

        if CommandLine.arguments.contains("--show-panel") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                self.panelController.show()
                if let index = CommandLine.arguments.firstIndex(of: "--hide-panel-after-ms"),
                   index + 1 < CommandLine.arguments.count,
                   let ms = UInt64(CommandLine.arguments[index + 1]) {
                    try? await Task.sleep(nanoseconds: ms * 1_000_000)
                    self.panelController.hide()
                }
            }
        } else if CommandLine.arguments.contains("--show-settings") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                self.settingsController.show()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "退出 ClipboardLite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        applyMenuBarIcon(store.settings.menuBarIconStyle)

        let menu = NSMenu()
        menu.addItem(menuItem(title: "打开面板", action: #selector(showPanel), keyEquivalent: ""))
        menu.addItem(menuItem(title: "设置", action: #selector(showSettings), keyEquivalent: ","))
        menu.addItem(menuItem(title: "清理历史记录...", action: #selector(showSettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(menuItem(title: "退出", action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func showPanel() {
        panelController.show()
    }

    @objc private func showSettings() {
        settingsController.show()
    }

    @objc private func quit() {
        hotKeyController.unregister()
        NSApp.terminate(nil)
    }

    private func applyMenuBarIcon(_ iconStyle: MenuBarIconStyle) {
        statusItem.button?.image = NSImage(systemSymbolName: iconStyle.systemImageName, accessibilityDescription: "ClipboardLite")
    }

    private func menuItem(title: String, action: Selector, keyEquivalent: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }
}
