import AppKit
import Combine

@MainActor
final class SearchField: NSSearchField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            if let editor = currentEditor() {
                editor.selectAll(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class PanelView: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let store: ClipboardStore
    private let onPaste: (ClipboardItem) -> Void
    private let onSettings: () -> Void

    private let searchField = SearchField()
    private let ocrToggle = NSButton(checkboxWithTitle: "OCR", target: nil, action: nil)
    private let settingsButton = NSButton()
    private let deleteResultsButton = NSButton()
    private let filterControl = NSSegmentedControl()
    private let messageLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let footerCountLabel = NSTextField(labelWithString: "")
    private let footerLimitLabel = NSTextField(labelWithString: "")
    private let footerHotKeyLabel = NSTextField(labelWithString: "")
    private let previewPopover = NSPopover()
    private let previewController = PreviewImageController()

    private var query = ""
    private var selectedKind: ClipboardItemKind?
    private var filterKinds: [ClipboardItemKind] = []
    private var filtered: [ClipboardItem] = []
    private var cancellables = Set<AnyCancellable>()
    private var hoverWorkItem: DispatchWorkItem?
    private var pendingHoverID: UUID?
    private var hoveredID: UUID?
    private var lastScrollTime: TimeInterval = 0

    override var isFlipped: Bool { true }

    init(store: ClipboardStore, onPaste: @escaping (ClipboardItem) -> Void, onSettings: @escaping () -> Void) {
        self.store = store
        self.onPaste = onPaste
        self.onSettings = onSettings
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 620))
        setup()
        observeStore()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let padding: CGFloat = 14
        var y = padding

        let gearWidth: CGFloat = 28
        settingsButton.frame = NSRect(x: w - padding - gearWidth, y: y + 3, width: gearWidth, height: 28)
        deleteResultsButton.frame = NSRect(x: settingsButton.frame.minX - 8 - gearWidth, y: y + 3, width: gearWidth, height: 28)

        let ocrWidth = max(ocrToggle.fittingSize.width, 48)
        ocrToggle.frame = NSRect(x: deleteResultsButton.frame.minX - 8 - ocrWidth, y: y + 9, width: ocrWidth, height: 16)

        searchField.frame = NSRect(x: padding, y: y, width: max(80, ocrToggle.frame.minX - 10 - padding), height: 34)
        y += 34 + 6

        let showFilter = filterControl.segmentCount > 0
        filterControl.isHidden = !showFilter
        if showFilter {
            let filterWidth = min(w - padding * 2, CGFloat(filterControl.segmentCount) * 76)
            filterControl.frame = NSRect(x: padding, y: y, width: filterWidth, height: 26)
            y += 26 + 6
        }

        if messageLabel.isHidden {
            messageLabel.frame = .zero
        } else {
            messageLabel.frame = NSRect(x: padding, y: y, width: w - padding * 2, height: 30)
            y += 30 + 4
        }

        let footerY = h - 34
        footerCountLabel.frame = NSRect(x: padding, y: footerY + 9, width: 56, height: 16)
        footerLimitLabel.frame = NSRect(x: footerCountLabel.frame.maxX + 8, y: footerY + 9, width: 220, height: 16)
        footerHotKeyLabel.frame = NSRect(x: w - padding - 220, y: footerY + 9, width: 220, height: 16)

