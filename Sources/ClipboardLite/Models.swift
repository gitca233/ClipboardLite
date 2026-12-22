import Foundation

enum ClipboardItemKind: String, Codable, CaseIterable {
    case text
    case image
    case file

    var label: String {
        switch self {
        case .text: return "文本"
        case .image: return "图片"
        case .file: return "文件"
        }
    }

    var filterIconName: String {
        switch self {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

struct ClipboardItem: Identifiable, Codable, Equatable {
    let id: UUID
    var kind: ClipboardItemKind
    var createdAt: Date
    var lastCopiedAt: Date?
    var preview: String
    var byteSize: Int
    var pinned: Bool
    var contentFileName: String
    var thumbnailFileName: String?
    var pasteboardFileName: String?

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }

    var firstCopyDate: Date {
        createdAt
    }

    var lastCopyDate: Date {
        lastCopiedAt ?? createdAt
    }
}

struct StoredPasteboardPayload: Codable, Equatable {
    var items: [StoredPasteboardItem]
}

struct StoredPasteboardItem: Codable, Equatable {
    var representations: [StoredPasteboardRepresentation]
}

struct StoredPasteboardRepresentation: Codable, Equatable {
    var type: String
    var data: Data
}

struct StoredFilePayload: Codable, Equatable {
    var files: [StoredFileEntry]
}

struct StoredFileEntry: Codable, Equatable {
    var originalPath: String
    var storedRelativePath: String
}

enum ClipboardSortMode: String, Codable, CaseIterable, Identifiable {
    case lastCopiedAt
    case firstCopiedAt

    var id: String { rawValue }

    var label: String {
        switch self {
        case .lastCopiedAt: return "上次复制时间"
        case .firstCopiedAt: return "首次复制时间"
        }
    }
}

enum PopupPositionMode: String, Codable, CaseIterable, Identifiable {
    case cursor
    case screenCenter
    case lastPosition

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cursor: return "光标附近"
        case .screenCenter: return "屏幕中央"
        case .lastPosition: return "最后位置"
        }
    }
}

enum CopyActivationMode: String, Codable, CaseIterable, Identifiable {
    case singleClick
    case doubleClick

    var id: String { rawValue }

    var label: String {
        switch self {
        case .singleClick: return "单击复制"
        case .doubleClick: return "双击复制"
        }
    }
}

enum MenuBarIconStyle: String, Codable, CaseIterable, Identifiable {
    case clipboard
    case doc
    case sparkles
    case bolt
    case square

    var id: String { rawValue }

    var label: String {
        switch self {
        case .clipboard: return "剪切板"
        case .doc: return "文档"
        case .sparkles: return "星标"
        case .bolt: return "闪电"
        case .square: return "方块"
        }
    }

    var systemImageName: String {
        switch self {
        case .clipboard: return "doc.on.clipboard"
        case .doc: return "doc.text"
        case .sparkles: return "sparkles"
        case .bolt: return "bolt"
        case .square: return "square.grid.2x2"
        }
    }
}

enum ClipboardHotKey: String, Codable, CaseIterable, Identifiable {
    case optionSpace
    case commandShiftV
    case controlOptionV
    case commandOptionV

    var id: String { rawValue }

    var label: String {
        switch self {
        case .optionSpace: return "Option + Space"
        case .commandShiftV: return "Command + Shift + V"
        case .controlOptionV: return "Control + Option + V"
        case .commandOptionV: return "Command + Option + V"
        }
    }
}

struct CustomHotKey: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var label: String

    static let optionSpace = CustomHotKey(keyCode: 49, modifiers: 2_048, label: "Option + Space")
}

struct ClipboardSettings: Codable, Equatable {
    var hotKey: ClipboardHotKey = .optionSpace
    var customHotKey: CustomHotKey = .optionSpace
    var storeText: Bool = true
    var storeImage: Bool = true
    var storeFile: Bool = false
    var sortMode: ClipboardSortMode = .lastCopiedAt
    var popupPositionMode: PopupPositionMode = .cursor
    var copyActivationMode: CopyActivationMode = .singleClick
    var menuBarIconStyle: MenuBarIconStyle = .clipboard
    var imagePreviewEnabled: Bool = true
    var imagePreviewDelaySeconds: Double = 1.0
    var imagePreviewHeight: Int = 260
    var ignoredAppsText: String = ""
    var lastPanelX: Double?
    var lastPanelY: Double?
    var maxTextBytes: Int = 512 * 1024
    var maxImageBytes: Int = 8 * 1024 * 1024
    var maxFileBytes: Int = 64 * 1024 * 1024
    var maxItems: Int = 500
    var maxTotalBytes: Int = 500 * 1024 * 1024
    var maxTableRows: Int = 1_000
    var maxTableTabs: Int = 2_000
    var searchOCRContent: Bool = false

