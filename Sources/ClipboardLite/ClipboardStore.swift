import AppKit
import Foundation

@MainActor
final class ClipboardStore: ObservableObject {
    @Published private(set) var items: [ClipboardItem] = []
    @Published private(set) var lastSkipMessage: String?
    @Published var settings: ClipboardSettings {
        didSet {
            guard !isRestoringState else { return }
            saveSettings()
            sortItems()
            enforceLimits()
            save()
            if settings.searchOCRContent {
                ensureOCRCacheLoaded()
                backfillOCRIfNeeded()
            } else {
                ocrCache.removeAll(keepingCapacity: false)
                ocrCacheLoaded = false
            }
        }
    }

    private let rootURL: URL
    private let indexURL: URL
    private let settingsURL: URL
    private let payloadsURL: URL
    private let thumbnailsURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var isRestoringState = false
    private var ocrCache: [UUID: String] = [:]
    private var ocrCacheLoaded = false
    private var ocrBackfillRunning = false
    @Published private(set) var ocrBackfillRemaining = 0
    @Published private(set) var ocrBackfillTotal = 0

    init(rootURL: URL? = nil) {
        let environmentOverride = ProcessInfo.processInfo.environment["CLIPBOARD_LITE_HOME"]
        let baseURL: URL
        if let rootURL {
            baseURL = rootURL
        } else if let environmentOverride, !environmentOverride.isEmpty {
            baseURL = URL(fileURLWithPath: environmentOverride, isDirectory: true)
        } else {
            baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ClipboardLite", isDirectory: true)
        }
        self.rootURL = baseURL
        self.indexURL = baseURL.appendingPathComponent("index.json")
        self.settingsURL = baseURL.appendingPathComponent("settings.json")
        self.payloadsURL = baseURL.appendingPathComponent("Payloads", isDirectory: true)
        self.thumbnailsURL = baseURL.appendingPathComponent("Thumbnails", isDirectory: true)
        self.settings = .default

        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601

        createDirectories()
        isRestoringState = true
        loadSettings()
        load()
        isRestoringState = false
        sortItems()
        enforceLimits()
        save()
    }

    func addText(_ text: String, pasteboardPayload: StoredPasteboardPayload? = nil) {
        guard settings.storeText else {
            updateSkip(.typeDisabled(.text))
            return
        }

        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            updateSkip(.empty)
            return
        }

        let data = Data(text.utf8)
        guard data.count <= settings.maxTextBytes else {
            updateSkip(.textTooLarge(data.count))
            return
        }

        let rows = text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        let tabs = text.reduce(0) { $1 == "\t" ? $0 + 1 : $0 }
        guard rows <= settings.maxTableRows && tabs <= settings.maxTableTabs else {
            updateSkip(.tableTooLarge(rows: rows, tabs: tabs))
            return
        }

        if let index = items.firstIndex(where: { $0.kind == .text && readText(for: $0) == text }) {
            updatePasteboardPayload(pasteboardPayload, forItemAt: index)
            refreshCopyTime(at: index)
            return
        }

        let id = UUID()
        let fileName = "\(id.uuidString).txt"
        let pasteboardFileName = pasteboardPayload == nil ? nil : "\(id.uuidString)-pasteboard.json"
        let url = payloadsURL.appendingPathComponent(fileName)

