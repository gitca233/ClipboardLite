import AppKit
import SwiftUI

struct ClipboardPanelView: View {
    @ObservedObject var store: ClipboardStore
    var onPaste: (ClipboardItem) -> Void
    var onSettings: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filteredItems: [ClipboardItem] {
        let terms = searchTerms(from: query)
        guard !terms.isEmpty else { return store.items }
        return store.items.filter { item in
            let haystack = item.preview.lowercased()
            return terms.allSatisfy { haystack.contains($0.lowercased()) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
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
        .onAppear {
            searchFocused = true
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
                    plainText: { plainText(for: item) }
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
    var onPaste: () -> Void
    var onPin: () -> Void
    var onDelete: () -> Void
    @State private var previewImage: NSImage?
    @State private var showPreview = false
    @State private var hovering = false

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
                let delay = max(0, imagePreviewDelaySeconds)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard self.hovering else { return }
                    previewImage = loadImage()
                    showPreview = previewImage != nil
                }
            } else {
                showPreview = false
                previewImage = nil
            }
        }
        .popover(isPresented: $showPreview, arrowEdge: .trailing) {
            if let previewImage {
                Image(nsImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 420, maxHeight: 320)
                    .padding(10)
            }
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
}
