import AppKit
import SwiftUI

@MainActor
final class SettingsController: NSObject, NSWindowDelegate {
    private let store: ClipboardStore
    private let onHotKeyChange: (CustomHotKey) -> Void
    private let onIconChange: (MenuBarIconStyle) -> Void
    private let onShowPanel: () -> Void
    private let onOpenStorage: () -> Void
    private var window: NSWindow?

    init(
        store: ClipboardStore,
        onHotKeyChange: @escaping (CustomHotKey) -> Void,
        onIconChange: @escaping (MenuBarIconStyle) -> Void,
        onShowPanel: @escaping () -> Void,
        onOpenStorage: @escaping () -> Void
    ) {
        self.store = store
        self.onHotKeyChange = onHotKeyChange
        self.onIconChange = onIconChange
        self.onShowPanel = onShowPanel
        self.onOpenStorage = onOpenStorage
        super.init()
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    private func makeWindow() -> NSWindow {
        let view = SettingsView(
            store: store,
            onHotKeyChange: onHotKeyChange,
            onIconChange: onIconChange,
            onShowPanel: onShowPanel,
            onOpenStorage: onOpenStorage
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 720),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ClipboardLite 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: view)
        return window
    }
}
