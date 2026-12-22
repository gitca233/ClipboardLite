import AppKit

@MainActor
final class PanelController {
    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private let onSettings: () -> Void
    private var panel: NSPanel?
    private var panelView: PanelView?
    private var focusObserver: NSObjectProtocol?
    private var isOpeningSettings = false

    init(store: ClipboardStore, monitor: ClipboardMonitor, onSettings: @escaping () -> Void) {
        self.store = store
        self.monitor = monitor
        self.onSettings = onSettings
    }

    func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panelView?.prepareForShow()
    }

    func hide() {
        if let panel, panel.isVisible {
            store.updateLastPanelOrigin(panel.frame.origin)
        }
        panel?.orderOut(nil)
        panelView?.prepareForHide()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let view = PanelView(
            store: store,
            onPaste: { [weak self] item in
                guard let self else { return }
                self.monitor.copyToPasteboard(item)
                self.hide()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    PasteController.paste()
                }
            },
            onSettings: { [weak self] in
                guard let self else { return }
                self.isOpeningSettings = true
                self.onSettings()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    self.hide()
                    self.isOpeningSettings = false
                }
            }
        )
        panel.contentView = view
        panelView = view

        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOpeningSettings == false else { return }
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard self.isOpeningSettings == false else { return }
                guard self.panel?.attachedSheet == nil else { return }
                self.hide()
            }
        }
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let origin: NSPoint

        switch store.settings.popupPositionMode {
        case .cursor:
            let mouse = NSEvent.mouseLocation
            origin = NSPoint(
                x: min(max(mouse.x - size.width / 2, visible.minX + 12), visible.maxX - size.width - 12),
                y: min(max(mouse.y - 24, visible.minY + 12), visible.maxY - size.height - 12)
            )
        case .screenCenter:
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        case .lastPosition:
            if let x = store.settings.lastPanelX, let y = store.settings.lastPanelY {
                origin = NSPoint(
                    x: min(max(x, visible.minX + 12), visible.maxX - size.width - 12),
                    y: min(max(y, visible.minY + 12), visible.maxY - size.height - 12)
                )
            } else {
                origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            }
        }

        panel.setFrameOrigin(origin)
    }
}
