import AppKit
import Carbon
import Combine

@MainActor
final class SettingsWindowView: NSView, NSTextFieldDelegate {
    private let store: ClipboardStore
    private let onHotKeyChange: (CustomHotKey) -> Void
    private let onIconChange: (MenuBarIconStyle) -> Void
    private let onShowPanel: () -> Void
    private let onOpenStorage: () -> Void

    private var actions: [ClosureTarget] = []
    private var textCommitHandlers: [ObjectIdentifier: () -> Void] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var notificationToken: NSObjectProtocol?

    private var clearTextToggle: NSButton!
    private var clearImageToggle: NSButton!
    private var clearFileToggle: NSButton!
    private var clearButton: NSButton!
    private var runningAppsPopup: NSPopUpButton!
    private var runningApps: [RunningAppChoice] = []
    private var ignoredAppsTextView: NSTextView!
    private let hotKeyButton = HotKeyButton(title: "", target: nil, action: nil)
    private let ocrStatusLabel = NSTextField(labelWithString: "")
    private var isRecordingHotKey = false

    private let scrollView = NSScrollView()
    private let documentView = FlippedView()

    override var isFlipped: Bool { true }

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
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 720))
        buildUI()
        observeStore()
        refreshRunningApps()
        updateClearButtonState()
        updateOCRStatus()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Construction

    private func buildUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        let sections: [NSView] = [
            quickActionsSection(),
            hotKeySection(),
            popupSection(),
            menuBarSection(),
            storeTypesSection(),
            countSection(),
            limitsSection(),
            searchOCRSection(),
            ignoredAppsSection(),
            clearSection(),
        ]

        let mainStack = NSStackView(views: sections)
        mainStack.orientation = .vertical
        mainStack.alignment = .width
        mainStack.spacing = 18
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(mainStack)

        NSLayoutConstraint.activate([
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            mainStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 18),
            mainStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 18),
            mainStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -18),
            mainStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -18),
        ])

        for section in sections {
            section.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }

        hotKeyButton.onKey = { [weak self] event in
            guard let self else { return false }
            return self.handleHotKey(event)
        }
        hotKeyButton.target = self
        hotKeyButton.action = #selector(startHotKeyRecording)
    }

    private func makeSection(title: String, rows: [NSView]) -> NSStackView {
        let header = NSTextField(labelWithString: title)
        header.font = .boldSystemFont(ofSize: 12)
        header.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [header] + rows)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func makeRow(_ title: String, control: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.translatesAutoresizingMaskIntoConstraints = false
        control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        row.addSubview(control)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 10),
            row.topAnchor.constraint(lessThanOrEqualTo: control.topAnchor),
            row.bottomAnchor.constraint(greaterThanOrEqualTo: control.bottomAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
        ])
        return row
    }

    private func on(_ control: NSControl, _ handler: @escaping () -> Void) {
        let target = ClosureTarget(handler)
        actions.append(target)
        control.target = target
        control.action = #selector(ClosureTarget.fire)
    }

    private func button(_ title: String, action: @escaping () -> Void) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        on(button) { action() }
        return button
    }

    private func checkbox(_ title: String, value: Bool, onChange: @escaping (Bool) -> Void) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = value ? .on : .off
        on(button) { onChange(button.state == .on) }
        return button
    }

    private func popup(items: [(title: String, value: String)], selected: String, onChange: @escaping (String) -> Void) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.translatesAutoresizingMaskIntoConstraints = false
        popup.widthAnchor.constraint(equalToConstant: 220).isActive = true
        popup.menu?.removeAllItems()
        for entry in items {
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            item.representedObject = entry.value
            popup.menu?.addItem(item)
        }
        if let index = items.firstIndex(where: { $0.value == selected }) {
            popup.selectItem(at: index)
        }
        on(popup) {
            guard let value = popup.selectedItem?.representedObject as? String else { return }
            onChange(value)
        }
        return popup
    }

    private func textRow(title: String, text: String, suffix: String?, commit: @escaping (String) -> Void) -> NSView {
        let field = NSTextField(string: text)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.alignment = .right
        field.font = .systemFont(ofSize: 13)
        field.widthAnchor.constraint(equalToConstant: 110).isActive = true
        field.delegate = self
        on(field) { [weak self, weak field] in
            guard let self, let field else { return }
            self.commitText(field, handler: commit)
        }
        textCommitHandlers[ObjectIdentifier(field)] = { [weak self, weak field] in
            guard let self, let field else { return }
            self.commitText(field, handler: commit)
        }
        guard let suffix else {
            return makeRow(title, control: field)
        }
        let suffixLabel = NSTextField(labelWithString: suffix)
        suffixLabel.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [field, suffixLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        return makeRow(title, control: stack)
    }

    private func numberOf(_ title: String, value: Int, range: ClosedRange<Int>, suffix: String, apply: @escaping (Int) -> Void) -> NSView {
        textRow(title: title, text: String(value), suffix: suffix) { input in
            guard let parsed = Int(input) else { return }
            apply(min(max(parsed, range.lowerBound), range.upperBound))
        }
    }

    private func megabytes(_ title: String, bytes: Int, rangeMB: ClosedRange<Double>, apply: @escaping (Int) -> Void) -> NSView {
        let mb = Double(bytes) / 1_024 / 1_024
        let text = (mb >= 10 || mb.rounded() == mb) ? String(format: "%.0f", mb) : String(format: "%.2f", mb)
        return textRow(title: title, text: text, suffix: "MB") { input in
            guard let parsed = Double(input) else { return }
            let clamped = min(max(parsed, rangeMB.lowerBound), rangeMB.upperBound)
            apply(Int(clamped * 1_024 * 1_024))
        }
    }

    private func commitText(_ field: NSTextField, handler: (String) -> Void) {
        handler(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Sections

    private func quickActionsSection() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.addArrangedSubview(button("打开弹窗面板", action: { [weak self] in self?.onShowPanel() }))
        stack.addArrangedSubview(button("打开存储目录", action: { [weak self] in self?.onOpenStorage() }))
        return makeSection(title: "快捷操作", rows: [stack])
    }

    private func hotKeySection() -> NSStackView {
        hotKeyButton.title = store.settings.customHotKey.label
        hotKeyButton.bezelStyle = .rounded
        hotKeyButton.translatesAutoresizingMaskIntoConstraints = false
        hotKeyButton.widthAnchor.constraint(equalToConstant: 220).isActive = true
        return makeSection(title: "快捷键", rows: [makeRow("弹出面板", control: hotKeyButton)])
    }

    private func popupSection() -> NSStackView {
        let settings = store.settings
        let position = popup(
            items: PopupPositionMode.allCases.map { ($0.label, $0.rawValue) },
            selected: settings.popupPositionMode.rawValue
        ) { [weak self] value in
            guard let mode = PopupPositionMode(rawValue: value) else { return }
            self?.apply { $0.popupPositionMode = mode }
        }
        let activation = popup(
            items: CopyActivationMode.allCases.map { ($0.label, $0.rawValue) },
            selected: settings.copyActivationMode.rawValue
        ) { [weak self] value in
            guard let mode = CopyActivationMode(rawValue: value) else { return }
            self?.apply { $0.copyActivationMode = mode }
        }
        let previewToggle = checkbox("图片悬停预览", value: settings.imagePreviewEnabled) { [weak self] enabled in
            self?.apply { $0.imagePreviewEnabled = enabled }
        }
        let delay = textRow(title: "图片预览延时", text: Self.decimalText(settings.imagePreviewDelaySeconds), suffix: "秒") { [weak self] input in
            guard let value = Double(input) else { return }
            self?.apply { $0.imagePreviewDelaySeconds = min(max(value, 0), 10) }
        }
        let height = numberOf("图片预览高度", value: settings.imagePreviewHeight, range: 120...520, suffix: "px") { [weak self] value in
            self?.apply { $0.imagePreviewHeight = value }
        }
        return makeSection(title: "弹窗", rows: [
            makeRow("位置", control: position),
            makeRow("复制方式", control: activation),
            previewToggle,
            delay,
            height,
        ])
    }

    private func menuBarSection() -> NSStackView {
        let icon = popup(
            items: MenuBarIconStyle.allCases.map { ($0.label, $0.rawValue) },
            selected: store.settings.menuBarIconStyle.rawValue
        ) { [weak self] value in
            guard let style = MenuBarIconStyle(rawValue: value) else { return }
            self?.apply { $0.menuBarIconStyle = style }
        }
        return makeSection(title: "菜单栏", rows: [makeRow("图标", control: icon)])
    }

    private func storeTypesSection() -> NSStackView {
        let settings = store.settings
        let text = checkbox("文本", value: settings.storeText) { [weak self] value in
            self?.apply { $0.storeText = value }
        }
        let image = checkbox("图片", value: settings.storeImage) { [weak self] value in
            self?.apply { $0.storeImage = value }
        }
        let file = checkbox("文件", value: settings.storeFile) { [weak self] value in
            self?.apply { $0.storeFile = value }
        }
        return makeSection(title: "存储类型", rows: [text, image, file])
    }

    private func countSection() -> NSStackView {
        let count = numberOf("最多保存条数", value: store.settings.maxItems, range: 1...50_000, suffix: "条") { [weak self] value in
            self?.apply { $0.maxItems = value }
        }
        return makeSection(title: "数量", rows: [count])
    }

    private func limitsSection() -> NSStackView {
        let settings = store.settings
        let text = megabytes("单条文本", bytes: settings.maxTextBytes, rangeMB: 0.01...200) { [weak self] bytes in
            self?.apply { $0.maxTextBytes = bytes }
        }
        let image = megabytes("单张图片", bytes: settings.maxImageBytes, rangeMB: 0.1...500) { [weak self] bytes in
            self?.apply { $0.maxImageBytes = bytes }
        }
        let file = megabytes("单次文件", bytes: settings.maxFileBytes, rangeMB: 1...10_000) { [weak self] bytes in
            self?.apply { $0.maxFileBytes = bytes }
        }
        let total = megabytes("总缓存", bytes: settings.maxTotalBytes, rangeMB: 10...50_000) { [weak self] bytes in
            self?.apply { $0.maxTotalBytes = bytes }
        }
        let rows = numberOf("表格行数阈值", value: settings.maxTableRows, range: 1...1_000_000, suffix: "行") { [weak self] value in
            self?.apply { $0.maxTableRows = value }
        }
        let tabs = numberOf("表格制表符阈值", value: settings.maxTableTabs, range: 1...2_000_000, suffix: "个") { [weak self] value in
            self?.apply { $0.maxTableTabs = value }
        }
        return makeSection(title: "大小阈值", rows: [text, image, file, total, rows, tabs])
    }

    private func searchOCRSection() -> NSStackView {
        let toggle = checkbox("搜索图片 OCR 文字", value: store.settings.searchOCRContent) { [weak self] enabled in
            guard let self else { return }
            self.apply { $0.searchOCRContent = enabled }
            if enabled {
                self.store.ensureOCRCacheLoaded()
                self.store.backfillOCRIfNeeded()
            }
        }
        ocrStatusLabel.font = .systemFont(ofSize: 11)
        ocrStatusLabel.textColor = .secondaryLabelColor
        ocrStatusLabel.isHidden = true
        let backfill = button("为已有图片补 OCR", action: { [weak self] in
            self?.store.backfillOCRIfNeeded()
        })
        let row = NSStackView(views: [backfill, ocrStatusLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return makeSection(title: "搜索", rows: [toggle, row])
    }

    private func ignoredAppsSection() -> NSStackView {
        let hint = NSTextField(labelWithString: "每行一个应用名称或 Bundle ID")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        runningAppsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        runningAppsPopup.translatesAutoresizingMaskIntoConstraints = false
        runningAppsPopup.widthAnchor.constraint(equalToConstant: 260).isActive = true

        let refresh = button("刷新") { [weak self] in self?.refreshRunningApps() }
        let add = button("添加") { [weak self] in self?.addSelectedIgnoredApp() }
        let chooser = NSStackView(views: [runningAppsPopup, refresh, add])
        chooser.orientation = .horizontal
        chooser.alignment = .centerY
        chooser.spacing = 8

        let textScroll = NSScrollView()
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        textScroll.hasVerticalScroller = true
        textScroll.borderType = .bezelBorder
        textScroll.heightAnchor.constraint(equalToConstant: 84).isActive = true

        let textView = NSTextView()
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.string = store.settings.ignoredAppsText
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 84)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textScroll.documentView = textView
        ignoredAppsTextView = textView

        notificationToken = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification,
            object: textView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let value = textView.string
                self.apply { $0.ignoredAppsText = value }
            }
        }

        return makeSection(title: "忽略应用", rows: [hint, chooser, textScroll])
    }

    private func clearSection() -> NSStackView {
        clearTextToggle = checkbox("文本", value: false) { [weak self] _ in self?.updateClearButtonState() }
        clearImageToggle = checkbox("图片", value: false) { [weak self] _ in self?.updateClearButtonState() }
        clearFileToggle = checkbox("文件", value: false) { [weak self] _ in self?.updateClearButtonState() }
        clearButton = button("按选择类型清除历史记录") { [weak self] in self?.confirmClear() }
        clearButton.contentTintColor = .systemRed
        let hint = NSTextField(labelWithString: "选择要清除的类型")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        return makeSection(title: "历史记录", rows: [hint, clearTextToggle, clearImageToggle, clearFileToggle, clearButton])
    }

    private func updateClearButtonState() {
        let anySelected = (clearTextToggle?.state == .on) || (clearImageToggle?.state == .on) || (clearFileToggle?.state == .on)
        clearButton?.isEnabled = anySelected
    }

    private func selectedClearKinds() -> Set<ClipboardItemKind> {
        var kinds = Set<ClipboardItemKind>()
        if clearTextToggle?.state == .on { kinds.insert(.text) }
        if clearImageToggle?.state == .on { kinds.insert(.image) }
        if clearFileToggle?.state == .on { kinds.insert(.file) }
        return kinds
    }

    private func confirmClear() {
        let kinds = selectedClearKinds()
        guard !kinds.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "确认清除历史记录？"
        alert.informativeText = "将删除已选择类型的历史记录，此操作不可撤销。"
        alert.addButton(withTitle: "清除")
        alert.addButton(withTitle: "取消")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                self?.store.clear(kinds: kinds)
            }
        }
    }

    // MARK: - Hot key recording

    @objc private func startHotKeyRecording() {
        isRecordingHotKey = true
        hotKeyButton.recording = true
        hotKeyButton.title = "请按下组合键"
        window?.makeFirstResponder(hotKeyButton)
    }

    private func handleHotKey(_ event: NSEvent) -> Bool {
        guard isRecordingHotKey else { return false }
        if event.keyCode == 53 {
            stopHotKeyRecording()
            return true
        }
        guard let captured = CustomHotKey(event: event) else { return true }
        stopHotKeyRecording()
        hotKeyButton.title = captured.label
        apply { $0.customHotKey = captured }
        return true
    }

    private func stopHotKeyRecording() {
        isRecordingHotKey = false
        hotKeyButton.recording = false
        hotKeyButton.title = store.settings.customHotKey.label
        window?.makeFirstResponder(nil)
    }

    // MARK: - Running apps

    private func refreshRunningApps() {
        runningApps = NSWorkspace.shared.runningApplications
            .compactMap { app -> RunningAppChoice? in
                guard let name = app.localizedName, !name.isEmpty else { return nil }
                return RunningAppChoice(name: name, bundleIdentifier: app.bundleIdentifier ?? "")
            }
            .uniqued()
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        runningAppsPopup?.removeAllItems()
        runningAppsPopup?.addItem(withTitle: "请选择")
        for app in runningApps {
            let item = NSMenuItem(title: app.displayName, action: nil, keyEquivalent: "")
            item.representedObject = app.id
            runningAppsPopup?.menu?.addItem(item)
        }
        runningAppsPopup?.selectItem(at: 0)
    }

    private func addSelectedIgnoredApp() {
        guard let id = runningAppsPopup?.selectedItem?.representedObject as? String,
              let selected = runningApps.first(where: { $0.id == id }) else { return }
        let value = selected.bundleIdentifier.isEmpty ? selected.name : selected.bundleIdentifier
        let existing = store.settings.ignoredAppsText
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !existing.contains(value) else { return }
        var updated = store.settings
        let separator = updated.ignoredAppsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n"
        updated.ignoredAppsText += separator + value
        apply { $0.ignoredAppsText = updated.ignoredAppsText }
        ignoredAppsTextView?.string = updated.ignoredAppsText
    }

    // MARK: - Store / settings

    private func observeStore() {
        store.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.updateOCRStatus() }
            }
            .store(in: &cancellables)
    }

    private func updateOCRStatus() {
        let remaining = store.ocrBackfillRemaining
        if remaining > 0 {
            ocrStatusLabel.stringValue = "正在识别：剩余 \(remaining) / \(store.ocrBackfillTotal) 张"
            ocrStatusLabel.isHidden = false
        } else {
            ocrStatusLabel.stringValue = ""
            ocrStatusLabel.isHidden = true
        }
    }

    private func apply(_ mutate: (inout ClipboardSettings) -> Void) {
        let old = store.settings
        var updated = old
        mutate(&updated)
        guard updated != old else { return }
        store.updateSettings(updated)
        if updated.customHotKey != old.customHotKey {
            onHotKeyChange(updated.customHotKey)
        }
        if updated.menuBarIconStyle != old.menuBarIconStyle {
            onIconChange(updated.menuBarIconStyle)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        textCommitHandlers[ObjectIdentifier(field)]?()
    }

    private static func decimalText(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }
}