        do {
            try data.write(to: url, options: .atomic)
            if let pasteboardPayload, let pasteboardFileName {
                let payloadData = try encoder.encode(pasteboardPayload)
                try payloadData.write(to: payloadsURL.appendingPathComponent(pasteboardFileName), options: .atomic)
            }
            let item = ClipboardItem(
                id: id,
                kind: .text,
                createdAt: Date(),
                lastCopiedAt: Date(),
                preview: Self.preview(for: text),
                byteSize: data.count,
                pinned: false,
                contentFileName: fileName,
                thumbnailFileName: nil,
                pasteboardFileName: pasteboardFileName
            )
            insert(item)
        } catch {
            lastSkipMessage = "文本保存失败：\(error.localizedDescription)"
        }
    }

    func addImage(_ image: NSImage) {
        guard settings.storeImage else {
            updateSkip(.typeDisabled(.image))
            return
        }

        guard let pngData = image.normalizedPNGData else {
            updateSkip(.unsupported)
            return
        }

        guard pngData.count <= settings.maxImageBytes else {
            updateSkip(.imageTooLarge(pngData.count))
            return
        }

        if let index = items.firstIndex(where: { $0.kind == .image && $0.byteSize == pngData.count }) {
            refreshCopyTime(at: index)
            return
        }

        let id = UUID()
        let fileName = "\(id.uuidString).png"
        let thumbnailName = "\(id.uuidString)-thumb.png"

        do {
            try pngData.write(to: payloadsURL.appendingPathComponent(fileName), options: .atomic)
            if let thumbnailData = image.thumbnail(maxPixel: 240).normalizedPNGData {
                try thumbnailData.write(to: thumbnailsURL.appendingPathComponent(thumbnailName), options: .atomic)
            }

            let item = ClipboardItem(
                id: id,
                kind: .image,
                createdAt: Date(),
                lastCopiedAt: Date(),
                preview: "图片 \(Int(image.size.width)) x \(Int(image.size.height))",
                byteSize: pngData.count,
                pinned: false,
                contentFileName: fileName,
                thumbnailFileName: thumbnailName,
                pasteboardFileName: nil
            )
            insert(item)
            scheduleOCR(for: item)
        } catch {
            lastSkipMessage = "图片保存失败：\(error.localizedDescription)"
        }
    }

    func addFiles(_ urls: [URL]) {
        guard settings.storeFile else {
            updateSkip(.typeDisabled(.file))
            return
        }

        let fileURLs = urls.filter { $0.isFileURL }
        guard !fileURLs.isEmpty else {
            updateSkip(.empty)
            return
        }

        let totalBytes = fileURLs.reduce(0) { $0 + Self.totalFileSize($1) }
        guard totalBytes <= settings.maxFileBytes else {
            updateSkip(.fileTooLarge(totalBytes))
            return
        }

        let paths = fileURLs.map(\.path).sorted()
        if let index = items.firstIndex(where: { $0.kind == .file && originalFilePaths(for: $0) == paths }) {
            refreshCopyTime(at: index)
            return
        }

        let id = UUID()
        let fileName = "\(id.uuidString)-files.json"
        let url = payloadsURL.appendingPathComponent(fileName)
        let fileDirectoryName = "\(id.uuidString)-files"
        let fileDirectoryURL = payloadsURL.appendingPathComponent(fileDirectoryName, isDirectory: true)
        let preview = Self.filePreview(for: fileURLs)

        do {
            try FileManager.default.createDirectory(at: fileDirectoryURL, withIntermediateDirectories: true)
            var entries: [StoredFileEntry] = []
            for sourceURL in fileURLs {
                let destinationURL = uniqueDestinationURL(for: sourceURL.lastPathComponent, in: fileDirectoryURL)
                try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
                entries.append(StoredFileEntry(
                    originalPath: sourceURL.path,
                    storedRelativePath: "\(fileDirectoryName)/\(destinationURL.lastPathComponent)"
                ))
            }
            let payload = StoredFilePayload(files: entries)
            try encoder.encode(payload).write(to: url, options: .atomic)
            let item = ClipboardItem(
                id: id,
                kind: .file,
                createdAt: Date(),
                lastCopiedAt: Date(),
                preview: preview,
                byteSize: totalBytes,
                pinned: false,
                contentFileName: fileName,
                thumbnailFileName: nil,
                pasteboardFileName: nil
            )
            insert(item)
        } catch {
            lastSkipMessage = "文件记录保存失败：\(error.localizedDescription)"
        }
    }

    func text(for item: ClipboardItem) -> String? {
        readText(for: item)
    }

    func image(for item: ClipboardItem) -> NSImage? {
        let url = payloadsURL.appendingPathComponent(item.contentFileName)
        return NSImage(contentsOf: url)
    }

    func fileURLs(for item: ClipboardItem) -> [URL] {
        guard item.kind == .file,
              let data = try? Data(contentsOf: payloadsURL.appendingPathComponent(item.contentFileName)) else {
            return []
        }
        if let payload = try? decoder.decode(StoredFilePayload.self, from: data) {
            return payload.files.map { payloadsURL.appendingPathComponent($0.storedRelativePath) }
        }
        if let paths = try? decoder.decode([String].self, from: data) {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    func originalFilePaths(for item: ClipboardItem) -> [String] {
        guard item.kind == .file,
              let data = try? Data(contentsOf: payloadsURL.appendingPathComponent(item.contentFileName)),
              let payload = try? decoder.decode(StoredFilePayload.self, from: data) else {
            return []
        }
        return payload.files.map(\.originalPath).sorted()
    }

    func pasteboardPayload(for item: ClipboardItem) -> StoredPasteboardPayload? {
        guard let pasteboardFileName = item.pasteboardFileName else { return nil }
        let url = payloadsURL.appendingPathComponent(pasteboardFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(StoredPasteboardPayload.self, from: data)
    }

    func thumbnail(for item: ClipboardItem) -> NSImage? {
        guard let thumbnailFileName = item.thumbnailFileName else { return nil }
        return NSImage(contentsOf: thumbnailsURL.appendingPathComponent(thumbnailFileName))
    }

    func togglePin(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].pinned.toggle()
        sortItems()
        save()
    }

    func delete(_ item: ClipboardItem) {
        removeFiles(for: item)
        items.removeAll { $0.id == item.id }
        save()
    }

    func delete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removing = items.filter { ids.contains($0.id) }
        removing.forEach(removeFiles)
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func clearUnpinned() {
        let removing = items.filter { !$0.pinned }
        removing.forEach(removeFiles)
        items.removeAll { !$0.pinned }
        save()
    }

    func clearAll() {
        items.forEach(removeFiles)
        items.removeAll()
        removeAllCachedFiles()
        save()
    }

    func clear(kinds: Set<ClipboardItemKind>) {
        guard !kinds.isEmpty else { return }
        let removing = items.filter { kinds.contains($0.kind) }
        removing.forEach(removeFiles)
        items.removeAll { kinds.contains($0.kind) }
        removeOrphanedFiles()
        save()
    }

    func updateSettings(_ settings: ClipboardSettings) {
        self.settings = settings
    }

    func updateLastPanelOrigin(_ origin: CGPoint) {
        var updated = settings
        updated.lastPanelX = origin.x
        updated.lastPanelY = origin.y
        settings = updated
    }

    func shouldIgnore(applicationName: String?, bundleIdentifier: String?) -> Bool {
        let rules = settings.ignoredAppsText
            .split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !rules.isEmpty else { return false }

        let candidates = [applicationName, bundleIdentifier]
            .compactMap { $0?.lowercased() }
        return rules.contains { rule in
            candidates.contains { candidate in
                candidate == rule || candidate.contains(rule)
            }
        }
    }

    func clearSkipMessage() {
        lastSkipMessage = nil
    }

    func markCopied(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        refreshCopyTime(at: index)
    }

    private func insert(_ item: ClipboardItem) {
        lastSkipMessage = nil
        items.insert(item, at: 0)
        enforceLimits()
        sortItems()
        save()
    }

    private func refreshCopyTime(at index: Int) {
        items[index].lastCopiedAt = Date()
        lastSkipMessage = nil
        sortItems()
        save()
    }

    private func updatePasteboardPayload(_ payload: StoredPasteboardPayload?, forItemAt index: Int) {
        guard let payload else { return }
        let fileName = items[index].pasteboardFileName ?? "\(items[index].id.uuidString)-pasteboard.json"
        do {
            let data = try encoder.encode(payload)
            try data.write(to: payloadsURL.appendingPathComponent(fileName), options: .atomic)
            items[index].pasteboardFileName = fileName
        } catch {
            lastSkipMessage = "原始剪切板格式保存失败：\(error.localizedDescription)"
        }
    }

    // MARK: - OCR

    func ocrText(for item: ClipboardItem) -> String? {
        guard item.kind == .image else { return nil }
        if let cached = ocrCache[item.id] {
            return cached
        }
        return loadOCRTextFromDisk(for: item.id)
    }

    /// Loads every image item's OCR sidecar into memory once so typing in the
    /// search field never touches the disk per keystroke.
    func ensureOCRCacheLoaded() {
        guard !ocrCacheLoaded else { return }
        ocrCacheLoaded = true
        for item in items where item.kind == .image {
            _ = loadOCRTextFromDisk(for: item.id)
        }
    }

    @discardableResult
    private func loadOCRTextFromDisk(for id: UUID) -> String? {
        let url = ocrFileURL(for: id)
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            return nil
        }
        ocrCache[id] = text
        return text
    }

    private func ocrFileURL(for id: UUID) -> URL {
        payloadsURL.appendingPathComponent("\(id.uuidString)-ocr.txt")
    }

    private func scheduleOCR(for item: ClipboardItem) {
        guard item.kind == .image else { return }
        let imageURL = payloadsURL.appendingPathComponent(item.contentFileName)
        let id = item.id
        Task.detached(priority: .utility) { [weak self] in
            let text = OCRService.recognize(imageAt: imageURL)
            await MainActor.run {
                self?.finishOCR(id: id, text: text)
            }
        }
    }

    private func finishOCR(id: UUID, text: String?) {
        guard let text, !text.isEmpty else { return }
        guard items.contains(where: { $0.id == id }) else { return }
        let url = ocrFileURL(for: id)
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        ocrCache[id] = text
        if settings.searchOCRContent {
            objectWillChange.send()
        }
    }

    /// Recognizes text for existing image items without an OCR sidecar, one
    /// image at a time in the background.
    func backfillOCRIfNeeded() {
        guard !ocrBackfillRunning else { return }
        let pending = items.filter { item in
            item.kind == .image && !FileManager.default.fileExists(atPath: ocrFileURL(for: item.id).path)
        }
        guard !pending.isEmpty else { return }
        ocrBackfillRunning = true
        ocrBackfillTotal = pending.count
        ocrBackfillRemaining = pending.count
        let work: [(id: UUID, imageURL: URL, ocrURL: URL)] = pending.map { item in
            (item.id, payloadsURL.appendingPathComponent(item.contentFileName), ocrFileURL(for: item.id))
        }
        Task.detached(priority: .utility) { [weak self] in
            for entry in work {
                let text = OCRService.recognize(imageAt: entry.imageURL)
                let keepGoing = await MainActor.run { () -> Bool in
                    guard let self else { return false }
                    if let text, !text.isEmpty, self.items.contains(where: { $0.id == entry.id }) {
                        if (try? text.write(to: entry.ocrURL, atomically: true, encoding: .utf8)) != nil {
                            self.ocrCache[entry.id] = text
                        }
                    }
                    self.ocrBackfillRemaining = max(0, self.ocrBackfillRemaining - 1)
                    return true
                }
                if !keepGoing { return }
            }
            await MainActor.run {
                guard let self else { return }
                self.ocrBackfillRunning = false
                self.ocrBackfillTotal = 0
                self.objectWillChange.send()
            }
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let saved = try? decoder.decode([ClipboardItem].self, from: data) else {
            items = []
            return
        }
        items = saved.filter { payloadsURL.appendingPathComponent($0.contentFileName).fileExists }
        recoverOrphanedPayloadItems()
        sortItems()
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsURL),
              let saved = try? decoder.decode(ClipboardSettings.self, from: data) else {
            return
        }
        settings = saved
    }

    private func save() {
        do {
            let data = try encoder.encode(items)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            lastSkipMessage = "索引保存失败：\(error.localizedDescription)"
        }
    }

    private func saveSettings() {
        do {
            let data = try encoder.encode(settings)
            try data.write(to: settingsURL, options: .atomic)
        } catch {
            lastSkipMessage = "配置保存失败：\(error.localizedDescription)"
        }
    }

    private func createDirectories() {
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: payloadsURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
    }

    private func enforceLimits() {
        while items.count > settings.maxItems, let removable = oldestRemovableItem() {
            remove(removable)
        }

        while totalStoredBytes() > settings.maxTotalBytes, let removable = cacheRemovableItem() {
            remove(removable)
        }
    }

    private func totalStoredBytes() -> Int {
        items.reduce(0) { $0 + $1.byteSize }
    }

    private func sortItems() {
        items.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            return $0.lastCopyDate > $1.lastCopyDate
        }
    }

    private func readText(for item: ClipboardItem) -> String? {
        guard item.kind == .text || item.kind == .file else { return nil }
        let url = payloadsURL.appendingPathComponent(item.contentFileName)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func removeFiles(for item: ClipboardItem) {
        try? FileManager.default.removeItem(at: payloadsURL.appendingPathComponent(item.contentFileName))
        if item.kind == .file {
            try? FileManager.default.removeItem(at: fileDirectoryURL(for: item))
        }
        if let thumbnailFileName = item.thumbnailFileName {
            try? FileManager.default.removeItem(at: thumbnailsURL.appendingPathComponent(thumbnailFileName))
        }
        if let pasteboardFileName = item.pasteboardFileName {
            try? FileManager.default.removeItem(at: payloadsURL.appendingPathComponent(pasteboardFileName))
        }
        if item.kind == .image {
            try? FileManager.default.removeItem(at: ocrFileURL(for: item.id))
            ocrCache.removeValue(forKey: item.id)
        }
    }

    private func removeAllCachedFiles() {
        removeContents(of: payloadsURL)
        removeContents(of: thumbnailsURL)
    }

    private func removeOrphanedFiles() {
        var livePayloads = Set(items.map(\.contentFileName))
        livePayloads.formUnion(items.compactMap(\.pasteboardFileName))
        livePayloads.formUnion(items.filter { $0.kind == .file }.map { fileDirectoryURL(for: $0).lastPathComponent })
        livePayloads.formUnion(items.filter { $0.kind == .image }.map { "\($0.id.uuidString)-ocr.txt" })
        let liveThumbnails = Set(items.compactMap(\.thumbnailFileName))
        removeFiles(in: payloadsURL, keeping: livePayloads)
        removeFiles(in: thumbnailsURL, keeping: liveThumbnails)
    }

    private func removeContents(of directory: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        urls.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    private func removeFiles(in directory: URL, keeping liveFileNames: Set<String>) {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls where !liveFileNames.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func recoverOrphanedPayloadItems() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: payloadsURL, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else {
            return
        }

        var liveFileNames = Set(items.map(\.contentFileName))
        let pasteboardFiles = Set(urls.map(\.lastPathComponent).filter { $0.hasSuffix("-pasteboard.json") })

        for url in urls where !liveFileNames.contains(url.lastPathComponent) {
            let fileName = url.lastPathComponent
            if fileName.hasSuffix("-pasteboard.json") || fileName.hasSuffix("-ocr.txt") || url.hasDirectoryPath {
                continue
            }

            if fileName.hasSuffix(".txt"), let recovered = recoverTextItem(from: url, pasteboardFiles: pasteboardFiles) {
                items.append(recovered)
                liveFileNames.insert(fileName)
            } else if fileName.hasSuffix("-files.json"), let recovered = recoverFileItem(from: url) {
                items.append(recovered)
                liveFileNames.insert(fileName)
            } else if fileName.hasSuffix(".png"), let recovered = recoverImageItem(from: url) {
                items.append(recovered)
                liveFileNames.insert(fileName)
            }
        }
    }

    private func recoverTextItem(from url: URL, pasteboardFiles: Set<String>) -> ClipboardItem? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) ?? UUID()
        let pasteboardFileName = pasteboardFiles.contains("\(id.uuidString)-pasteboard.json") ? "\(id.uuidString)-pasteboard.json" : nil
        return ClipboardItem(
            id: id,
            kind: .text,
            createdAt: fileDate(url),
            lastCopiedAt: fileDate(url),
            preview: Self.preview(for: text),
            byteSize: Self.fileSize(url),
            pinned: false,
            contentFileName: url.lastPathComponent,
            thumbnailFileName: nil,
            pasteboardFileName: pasteboardFileName
        )
    }

    private func recoverFileItem(from url: URL) -> ClipboardItem? {
        let idString = url.lastPathComponent.replacingOccurrences(of: "-files.json", with: "")
        let id = UUID(uuidString: idString) ?? UUID()
        let fileURLs = fileURLsFromManifest(url)
        let preview = fileURLs.isEmpty ? "文件" : Self.filePreview(for: fileURLs)
        let byteSize = fileURLs.reduce(0) { $0 + Self.totalFileSize($1) }
        return ClipboardItem(
            id: id,
            kind: .file,
            createdAt: fileDate(url),
            lastCopiedAt: fileDate(url),
            preview: preview,
            byteSize: byteSize,
            pinned: false,
            contentFileName: url.lastPathComponent,
            thumbnailFileName: nil,
            pasteboardFileName: nil
        )
    }

    private func recoverImageItem(from url: URL) -> ClipboardItem? {
        guard let image = NSImage(contentsOf: url) else { return nil }
        let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) ?? UUID()
        let thumbnailName = thumbnailsURL.appendingPathComponent("\(id.uuidString)-thumb.png").fileExists ? "\(id.uuidString)-thumb.png" : nil
        return ClipboardItem(
            id: id,
            kind: .image,
            createdAt: fileDate(url),
            lastCopiedAt: fileDate(url),
            preview: "图片 \(Int(image.size.width)) x \(Int(image.size.height))",
            byteSize: Self.fileSize(url),
            pinned: false,
            contentFileName: url.lastPathComponent,
            thumbnailFileName: thumbnailName,
            pasteboardFileName: nil
        )
    }

    private func fileURLsFromManifest(_ url: URL) -> [URL] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let payload = try? decoder.decode(StoredFilePayload.self, from: data) {
            return payload.files.map { payloadsURL.appendingPathComponent($0.storedRelativePath) }
        }
        if let paths = try? decoder.decode([String].self, from: data) {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    private func fileDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
    }

    private func remove(_ item: ClipboardItem) {
        removeFiles(for: item)
        items.removeAll { $0.id == item.id }
    }

    private func oldestRemovableItem() -> ClipboardItem? {
        items
            .filter { !$0.pinned }
            .min { $0.lastCopyDate < $1.lastCopyDate }
    }

    private func cacheRemovableItem() -> ClipboardItem? {
        for kind in [ClipboardItemKind.file, .image, .text] {
            if let item = items
                .filter({ !$0.pinned && $0.kind == kind })
                .min(by: { $0.lastCopyDate < $1.lastCopyDate }) {
                return item
            }
        }
        return nil
    }

    private func fileDirectoryURL(for item: ClipboardItem) -> URL {
        let manifestName = item.contentFileName
        if manifestName.hasSuffix(".json") {
            return payloadsURL.appendingPathComponent(String(manifestName.dropLast(".json".count)), isDirectory: true)
        }
        return payloadsURL.appendingPathComponent("\(item.id.uuidString)-files", isDirectory: true)
    }

    private func updateSkip(_ reason: ClipboardSkipReason) {
        lastSkipMessage = reason.message
    }

    private static func preview(for text: String) -> String {
        let compact = text
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(compact.prefix(220))
    }

    private func uniqueDestinationURL(for fileName: String, in directory: URL) -> URL {
        let safeName = fileName.isEmpty ? "文件" : fileName
        var destination = directory.appendingPathComponent(safeName)
        guard destination.fileExists else { return destination }

        let base = (safeName as NSString).deletingPathExtension
        let ext = (safeName as NSString).pathExtension
        var counter = 2
        repeat {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            destination = directory.appendingPathComponent(candidate)
            counter += 1
        } while destination.fileExists
        return destination
    }

    private static func fileSize(_ url: URL) -> Int {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey]) else {
            return 0
        }
        return values.fileSize ?? values.totalFileAllocatedSize ?? 0
    }

    private static func totalFileSize(_ url: URL) -> Int {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return 0
        }
        guard isDirectory.boolValue else {
            return fileSize(url)
        }

        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total = 0
        for case let fileURL as URL in enumerator {
            total += fileSize(fileURL)
        }
        return total
    }

    private static func filePreview(for urls: [URL]) -> String {
        guard urls.count > 1 else {
            return urls.first?.lastPathComponent ?? "文件"
        }

        let names = urls.map(\.lastPathComponent).filter { !$0.isEmpty }
        let shown = names.prefix(3).joined(separator: "、")
        if names.count <= 3 {
            return shown
        }
        return "\(shown) 等 \(names.count) 个文件"
    }
}

private extension URL {
    var fileExists: Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

private extension NSImage {
    var normalizedPNGData: Data? {
        guard let tiff = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    func thumbnail(maxPixel: CGFloat) -> NSImage {
        let ratio = min(maxPixel / max(size.width, 1), maxPixel / max(size.height, 1), 1)
        let targetSize = NSSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
        let result = NSImage(size: targetSize)
        result.lockFocus()
        draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1)
        result.unlockFocus()
        return result
    }
}
