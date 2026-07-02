import AppKit
import Foundation

@MainActor
final class ClipboardMonitor {
    private let store: ClipboardStore
    private var timer: Timer?
    private var lastChangeCount: Int
    private var isWritingPasteboard = false

    init(store: ClipboardStore) {
        self.store = store
        self.lastChangeCount = NSPasteboard.general.changeCount
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.poll()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func copyToPasteboard(_ item: ClipboardItem) {
        isWritingPasteboard = true
        var didWrite = false
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        switch item.kind {
        case .text:
            if let payload = store.pasteboardPayload(for: item), restore(payload, to: pasteboard) {
                didWrite = true
            } else if let text = store.text(for: item) {
                didWrite = pasteboard.setString(text, forType: .string)
            }
        case .image:
            if let image = store.image(for: item) {
                didWrite = pasteboard.writeObjects([image])
            }
        case .file:
            let urls = store.fileURLs(for: item) as [NSURL]
            didWrite = pasteboard.writeObjects(urls)
        }

        if didWrite {
            store.markCopied(item)
        }
        lastChangeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            self.isWritingPasteboard = false
        }
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount

        guard !isWritingPasteboard else { return }

        let sourceApp = NSWorkspace.shared.frontmostApplication
        if store.shouldIgnore(applicationName: sourceApp?.localizedName, bundleIdentifier: sourceApp?.bundleIdentifier) {
            return
        }

        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            store.addFiles(urls)
            return
        }

        if let text = pasteboard.string(forType: .string) {
            store.addText(text, pasteboardPayload: capturePayload(from: pasteboard))
            return
        }

        if let image = NSImage(pasteboard: pasteboard) {
            store.addImage(image)
            return
        }
    }

    private func capturePayload(from pasteboard: NSPasteboard) -> StoredPasteboardPayload? {
        guard let pasteboardItems = pasteboard.pasteboardItems, !pasteboardItems.isEmpty else {
            return nil
        }

        var storedItems: [StoredPasteboardItem] = []
        var totalBytes = 0
        let maxPayloadBytes = max(2 * 1024 * 1024, min(store.settings.maxTextBytes * 4, 16 * 1024 * 1024))

        for pasteboardItem in pasteboardItems {
            var representations: [StoredPasteboardRepresentation] = []
            for type in pasteboardItem.types where shouldStorePasteboardType(type) {
                guard let data = pasteboardItem.data(forType: type), !data.isEmpty else { continue }
                totalBytes += data.count
                guard totalBytes <= maxPayloadBytes else {
                    return storedItems.isEmpty ? nil : StoredPasteboardPayload(items: storedItems)
                }
                representations.append(StoredPasteboardRepresentation(type: type.rawValue, data: data))
            }
            if !representations.isEmpty {
                storedItems.append(StoredPasteboardItem(representations: representations))
            }
        }

        return storedItems.isEmpty ? nil : StoredPasteboardPayload(items: storedItems)
    }

    private func restore(_ payload: StoredPasteboardPayload, to pasteboard: NSPasteboard) -> Bool {
        let restoredItems = payload.items.compactMap { item -> NSPasteboardItem? in
            let pasteboardItem = NSPasteboardItem()
            var wroteAny = false
            for representation in item.representations {
                let type = NSPasteboard.PasteboardType(representation.type)
                pasteboardItem.setData(representation.data, forType: type)
                wroteAny = true
            }
            return wroteAny ? pasteboardItem : nil
        }
        guard !restoredItems.isEmpty else { return false }
        pasteboard.writeObjects(restoredItems)
        return true
    }

    private func shouldStorePasteboardType(_ type: NSPasteboard.PasteboardType) -> Bool {
        let rawValue = type.rawValue.lowercased()
        if rawValue.contains("file-url") || rawValue.contains("filename") {
            return false
        }
        if rawValue.contains("tiff") || rawValue.contains("png") || rawValue.contains("pdf") {
            return false
        }
        return true
    }
}
