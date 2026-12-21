import SwiftUI

/// 沙盒 Windows 风文件对话框：浏览应用区（Documents/导入、Documents/导出、
/// Documents 根），外部文件经「从外部导入…」走系统文档选择器归档进应用区再选。
/// 保存模式：文件名 + 类型下拉，后缀精确强制，覆盖需确认。
/// 对应安卓 WinFileDialog.kt（iOS 沙盒不能浏览全盘，根目录为应用区）。

enum WinDialogMode {
    case open
    case save
}

struct WinFileType: Identifiable {
    var label: String
    var extensions: [String] // 空 = 所有文件
    var id: String { label }
}

struct WinDialogRequest: Identifiable {
    var title: String
    var mode: WinDialogMode
    var multiSelect: Bool = false
    var types: [WinFileType]
    var initialFileName: String = ""
    var confirmLabel: String = "打开"
    let id = UUID()
}

private enum WinSortKey: String, CaseIterable {
    case name = "名称"
    case date = "修改日期"
    case type = "类型"
    case size = "大小"
}

private struct WinNavEntry: Identifiable {
    var label: String
    var dir: URL
    var id: String { dir.path }
}

private struct WinFileItem: Identifiable {
    var url: URL
    var isDirectory: Bool
    var size: Int64
    var modified: Date
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var ext: String { url.pathExtension.lowercased() }
}

struct WinFileDialog: View {
    let request: WinDialogRequest
    /// 外部导入入口：调用方弹系统文档选择器，归档后回调刷新（返回归档文件 URL 列表）。
    let onExternalImport: (@escaping ([URL]) -> Void) -> Void
    let onConfirm: ([URL]) -> Void
    let onDismiss: () -> Void

    @State private var currentDir: URL = AppFiles.importDir
    @State private var history: [URL] = []
    @State private var historyIndex: Int = -1
    @State private var items: [WinFileItem] = []
    @State private var selection: Set<String> = []
    @State private var searchText: String = ""
    @State private var sortKey: WinSortKey = .name
    @State private var sortAscending: Bool = true
    @State private var typeIndex: Int = 0
    @State private var fileNameText: String = ""
    @State private var overwriteTarget: URL? = nil
    @State private var showNewFolder: Bool = false
    @State private var newFolderName: String = ""
    @State private var refreshToken: Int = 0

    private var navEntries: [WinNavEntry] {
        [
            WinNavEntry(label: "导入", dir: AppFiles.importDir),
            WinNavEntry(label: "导出", dir: AppFiles.exportDir),
            WinNavEntry(label: "文档", dir: AppFiles.documentsDir),
        ]
    }

    private var currentType: WinFileType {
        request.types[min(typeIndex, request.types.count - 1)]
    }

