import AppKit
import Carbon
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    var onHotKeyChange: (CustomHotKey) -> Void
    var onIconChange: (MenuBarIconStyle) -> Void
    var onShowPanel: () -> Void
    var onOpenStorage: () -> Void
    @State private var clearText = false
    @State private var clearImage = false
    @State private var clearFile = false
    @State private var showClearConfirmation = false
    @State private var runningApps: [RunningAppChoice] = []
    @State private var selectedRunningAppID = ""

    private var settings: Binding<ClipboardSettings> {
        Binding {
            store.settings
        } set: { newValue in
            let oldHotKey = store.settings.customHotKey
            let oldIcon = store.settings.menuBarIconStyle
            store.updateSettings(newValue)
            if oldHotKey != newValue.customHotKey {
                onHotKeyChange(newValue.customHotKey)
            }
            if oldIcon != newValue.menuBarIconStyle {
                onIconChange(newValue.menuBarIconStyle)
            }
        }
    }

    var body: some View {
        Form {
            Section("快捷操作") {
                HStack {
                    Button {
                        onShowPanel()
                    } label: {
                        Label("打开弹窗面板", systemImage: "rectangle.on.rectangle")
                    }

                    Button {
                        onOpenStorage()
                    } label: {
                        Label("打开存储目录", systemImage: "folder")
                    }
                }
            }

            Section("快捷键") {
                HotKeyRecorder(hotKey: binding(\.customHotKey))
            }

            Section("弹窗") {
                Picker("位置", selection: binding(\.popupPositionMode)) {
                    ForEach(PopupPositionMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Picker("复制方式", selection: binding(\.copyActivationMode)) {
                    ForEach(CopyActivationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Toggle("图片悬停预览", isOn: binding(\.imagePreviewEnabled))
                DecimalField(title: "图片预览延时", value: binding(\.imagePreviewDelaySeconds), range: 0...10, suffix: "秒")
            }

            Section("菜单栏") {
                Picker("图标", selection: binding(\.menuBarIconStyle)) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Label(style.label, systemImage: style.systemImageName).tag(style)
                    }
                }
            }

            Section("存储类型") {
                Toggle("文本", isOn: binding(\.storeText))
                Toggle("图片", isOn: binding(\.storeImage))
                Toggle("文件", isOn: binding(\.storeFile))
            }

            Section("数量与排序") {
                NumberField(title: "最多保存条数", value: binding(\.maxItems), range: 1...50_000, suffix: "条")

                Picker("排序方式", selection: binding(\.sortMode)) {
                    ForEach(ClipboardSortMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }

            Section("大小阈值") {
                MegabyteField(title: "单条文本", bytes: binding(\.maxTextBytes), rangeMB: 0.01...200)
                MegabyteField(title: "单张图片", bytes: binding(\.maxImageBytes), rangeMB: 0.1...500)
                MegabyteField(title: "单次文件", bytes: binding(\.maxFileBytes), rangeMB: 1...10_000)
                MegabyteField(title: "总缓存", bytes: binding(\.maxTotalBytes), rangeMB: 10...50_000)
                NumberField(title: "表格行数阈值", value: binding(\.maxTableRows), range: 1...1_000_000, suffix: "行")
                NumberField(title: "表格制表符阈值", value: binding(\.maxTableTabs), range: 1...2_000_000, suffix: "个")
            }

            Section("忽略应用") {
                Text("每行一个应用名称或 Bundle ID")
                    .foregroundStyle(.secondary)
                HStack {
                    Picker("正在运行的应用", selection: $selectedRunningAppID) {
                        Text("请选择").tag("")
                        ForEach(runningApps) { app in
                            Text(app.displayName).tag(app.id)
                        }
                    }

                    Button("刷新") {
                        refreshRunningApps()
                    }

                    Button("添加") {
                        addSelectedIgnoredApp()
                    }
                    .disabled(selectedRunningAppID.isEmpty)
                }
                TextEditor(text: binding(\.ignoredAppsText))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 72)
            }

            Section("历史记录") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("选择要清除的类型")
                        .foregroundStyle(.secondary)

                    Toggle("文本", isOn: $clearText)
                        .toggleStyle(.checkbox)
                    Toggle("图片", isOn: $clearImage)
                        .toggleStyle(.checkbox)
                    Toggle("文件", isOn: $clearFile)
                        .toggleStyle(.checkbox)
                }

                Button(role: .destructive) {
                    showClearConfirmation = true
                } label: {
                    Label("按选择类型清除历史记录", systemImage: "trash")
                }
                .disabled(selectedClearKinds.isEmpty)
            }
        }
        .formStyle(.grouped)
        .padding(18)
        .frame(width: 560, height: 720)
        .onAppear {
            refreshRunningApps()
        }
        .alert("确认清除历史记录？", isPresented: $showClearConfirmation) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                store.clear(kinds: selectedClearKinds)
            }
        } message: {
            Text("将删除已选择类型的历史记录，此操作不可撤销。")
        }
    }

    private var selectedClearKinds: Set<ClipboardItemKind> {
        var kinds = Set<ClipboardItemKind>()
        if clearText { kinds.insert(.text) }
        if clearImage { kinds.insert(.image) }
        if clearFile { kinds.insert(.file) }
        return kinds
    }

    private func refreshRunningApps() {
        runningApps = NSWorkspace.shared.runningApplications
            .compactMap { app in
                guard let name = app.localizedName, !name.isEmpty else { return nil }
                let bundleID = app.bundleIdentifier ?? ""
                return RunningAppChoice(name: name, bundleIdentifier: bundleID)
            }
            .uniqued()
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func addSelectedIgnoredApp() {
        guard let selected = runningApps.first(where: { $0.id == selectedRunningAppID }) else { return }
        let value = selected.bundleIdentifier.isEmpty ? selected.name : selected.bundleIdentifier
        let existing = store.settings.ignoredAppsText
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !existing.contains(value) else { return }

        var updated = store.settings
        let separator = updated.ignoredAppsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n"
        updated.ignoredAppsText += separator + value
        store.updateSettings(updated)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ClipboardSettings, Value>) -> Binding<Value> {
        Binding {
            settings.wrappedValue[keyPath: keyPath]
        } set: { value in
            var updated = settings.wrappedValue
            updated[keyPath: keyPath] = value
            settings.wrappedValue = updated
        }
    }
}