    static let `default` = ClipboardSettings()

    enum CodingKeys: String, CodingKey {
        case hotKey
        case customHotKey
        case storeText
        case storeImage
        case storeFile
        case sortMode
        case popupPositionMode
        case copyActivationMode
        case menuBarIconStyle
        case imagePreviewEnabled
        case imagePreviewDelaySeconds
        case imagePreviewHeight
        case ignoredAppsText
        case lastPanelX
        case lastPanelY
        case maxTextBytes
        case maxImageBytes
        case maxFileBytes
        case maxItems
        case maxTotalBytes
        case maxTableRows
        case maxTableTabs
        case searchOCRContent
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hotKey = try container.decodeIfPresent(ClipboardHotKey.self, forKey: .hotKey) ?? .optionSpace
        customHotKey = try container.decodeIfPresent(CustomHotKey.self, forKey: .customHotKey) ?? hotKey.customHotKey
        storeText = try container.decodeIfPresent(Bool.self, forKey: .storeText) ?? true
        storeImage = try container.decodeIfPresent(Bool.self, forKey: .storeImage) ?? true
        storeFile = try container.decodeIfPresent(Bool.self, forKey: .storeFile) ?? false
        sortMode = try container.decodeIfPresent(ClipboardSortMode.self, forKey: .sortMode) ?? .lastCopiedAt
        popupPositionMode = try container.decodeIfPresent(PopupPositionMode.self, forKey: .popupPositionMode) ?? .cursor
        copyActivationMode = try container.decodeIfPresent(CopyActivationMode.self, forKey: .copyActivationMode) ?? .singleClick
        menuBarIconStyle = try container.decodeIfPresent(MenuBarIconStyle.self, forKey: .menuBarIconStyle) ?? .clipboard
        imagePreviewEnabled = try container.decodeIfPresent(Bool.self, forKey: .imagePreviewEnabled) ?? true
        imagePreviewDelaySeconds = try container.decodeIfPresent(Double.self, forKey: .imagePreviewDelaySeconds) ?? 1.0
        imagePreviewHeight = try container.decodeIfPresent(Int.self, forKey: .imagePreviewHeight) ?? 260
        ignoredAppsText = try container.decodeIfPresent(String.self, forKey: .ignoredAppsText) ?? ""
        lastPanelX = try container.decodeIfPresent(Double.self, forKey: .lastPanelX)
        lastPanelY = try container.decodeIfPresent(Double.self, forKey: .lastPanelY)
        maxTextBytes = try container.decodeIfPresent(Int.self, forKey: .maxTextBytes) ?? 512 * 1024
        maxImageBytes = try container.decodeIfPresent(Int.self, forKey: .maxImageBytes) ?? 8 * 1024 * 1024
        maxFileBytes = try container.decodeIfPresent(Int.self, forKey: .maxFileBytes) ?? 64 * 1024 * 1024
        maxItems = try container.decodeIfPresent(Int.self, forKey: .maxItems) ?? 500
        maxTotalBytes = try container.decodeIfPresent(Int.self, forKey: .maxTotalBytes) ?? 500 * 1024 * 1024
        maxTableRows = try container.decodeIfPresent(Int.self, forKey: .maxTableRows) ?? 1_000
        maxTableTabs = try container.decodeIfPresent(Int.self, forKey: .maxTableTabs) ?? 2_000
        searchOCRContent = try container.decodeIfPresent(Bool.self, forKey: .searchOCRContent) ?? false
    }
}

enum ClipboardSkipReason: Equatable {
    case empty
    case duplicate
    case textTooLarge(Int)
    case tableTooLarge(rows: Int, tabs: Int)
    case imageTooLarge(Int)
    case fileTooLarge(Int)
    case typeDisabled(ClipboardItemKind)
    case unsupported

    var message: String {
        switch self {
        case .empty:
            return "剪切板为空"
        case .duplicate:
            return "重复内容已忽略"
        case .textTooLarge(let bytes):
            return "文本过大，已跳过（\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))）"
        case .tableTooLarge(let rows, let tabs):
            return "疑似大表格，已跳过（\(rows) 行，\(tabs) 个制表符）"
        case .imageTooLarge(let bytes):
            return "图片过大，已跳过（\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))）"
        case .fileTooLarge(let bytes):
            return "文件过大，已跳过（\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))）"
        case .typeDisabled(let kind):
            return "\(kind.label)存储已关闭"
        case .unsupported:
            return "暂不支持该剪切板类型"
        }
    }
}
