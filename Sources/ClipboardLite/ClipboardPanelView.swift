import AppKit
import SwiftUI

struct ClipboardPanelView: View {
    @ObservedObject var store: ClipboardStore
    var onPaste: (ClipboardItem) -> Void
    var onSettings: () -> Void

    @State private var query = ""
    @State private var selectedKindFilter: ClipboardItemKind?
    @State private var imagePreview: NSImage?
    @FocusState private var searchFocused: Bool

    private var enabledKindFilters: [ClipboardItemKind] {
        ClipboardItemKind.allCases.filter { kind in
            switch kind {
            case .text: return store.settings.storeText
            case .image: return store.settings.storeImage
            case .file: return store.settings.storeFile
            }
        }
    }

    private var filteredItems: [ClipboardItem] {
        let terms = searchTerms(from: query)
        return store.items.filter { item in
            if let selectedKindFilter, item.kind != selectedKindFilter {
                return false
            }
            guard !terms.isEmpty else { return true }
            let haystack = item.preview.lowercased()
            return terms.allSatisfy { haystack.contains($0.lowercased()) }
        }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                header
                if enabledKindFilters.count > 1 {
                    kindFilterBar
                }
                Divider()
                if let message = store.lastSkipMessage {
                    skipBanner(message)
                }
                content
                Divider()
                footer
            }
            .frame(width: 560, height: 620)
            .background(Color(nsColor: .windowBackgroundColor))

            if let imagePreview {
                imagePreviewPanel(imagePreview)
                    .padding(.trailing, 18)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .onAppear {
            searchFocused = true
        }
        .onChange(of: store.settings) { _, _ in
            if let selectedKindFilter, !enabledKindFilters.contains(selectedKindFilter) {
                self.selectedKindFilter = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
                .font(.title3)
                .foregroundStyle(.blue)

            TextField("搜索剪切板历史", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searchFocused)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Color(nsColor: .selectedControlColor).opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 7))

            Button(action: onSettings) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("设置")
        }
        .padding(14)
    }

    private var kindFilterBar: some View {
        HStack(spacing: 8) {
            ForEach(enabledKindFilters, id: \.self) { kind in
                Button {
                    selectedKindFilter = selectedKindFilter == kind ? nil : kind
                } label: {
                    Label(kind.label, systemImage: kind.filterIconName)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(kind == selectedKindFilter ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
                .foregroundStyle(kind == selectedKindFilter ? Color.accentColor : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .help("筛选\(kind.label)")
            }

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var content: some View {
        if filteredItems.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text(query.isEmpty ? "还没有剪切板历史" : "没有匹配结果")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(filteredItems) { item in
                ClipboardRow(
                    item: item,
                    thumbnail: store.thumbnail(for: item),
                    copyActivationMode: store.settings.copyActivationMode,
                    imagePreviewEnabled: store.settings.imagePreviewEnabled,
                    imagePreviewDelaySeconds: store.settings.imagePreviewDelaySeconds,
                    loadImage: { store.image(for: item) },
                    plainText: { plainText(for: item) },
                    onPreviewChange: { imagePreview = $0 }
                ) {
                    onPaste(item)
                } onPin: {
                    store.togglePin(item)
                } onDelete: {
                    store.delete(item)
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
            }
            .listStyle(.plain)
            .id(filteredItems.first?.id)
        }
    }

    private func plainText(for item: ClipboardItem) -> String? {
        switch item.kind {
        case .text:
            return store.text(for: item)
        case .file:
            let paths = store.fileURLs(for: item).map(\.path)
            return paths.isEmpty ? nil : paths.joined(separator: "\n")
        case .image:
            return nil
        }
    }

    private var footer: some View {
        HStack {
            Text("\(store.items.count) 条")
            Text("文本上限 \(ByteCountFormatter.string(fromByteCount: Int64(store.settings.maxTextBytes), countStyle: .file))")
            Spacer()
            Text(store.settings.customHotKey.label)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func skipBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .lineLimit(1)
            Spacer()
            Button {
                store.clearSkipMessage()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color.orange.opacity(0.12))
    }

    private func imagePreviewPanel(_ image: NSImage) -> some View {
        let maxHeight = CGFloat(store.settings.imagePreviewHeight)
        let sourceWidth = max(1, image.size.width)
        let sourceHeight = max(1, image.size.height)
        let scale = min(maxHeight / sourceHeight, 1)
        let height = sourceHeight * scale
        let width = min(sourceWidth * scale, 500)

        return Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: width, height: height)
            .padding(10)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.22), radius: 18, x: 0, y: 10)
            .allowsHitTesting(false)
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
}

private struct ClipboardRow: View {
    let item: ClipboardItem
    let thumbnail: NSImage?
    let copyActivationMode: CopyActivationMode
    let imagePreviewEnabled: Bool
    let imagePreviewDelaySeconds: Double
    var loadImage: () -> NSImage?
    var plainText: () -> String?
    var onPreviewChange: (NSImage?) -> Void
    var onPaste: () -> Void
    var onPin: () -> Void
    var onDelete: () -> Void
    @State private var previewImage: NSImage?
    @State private var hovering = false
    @State private var previewOpenWorkItem: DispatchWorkItem?
    @State private var previewCloseWorkItem: DispatchWorkItem?

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                kindIcon
                Text(item.preview)
                    .font(.system(size: 13))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: copyActivationMode == .singleClick ? 1 : 2, perform: onPaste)

            Text(item.sizeLabel)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 74, alignment: .trailing)

            Button(action: onPin) {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help(item.pinned ? "取消固定" : "固定")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(hovering ? Color(nsColor: .selectedControlColor).opacity(0.18) : Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            if plainText() != nil {
                Button("复制为纯文本") {
                    copyPlainText()
                }
            }
            Button("删除记录", role: .destructive, action: onDelete)
        }
        .onHover { hovering in
            self.hovering = hovering
            guard imagePreviewEnabled, item.kind == .image else { return }
            if hovering {
                schedulePreviewOpen()
            } else {
                schedulePreviewClose()
            }
        }
        .onDisappear {
            cancelPreviewWork()
        }
    }

    @ViewBuilder
    private var kindIcon: some View {
        if item.kind == .image, let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            Image(systemName: iconName)
                .font(.system(size: 17))
                .foregroundStyle(iconColor)
                .frame(width: 34, height: 34)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private var iconName: String {
        switch item.kind {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .file: return "doc"
        }
    }

    private var iconColor: Color {
        switch item.kind {
        case .text: return .blue
        case .image: return .green
        case .file: return .purple
        }
    }

    private func copyPlainText() {
        guard let text = plainText() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func schedulePreviewOpen() {
        previewCloseWorkItem?.cancel()
        previewOpenWorkItem?.cancel()

        let delay = max(0, imagePreviewDelaySeconds)
        let targetID = item.id
        let workItem = DispatchWorkItem {
            guard hovering, item.id == targetID else { return }
            guard let image = loadImage() else {
                previewImage = nil
                onPreviewChange(nil)
                return
            }

            previewImage = image
            onPreviewChange(image)
        }

        previewOpenWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func schedulePreviewClose() {
        previewOpenWorkItem?.cancel()
        previewCloseWorkItem?.cancel()

        let workItem = DispatchWorkItem {
            guard !hovering else { return }
            previewImage = nil
            onPreviewChange(nil)
        }

        previewCloseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
    }

    private func cancelPreviewWork() {
        previewOpenWorkItem?.cancel()
        previewCloseWorkItem?.cancel()
        previewImage = nil
        onPreviewChange(nil)
    }
}