@MainActor
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class ClosureTarget: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func fire() {
        handler()
    }
}

@MainActor
private final class HotKeyButton: NSButton {
    var onKey: ((NSEvent) -> Bool)?
    var recording = false

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if recording, let onKey, onKey(event) {
            return
        }
        super.keyDown(with: event)
    }
}

private struct RunningAppChoice: Hashable {
    let name: String
    let bundleIdentifier: String

    var id: String {
        bundleIdentifier.isEmpty ? name : bundleIdentifier
    }

    var displayName: String {
        bundleIdentifier.isEmpty ? name : "\(name)  \(bundleIdentifier)"
    }
}

private extension Array where Element == RunningAppChoice {
    func uniqued() -> [RunningAppChoice] {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}

extension CustomHotKey {
    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.carbonHotKeyModifiers
        guard modifiers != 0 else { return nil }
        let keyName = event.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !keyName.isEmpty else { return nil }
        self.keyCode = UInt32(event.keyCode)
        self.modifiers = modifiers
        self.label = event.modifierFlags.displayPrefix + keyName
    }
}

extension NSEvent.ModifierFlags {
    var carbonHotKeyModifiers: UInt32 {
        var result: UInt32 = 0
        if contains(.command) { result |= UInt32(cmdKey) }
        if contains(.shift) { result |= UInt32(shiftKey) }
        if contains(.option) { result |= UInt32(optionKey) }
        if contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    var displayPrefix: String {
        var parts: [String] = []
        if contains(.control) { parts.append("Control") }
        if contains(.option) { parts.append("Option") }
        if contains(.shift) { parts.append("Shift") }
        if contains(.command) { parts.append("Command") }
        return parts.isEmpty ? "" : parts.joined(separator: " + ") + " + "
    }
}