private struct RunningAppChoice: Identifiable, Equatable, Hashable {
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

private struct HotKeyRecorder: View {
    @Binding var hotKey: CustomHotKey
    @State private var recording = false

    var body: some View {
        HStack {
            Text("弹出面板")
            Spacer()
            Button {
                recording = true
            } label: {
                Text(recording ? "请按下组合键" : hotKey.label)
                    .frame(width: 180)
            }
        }
        .background(
            HotKeyCaptureView(isRecording: $recording) { captured in
                hotKey = captured
            }
            .frame(width: 0, height: 0)
        )
    }
}

private struct HotKeyCaptureView: NSViewRepresentable {
    @Binding var isRecording: Bool
    var onCapture: (CustomHotKey) -> Void

    func makeNSView(context: Context) -> CaptureNSView {
        let view = CaptureNSView()
        view.onKeyDown = { event in
            guard isRecording,
                  let hotKey = CustomHotKey(event: event) else {
                return
            }
            onCapture(hotKey)
            isRecording = false
        }
        return view
    }

    func updateNSView(_ nsView: CaptureNSView, context: Context) {
        nsView.shouldCapture = isRecording
        if isRecording {
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    final class CaptureNSView: NSView {
        var shouldCapture = false
        var onKeyDown: ((NSEvent) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            if shouldCapture {
                onKeyDown?(event)
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

private extension CustomHotKey {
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

private extension NSEvent.ModifierFlags {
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

private struct NumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let suffix: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 120)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .onAppear {
                    text = String(value)
                }
                .onChange(of: value) { _, newValue in
                    if !focused { text = String(newValue) }
                }
            Text(suffix)
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
        }
    }

    private func commit() {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(digits) {
            value = min(max(parsed, range.lowerBound), range.upperBound)
        }
        text = String(value)
    }
}

private struct DecimalField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let suffix: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 120)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .onAppear {
                    text = format(value)
                }
                .onChange(of: value) { _, newValue in
                    if !focused { text = format(newValue) }
                }
            Text(suffix)
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
        }
    }

    private func commit() {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(normalized) {
            value = min(max(parsed, range.lowerBound), range.upperBound)
        }
        text = format(value)
    }

    private func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

private struct MegabyteField: View {
    let title: String
    @Binding var bytes: Int
    let rangeMB: ClosedRange<Double>
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 120)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .onAppear {
                    text = formatMB(bytes)
                }
                .onChange(of: bytes) { _, newValue in
                    if !focused { text = formatMB(newValue) }
                }
            Text("MB")
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
        }
    }

    private func commit() {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(normalized) {
            let clamped = min(max(parsed, rangeMB.lowerBound), rangeMB.upperBound)
            bytes = Int(clamped * 1_024 * 1_024)
        }
        text = formatMB(bytes)
    }

    private func formatMB(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_024 / 1_024
        if mb >= 10 || mb.rounded() == mb {
            return String(format: "%.0f", mb)
        }
        return String(format: "%.2f", mb)
    }
}