    private var visibleItems: [WinFileItem] {
        var list = items.filter { item in
            if item.isDirectory { return true }
            if currentType.extensions.isEmpty { return true }
            return currentType.extensions.contains(item.ext)
        }
        if !searchText.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
            }
        }
        list.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let result: Bool
            switch sortKey {
            case .name:
                result = a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date:
                result = a.modified < b.modified
            case .type:
                result = a.ext < b.ext
            case .size:
                result = a.size < b.size
            }
            return sortAscending ? result : !result
        }
        return list
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                // 窄屏（<600pt，如 iPhone 竖屏）：左导航收成顶部横向胶囊，
                // 列表只留名称+大小列（藏日期/类型，同安卓藏列思路）。
                let narrow = geo.size.width < 600
                VStack(spacing: 0) {
                    toolbarRow(narrow: narrow)
                    Divider()
                    if narrow {
                        navCapsules
                        Divider()
                        breadcrumbRow
                        Divider()
                        sortHeader(narrow: true)
                        Divider()
                        fileList(narrow: true)
                    } else {
                        HStack(spacing: 0) {
                            navColumn
                            Divider()
                            VStack(spacing: 0) {
                                breadcrumbRow
                                Divider()
                                sortHeader(narrow: false)
                                Divider()
                                fileList(narrow: false)
                            }
                        }
                    }
                    Divider()
                    bottomRow(narrow: narrow)
                }
            }
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .tint(Color.mapGreen)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onDismiss() }
                }
            }
        }
        .onAppear {
            AppFiles.ensureDirectories()
            currentDir = request.mode == .save
                ? AppFiles.exportDir : AppFiles.importDir
            history = [currentDir]
            historyIndex = 0
            fileNameText = request.initialFileName
            reload()
        }
        .alert("确认另存为", isPresented: Binding(
            get: { overwriteTarget != nil },
            set: { if !$0 { overwriteTarget = nil } }
        )) {
            Button("替换", role: .destructive) {
                if let target = overwriteTarget {
                    overwriteTarget = nil
                    onConfirm([target])
                }
            }
            Button("取消", role: .cancel) { overwriteTarget = nil }
        } message: {
            Text("「\(overwriteTarget?.lastPathComponent ?? "")」已存在，要替换它吗？")
        }
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("创建") { createFolder() }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 顶部工具行（后退/前进/上移/刷新/搜索/外部导入/新建文件夹）

    private func toolbarRow(narrow: Bool) -> some View {
        HStack(spacing: 6) {
            Button { goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(historyIndex <= 0)
                .accessibilityLabel("后退")
            Button { goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(historyIndex >= history.count - 1)
                .accessibilityLabel("前进")
            Button { goUp() } label: { Image(systemName: "arrow.up") }
                .disabled(!canGoUp)
                .accessibilityLabel("上一级")
            Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("刷新")
            TextField("搜索当前文件夹", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            Button(narrow ? "外部导入…" : "从外部导入…") {
                onExternalImport { archived in
                    currentDir = AppFiles.importDir
                    pushHistory(currentDir)
                    reload()
                    selection = Set(archived.map { $0.path })
                    if request.mode == .open, !archived.isEmpty {
                        // 归档后直接选中，方便一键打开
                        refreshToken += 1
                    }
                }
            }
            .buttonStyle(.bordered)
            Button(narrow ? "新建" : "新建文件夹") {
                newFolderName = ""
                showNewFolder = true
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var navColumn: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("快速访问")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 8)
            ForEach(navEntries) { entry in
                Button {
                    navigate(to: entry.dir)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.yellow)
                        Text(entry.label)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(
                        currentDir.path == entry.dir.path
                            ? Color.mapGreen.opacity(0.15) : Color.clear
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("应用区文件在「文件」App 的本应用目录里也能看到。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(10)
        }
        .frame(width: 150)
    }

    /// 窄屏顶部横向胶囊导航（替代左栏）。
    private var navCapsules: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(navEntries) { entry in
                    let selected = currentDir.path == entry.dir.path
                    Button {
                        navigate(to: entry.dir)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.yellow)
                            Text(entry.label)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(
                            selected
                                ? Color.mapGreen.opacity(0.18)
                                : Color.capsuleBackground
                        )
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开\(entry.label)文件夹")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private var breadcrumbRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(breadcrumbDirs, id: \.path) { dir in
                    Button(breadcrumbLabel(dir)) { navigate(to: dir) }
                        .buttonStyle(.plain)
                        .font(.callout)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func sortHeader(narrow: Bool) -> some View {
        HStack(spacing: 0) {
            sortButton(.name).frame(maxWidth: .infinity, alignment: .leading)
            if !narrow {
                sortButton(.date).frame(width: 130, alignment: .leading)
                sortButton(.type).frame(width: 90, alignment: .leading)
            }
            sortButton(.size).frame(width: 80, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func sortButton(_ key: WinSortKey) -> some View {
        Button {
            if sortKey == key {
                sortAscending.toggle()
            } else {
                sortKey = key
                sortAscending = true
            }
        } label: {
            HStack(spacing: 2) {
                Text(key.rawValue)
                if sortKey == key {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func fileList(narrow: Bool) -> some View {
        Group {
            if visibleItems.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(request.mode == .save
                        ? "这个文件夹是空的，填好文件名点保存即可"
                        : "没有符合类型的文件，点「从外部导入…」添加")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(visibleItems) { item in
                    Button { tap(item) } label: {
                        fileRow(item, narrow: narrow)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(
                        selection.contains(item.url.path)
                            ? Color.mapGreen.opacity(0.15) : Color.clear
                    )
                }
                .listStyle(.plain)
            }
        }
        .id(refreshToken)
    }

    private func fileRow(_ item: WinFileItem, narrow: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.isDirectory ? "folder.fill" : fileIcon(item.ext))
                .foregroundStyle(item.isDirectory ? Color.yellow : Color.mapGreen)
                .frame(width: 22)
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !narrow {
                Text(formatDate(item.modified))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .leading)
                Text(item.isDirectory ? "文件夹" : fileTypeLabel(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .leading)
            }
            Text(item.isDirectory ? "" : formatSize(item.size))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func bottomRow(narrow: Bool) -> some View {
        Group {
            if narrow {
                VStack(alignment: .leading, spacing: 8) {
                    bottomLeading
                    HStack(spacing: 8) {
                        typePicker
                        Spacer()
                        cancelButton
                        confirmButton
                    }
                }
            } else {
                HStack(spacing: 8) {
                    bottomLeading
                    if request.mode == .open { Spacer() }
                    typePicker
                    cancelButton
                    confirmButton
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var bottomLeading: some View {
        if request.mode == .save {
            HStack(spacing: 8) {
                Text("文件名:")
                TextField("文件名", text: $fileNameText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
        } else {
            Text(selectionSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var typePicker: some View {
        Picker("类型", selection: $typeIndex) {
            ForEach(Array(request.types.enumerated()), id: \.offset) { index, type in
                Text(type.label).tag(index)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .accessibilityLabel("文件类型")
    }

    private var cancelButton: some View {
        Button("取消") { onDismiss() }
            .buttonStyle(.bordered)
    }

    private var confirmButton: some View {
        Button(request.mode == .save ? "保存" : request.confirmLabel) {
            confirm()
        }
        .buttonStyle(.borderedProminent)
        .disabled(request.mode == .open && selection.isEmpty)
        .accessibilityLabel(request.mode == .save ? "保存" : "打开所选文件")
    }

    private var selectionSummary: String {
        if selection.isEmpty { return "未选择文件" }
        let names = visibleItems
            .filter { selection.contains($0.url.path) }
            .map { $0.name }
        if names.count == 1 { return names[0] }
        return "已选 \(selection.count) 个文件"
    }

    // MARK: - 导航与选择

    private var canGoUp: Bool {
        currentDir.path != AppFiles.documentsDir.path &&
            currentDir.path.hasPrefix(AppFiles.documentsDir.path)
    }

    private var breadcrumbDirs: [URL] {
        var dirs: [URL] = []
        var dir = currentDir
        while true {
            dirs.append(dir)
            if dir.path == AppFiles.documentsDir.path { break }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
            if !dir.path.hasPrefix(AppFiles.documentsDir.path) { break }
        }
        return dirs.reversed()
    }

    private func breadcrumbLabel(_ dir: URL) -> String {
        if dir.path == AppFiles.documentsDir.path { return "文档" }
        return dir.lastPathComponent
    }

    private func navigate(to dir: URL) {
        guard dir.path != currentDir.path else { return }
        currentDir = dir
        pushHistory(dir)
        selection = []
        reload()
    }

    private func pushHistory(_ dir: URL) {
        if historyIndex < history.count - 1 {
            history = Array(history[0...historyIndex])
        }
        history.append(dir)
        historyIndex = history.count - 1
    }

    private func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        currentDir = history[historyIndex]
        selection = []
        reload()
    }

    private func goForward() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        currentDir = history[historyIndex]
        selection = []
        reload()
    }

    private func goUp() {
        guard canGoUp else { return }
        navigate(to: currentDir.deletingLastPathComponent())
    }

    private func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(
            at: currentDir,
            includingPropertiesForKeys: [
                .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
            ]
        )) ?? []
        items = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [
                .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
            ])
            return WinFileItem(
                url: url,
                isDirectory: values?.isDirectory ?? false,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
            )
        }
    }

    private func tap(_ item: WinFileItem) {
        if item.isDirectory {
            navigate(to: item.url)
            return
        }
        if request.mode == .save {
            fileNameText = item.name
            selection = [item.url.path]
            return
        }
        if request.multiSelect {
            if selection.contains(item.url.path) {
                selection.remove(item.url.path)
            } else {
                selection.insert(item.url.path)
            }
        } else {
            // 单选模式点文件直接打开，不用再点确认
            selection = [item.url.path]
            onConfirm([item.url])
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let dir = currentDir.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: false
        )
        reload()
    }

    private func confirm() {
        if request.mode == .open {
            let files = visibleItems
                .filter { selection.contains($0.url.path) && !$0.isDirectory }
                .map { $0.url }
            // 选择可能来自外部导入归档（不在当前可见列表时按路径还原）
            let chosen = files.isEmpty
                ? selection.map { URL(fileURLWithPath: $0) }
                : files
            guard !chosen.isEmpty else { return }
            onConfirm(chosen)
            return
        }
        // 保存：后缀精确强制（与安卓 ensureExtension 一致）
        let finalName = ensureExtension(
            typedName: fileNameText, type: currentType
        )
        guard !finalName.isEmpty else { return }
        let dest = currentDir.appendingPathComponent(finalName)
        if FileManager.default.fileExists(atPath: dest.path) {
            overwriteTarget = dest
        } else {
            onConfirm([dest])
        }
    }

    /// 后缀精确：已带正确后缀保留；带了别的后缀替换；没后缀补上。
    private func ensureExtension(typedName: String, type: WinFileType) -> String {
        var name = typedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ext = type.extensions.first else { return name }
        let suffix = "." + ext
        if name.lowercased().hasSuffix(suffix) {
            // 保留用户大小写，但保证后缀小写精确
            name = String(name.dropLast(suffix.count)) + suffix
            return name
        }
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            name = String(name[..<dot])
        }
        if name.isEmpty { name = "未命名" }
        return name + suffix
    }

    // MARK: - 格式化

    private func fileIcon(_ ext: String) -> String {
        switch ext {
        case "mid", "midi": return "music.note"
        case "zip", "mcworld", "mcstructure": return "archivebox.fill"
        case "wav", "mp3", "ogg": return "waveform"
        default: return "doc.fill"
        }
    }

    private func fileTypeLabel(_ item: WinFileItem) -> String {
        switch item.ext {
        case "mid", "midi": return "MIDI 文件"
        case "mcworld": return "国际版世界"
        case "mcstructure": return "MC 结构文件"
        case "zip": return "压缩文件"
        case "wav", "mp3", "ogg": return "音频文件"
        default: return item.ext.isEmpty ? "文件" : item.ext.uppercased() + " 文件"
        }
    }

    private func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.string(from: date)
    }
}