        let scrollFrame = NSRect(x: 0, y: y, width: w, height: max(0, footerY - y))
        scrollView.frame = scrollFrame
        tableView.sizeLastColumnToFit()
        emptyLabel.frame = NSRect(x: 0, y: y + max(0, (scrollFrame.height - 52) / 2), width: w, height: 52)
    }

    // MARK: - Setup

    private func setup() {
        wantsLayer = true

        searchField.placeholderString = "搜索剪切板历史"
        searchField.font = .systemFont(ofSize: 14)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        addSubview(searchField)

        ocrToggle.font = .systemFont(ofSize: 12)
        ocrToggle.toolTip = "同时搜索图片 OCR 文字"
        ocrToggle.target = self
        ocrToggle.action = #selector(ocrToggleChanged)
        addSubview(ocrToggle)

        settingsButton.isBordered = false
        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")
        settingsButton.imagePosition = .imageOnly
        settingsButton.toolTip = "设置"
        settingsButton.target = self
        settingsButton.action = #selector(settingsClicked)
        addSubview(settingsButton)

        deleteResultsButton.isBordered = false
        deleteResultsButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "删除搜索结果")
        deleteResultsButton.imagePosition = .imageOnly
        deleteResultsButton.toolTip = "删除当前搜索结果"
        deleteResultsButton.target = self
        deleteResultsButton.action = #selector(deleteResultsClicked)
        deleteResultsButton.isEnabled = false
        addSubview(deleteResultsButton)

        filterControl.segmentStyle = .rounded
        filterControl.trackingMode = .selectOne
        filterControl.font = .systemFont(ofSize: 12)
        filterControl.target = self
        filterControl.action = #selector(filterChanged)
        filterControl.isHidden = true
        addSubview(filterControl)

        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.textColor = .systemOrange
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.maximumNumberOfLines = 1
        messageLabel.isHidden = true
        addSubview(messageLabel)

        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.rowHeight = 58
        tableView.style = .plain
        tableView.delegate = self
        tableView.dataSource = self
        tableView.autoresizingMask = [.width]

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets()
        addSubview(scrollView)

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scrollDidChange()
            }
        }

        for label in [footerCountLabel, footerLimitLabel, footerHotKeyLabel] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        footerHotKeyLabel.alignment = .right

        previewPopover.contentViewController = previewController
        previewPopover.behavior = .semitransient
        previewPopover.animates = false
    }

    private func observeStore() {
        store.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
            .store(in: &cancellables)
    }

    // MARK: - Actions

    @objc private func settingsClicked() {
        onSettings()
    }

    @objc private func ocrToggleChanged() {
        var updated = store.settings
        updated.searchOCRContent = ocrToggle.state == .on
        store.updateSettings(updated)
    }

    @objc private func filterChanged() {
        let index = filterControl.selectedSegment
        if index >= 0, index < filterKinds.count {
            if filterKinds[index] == selectedKind {
                selectedKind = nil
                filterControl.selectedSegment = -1
            } else {
                selectedKind = filterKinds[index]
            }
        } else {
            selectedKind = nil
        }
        reload()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        query = field.stringValue
        reload()
    }

    func prepareForShow() {
        query = ""
        searchField.stringValue = ""
        selectedKind = nil
        filterControl.selectedSegment = -1
        cancelHoverPreview()
        reload()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.filtered.isEmpty {
                self.tableView.scrollRowToVisible(0)
            }
            self.window?.makeFirstResponder(self.searchField)
        }
    }

    func prepareForHide() {
        cancelHoverPreview()
        filtered = []
        emptyLabel.isHidden = true
        tableView.reloadData()
    }

    private func updateDeleteButtonState() {
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        deleteResultsButton.isEnabled = !filtered.isEmpty && (hasQuery || selectedKind != nil)
    }

    @objc private func deleteResultsClicked() {
        let matches = filtered
        guard !matches.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "删除搜索结果？"
        alert.informativeText = "将删除当前符合条件的 \(matches.count) 条记录，此操作不可撤销。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                self?.store.delete(ids: Set(matches.map(\.id)))
            }
        }
    }

    // MARK: - Data

    private func reload() {
        updateOcrState()
        updateFilterSegments()
        updateMessage()
        updateFooter()

        filtered = computeFiltered()
        updateDeleteButtonState()
        tableView.reloadData()
        emptyLabel.isHidden = !filtered.isEmpty
        emptyLabel.stringValue = query.isEmpty ? "还没有剪切板历史" : "没有匹配结果"
        emptyLabel.frame = NSRect(x: 0, y: emptyLabel.frame.minY, width: bounds.width, height: 52)
        needsLayout = true
    }

    private func updateOcrState() {
        ocrToggle.state = store.settings.searchOCRContent ? .on : .off
        guard store.settings.searchOCRContent else { return }
        store.ensureOCRCacheLoaded()
        store.backfillOCRIfNeeded()
    }

    private func enabledKinds() -> [ClipboardItemKind] {
        ClipboardItemKind.allCases.filter { kind in
            switch kind {
            case .text: return store.settings.storeText
            case .image: return store.settings.storeImage
            case .file: return store.settings.storeFile
            }
        }
    }

    private func updateFilterSegments() {
        let kinds = enabledKinds()
        if let selectedKind, !kinds.contains(selectedKind) {
            self.selectedKind = nil
        }
        if kinds != filterKinds {
            filterKinds = kinds
            filterControl.segmentCount = kinds.count > 1 ? kinds.count : 0
            if kinds.count > 1 {
                for (index, kind) in kinds.enumerated() {
                    filterControl.setLabel(kind.label, forSegment: index)
                    filterControl.setWidth(72, forSegment: index)
                }
            }
        }
        if filterControl.segmentCount > 0 {
            if let selectedKind, let index = filterKinds.firstIndex(of: selectedKind) {
                filterControl.selectedSegment = index
            } else if selectedKind == nil {
                filterControl.selectedSegment = -1
            }
        }
    }

    private func updateMessage() {
        if let message = store.lastSkipMessage, !message.isEmpty {
            messageLabel.stringValue = "⚠︎ \(message)"
            messageLabel.isHidden = false
        } else {
            messageLabel.stringValue = ""
            messageLabel.isHidden = true
        }
    }

    private func updateFooter() {
        footerCountLabel.stringValue = "\(store.items.count) 条"
        footerLimitLabel.stringValue = "文本上限 \(ByteCountFormatter.string(fromByteCount: Int64(store.settings.maxTextBytes), countStyle: .file))"
        footerHotKeyLabel.stringValue = store.settings.customHotKey.label
    }

    private func computeFiltered() -> [ClipboardItem] {
        let terms = searchTerms(from: query)
        let searchOCR = store.settings.searchOCRContent
        return store.items.filter { item in
            if let selectedKind, item.kind != selectedKind { return false }
            guard !terms.isEmpty else { return true }
            var haystack = item.preview.lowercased()
            if searchOCR, item.kind == .image, let ocr = store.ocrText(for: item) {
                haystack += "\n" + ocr.lowercased()
            }
            return terms.allSatisfy { haystack.contains($0.lowercased()) }
        }
    }

    private func searchTerms(from text: String) -> [String] {
        var terms: [String] = []
        var current = ""
        var inQuote = false
        for character in text {
            if character == "\"" || character == "“" || character == "”" {
                if inQuote {
                    appendSearchTerm(current, to: &terms)
                    current = ""
                    inQuote = false
                } else {
                    appendSearchTerm(current, to: &terms)
                    current = ""
                    inQuote = true
                }
            } else if character.isWhitespace && !inQuote {
                appendSearchTerm(current, to: &terms)
                current = ""
            } else {
                current.append(character)
            }
        }
        appendSearchTerm(current, to: &terms)
        return terms
    }

    private func appendSearchTerm(_ term: String, to terms: inout [String]) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            terms.append(trimmed)
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        filtered.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filtered.count else { return nil }
        let item = filtered[row]
        let view: ClipboardRowView
        if let reused = tableView.makeView(withIdentifier: ClipboardRowView.reuseIdentifier, owner: self) as? ClipboardRowView {
            view = reused
        } else {
            view = ClipboardRowView(frame: .zero)
            view.identifier = ClipboardRowView.reuseIdentifier
        }
        let hasPlainText: Bool
        switch item.kind {
        case .text, .file: hasPlainText = true
        case .image: hasPlainText = false
        }
        view.configure(
            item: item,
            thumbnail: store.thumbnail(for: item),
            singleClick: store.settings.copyActivationMode == .singleClick,
            hasPlainText: hasPlainText,
            hovered: hoveredID == item.id
        )
        view.onPaste = { [weak self] in self?.onPaste(item) }
        view.onPin = { [weak self] in self?.store.togglePin(item) }
        view.onCopyPlainText = { [weak self] in self?.copyPlainText(for: item) }
        view.onDelete = { [weak self] in self?.store.delete(item) }
        view.onHover = { [weak self, weak view] entering in
            guard let self, let view else { return }
            self.rowHover(item: item, view: view, entering: entering)
        }
        return view
    }

    private func copyPlainText(for item: ClipboardItem) {
        let text: String?
        switch item.kind {
        case .text:
            text = store.text(for: item)
        case .file:
            let paths = store.fileURLs(for: item).map(\.path)
            text = paths.isEmpty ? nil : paths.joined(separator: "\n")
        case .image:
            text = nil
        }
        guard let text else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Hover preview

    private func scrollDidChange() {
        lastScrollTime = ProcessInfo.processInfo.systemUptime
        cancelHoverPreview()
    }

    private func cancelHoverPreview() {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        pendingHoverID = nil
        if hoveredID != nil {
            hoveredID = nil
            previewPopover.performClose(nil)
        }
    }

    private func rowHover(item: ClipboardItem, view: ClipboardRowView, entering: Bool) {
        if entering {
            guard store.settings.imagePreviewEnabled, item.kind == .image else { return }
            guard ProcessInfo.processInfo.systemUptime - lastScrollTime > 0.2 else { return }
            cancelHoverPreview()
            pendingHoverID = item.id
            let delay = max(0, store.settings.imagePreviewDelaySeconds)
            let work = DispatchWorkItem { [weak self, weak view] in
                guard let self, let view, self.pendingHoverID == item.id else { return }
                self.pendingHoverID = nil
                guard let window = view.window else { return }
                let mouse = window.mouseLocationOutsideOfEventStream
                let local = view.convert(mouse, from: nil)
                guard view.bounds.contains(local), view.visibleRect.contains(local) else { return }
                guard let image = self.store.image(for: item) else { return }
                self.hoveredID = item.id
                self.previewController.setImage(image, maxHeight: CGFloat(self.store.settings.imagePreviewHeight))
                self.previewPopover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxX)
            }
            hoverWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            if pendingHoverID == item.id {
                hoverWorkItem?.cancel()
                hoverWorkItem = nil
                pendingHoverID = nil
            }
            if hoveredID == item.id {
                hoveredID = nil
                previewPopover.performClose(nil)
            }
        }
    }
}

