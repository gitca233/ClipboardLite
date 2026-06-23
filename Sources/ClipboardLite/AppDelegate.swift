import AppKit
import SwiftUI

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
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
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

@main
struct ClipboardLiteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