@MainActor
final class PreviewImageController: NSViewController {
    private let imageView = NSImageView()
    private var currentSize = NSSize(width: 200, height: 120)

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: currentSize.width, height: currentSize.height))
        root.wantsLayer = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        imageView.frame = root.bounds.insetBy(dx: 10, dy: 10)
        root.addSubview(imageView)
        view = root
    }

    func setImage(_ image: NSImage, maxHeight: CGFloat) {
        let sourceWidth = max(1, image.size.width)
        let sourceHeight = max(1, image.size.height)
        let scale = min(max(maxHeight, 60) / sourceHeight, 1)
        let height = max(1, sourceHeight * scale)
        let width = min(sourceWidth * scale, 500)
        currentSize = NSSize(width: width + 20, height: height + 20)
        _ = view
        imageView.image = image
        view.frame = NSRect(origin: .zero, size: currentSize)
        imageView.frame = view.bounds.insetBy(dx: 10, dy: 10)
    }
}

@MainActor
final class ClipboardRowView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ClipboardRowView")

    var onPaste: (() -> Void)?
    var onPin: (() -> Void)?
    var onCopyPlainText: (() -> Void)?
    var onDelete: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let pinButton = NSButton()
    private var isHovering = false
    private var hasPlainText = true
    private var singleClick = true
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 6
        iconView.layer?.masksToBounds = true
        addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 3
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false
        addSubview(titleLabel)

        sizeLabel.font = .systemFont(ofSize: 12)
        sizeLabel.textColor = .secondaryLabelColor
        sizeLabel.alignment = .right
        sizeLabel.isSelectable = false
        addSubview(sizeLabel)

        pinButton.isBordered = false
        pinButton.imagePosition = .imageOnly
        pinButton.imageScaling = .scaleProportionallyDown
        pinButton.target = self
        pinButton.action = #selector(pinClicked)
        addSubview(pinButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: ClipboardItem, thumbnail: NSImage?, singleClick: Bool, hasPlainText: Bool, hovered: Bool) {
        self.singleClick = singleClick
        self.hasPlainText = hasPlainText
        titleLabel.stringValue = item.preview
        sizeLabel.stringValue = item.sizeLabel
        pinButton.image = NSImage(systemSymbolName: item.pinned ? "pin.fill" : "pin", accessibilityDescription: "固定")
        pinButton.contentTintColor = item.pinned ? .controlAccentColor : .secondaryLabelColor

        switch item.kind {
        case .image:
            if let thumbnail {
                iconView.image = thumbnail
                iconView.contentTintColor = nil
            } else {
                iconView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "图片")
                iconView.contentTintColor = .systemGreen
            }
        case .text:
            iconView.image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: "文本")
            iconView.contentTintColor = .systemBlue
        case .file:
            iconView.image = NSImage(systemSymbolName: "doc", accessibilityDescription: "文件")
            iconView.contentTintColor = .systemPurple
        }
        isHovering = hovered
        needsDisplay = true
        needsLayout = true
    }

    func setHovering(_ hovering: Bool) {
        isHovering = hovering
        needsDisplay = true
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let color = isHovering
            ? NSColor.selectedControlColor.withAlphaComponent(0.18)
            : NSColor.controlBackgroundColor
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let iconSize: CGFloat = 34
        iconView.frame = NSRect(x: 10, y: (h - iconSize) / 2, width: iconSize, height: iconSize)

        let pinWidth: CGFloat = 26
        let sizeWidth: CGFloat = 74
        let right = w - 10
        pinButton.frame = NSRect(x: right - pinWidth, y: (h - 26) / 2, width: pinWidth, height: 26)
        sizeLabel.frame = NSRect(x: pinButton.frame.minX - 8 - sizeWidth, y: (h - 16) / 2, width: sizeWidth, height: 16)

        let titleX = iconView.frame.maxX + 10
        let titleRight = sizeLabel.frame.minX - 8
        titleLabel.frame = NSRect(x: titleX, y: 6, width: max(0, titleRight - titleX), height: max(0, h - 12))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === pinButton || hit?.isDescendant(of: pinButton) == true {
            return hit
        }
        return hit == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        let needed = singleClick ? 1 : 2
        if event.clickCount == needed {
            onPaste?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if hasPlainText {
            let copyItem = NSMenuItem(title: "复制为纯文本", action: #selector(copyPlainTextClicked), keyEquivalent: "")
            copyItem.target = self
            menu.addItem(copyItem)
        }
        let deleteItem = NSMenuItem(title: "删除记录", action: #selector(deleteClicked), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)
        return menu
    }

    @objc private func pinClicked() {
        onPin?()
    }

    @objc private func copyPlainTextClicked() {
        onCopyPlainText?()
    }

    @objc private func deleteClicked() {
        onDelete?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }
}
