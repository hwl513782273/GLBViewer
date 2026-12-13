// GLB查看器 - 主界面
// 用途：品牌头 + 四栏布局（目录列表 | 素材网格 | 3D 查看器 | 信息栏），其中 1/2/4 栏可收起
// 调用时机：应用主窗口
import SwiftUI
import WebKit
import AppKit
import UniformTypeIdentifiers

// MARK: - 主布局
struct MainView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    // v1.6 分栏显隐：与 BrandHeader 共用同一批 @AppStorage 键（改一处两边同步）
    @AppStorage("showFolders") private var showFolders = true
    @AppStorage("showFiles") private var showFiles = true
    @AppStorage("showInfo") private var showInfo = true

    var body: some View {
        VStack(spacing: 0) {
            BrandHeader(appDelegateRef: {
                (NSApp.delegate as? AppDelegate)?.showAbout()
            }, onPickFolder: pickFolder, onDsts: toggleDsts)
            Divider()
            HSplitView {
                /* 第 1 栏 目录 / 第 2 栏 素材：条件渲染，收起后宽度直接让给视口 */
                if showFolders {
                    ResourceTree().frame(minWidth: 180, maxWidth: 320)
                }
                if showFiles {
                    FileGrid().frame(minWidth: 220, maxWidth: 380)
                }
                /* 第 3 栏 视口 + 第 4 栏 信息（信息栏是网页层，随第 3 栏一起） */
                ViewerPane().frame(minWidth: 420)
            }
        }
        /* 第 4 栏在网页内部：显隐要经桥接下发；启动时按上次状态恢复一次 */
        .onAppear { state.bridge?.setInfoPanel(showInfo) }
        .onChange(of: showInfo) { v in state.bridge?.setInfoPanel(v) }
        .sheet(isPresented: Binding(get: { state.previewURL != nil },
                                    set: { if !$0 { state.previewURL = nil } })) {
            ImagePreview(url: state.previewURL)
        }
    }

    // 选择根目录：NSOpenPanel 选文件夹
    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.message = "选择素材根目录（默认为数码新世纪 rig 目录）"
        if p.runModal() == .OK, let url = p.url {
            state.setRoot(url)
        }
    }

    // v1.8：dsts 渲染模式进出（dsts-viewer 整站内嵌，游戏原版 cel 渲染）
    private func toggleDsts() {
        if state.dstsMode {
            state.backToNative()
        } else {
            state.openDsts(slug: nil)   // 空 slug = 图鉴首页，模型在 dsts-viewer 界面里选
        }
    }
}

// MARK: - 左栏：资源树（v1.9 Blender 式整库浏览）
// 用途：整棵模型库逐层展开浏览，替代原「仅一层目录列表」。
//       懒枚举：只枚举已展开的目录（根目录可能是整个家目录，不能一次性扫全库）。
//       搜索：后台线程递归找全部 GLB（上限 300 条防卡），点结果直接加载。
struct ResourceTree: View {
    @EnvironmentObject var state: AppState
    // 展开状态持久化（@AppStorage）：本环境 SwiftUI 会重建视图导致 @State 丢失，
    // 且顺带让用户的展开状态跨会话保留。存 JSON 字符串数组（路径）。
    @AppStorage("treeExpanded") private var expandedList: String = "[]"

    private var expanded: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: Data(expandedList.utf8))) ?? [])
    }
    @State private var filter = ""
    @State private var filterResults: [URL] = []        // 搜索结果
    @State private var searching = false
    @State private var searchTask: DispatchWorkItem?

    // 可见行（扁平化：只展开到已展开的层级）
    struct Row: Identifiable {
        let id: String        // url.path
        let url: URL
        let name: String
        let depth: Int
        let isFolder: Bool
        let isExpanded: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("资源树").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
            }.padding(8)
            TextField("搜索 GLB（全库）", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 8)
                .onChange(of: filter) { v in scheduleFilter(v) }
            if filter.isEmpty {
                treeList
            } else {
                resultList
            }
        }
    }

    // MARK: 树视图

    private var treeList: some View {
        List {
            ForEach(visibleRows) { row in
                rowView(row)
            }
        }
        .listStyle(.sidebar)
    }

    private func rowView(_ row: Row) -> some View {
        Button {
            if row.isFolder {
                toggle(row.url)
                state.selectedFolder = row.url
                state.reloadEntries()
            } else {
                state.openGlbSmart(row.url)
            }
        } label: {
            HStack(spacing: 4) {
                if row.isFolder {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Image(systemName: "folder.fill").font(.system(size: 13)).foregroundStyle(.blue)
                } else {
                    Image(systemName: "cube.transparent.fill")
                        .font(.system(size: 12)).foregroundStyle(.mint)
                        .frame(width: 10)
                }
                Text(row.name).lineLimit(1)
                    .foregroundStyle(row.isFolder ? Color.primary : Color.mint)
            }
            .padding(.leading, CGFloat(row.depth) * 12)
        }
        .buttonStyle(.plain)
    }

    // 展开状态切换（写回持久化 JSON）
    private func toggle(_ url: URL) {
        var s = expanded
        if s.contains(url.path) { s.remove(url.path) } else { s.insert(url.path) }
        expandedList = (try? String(data: JSONEncoder().encode(Array(s)), encoding: .utf8)) ?? "[]"
    }

    // 懒枚举：从根向下走，只进已展开的目录
    private var visibleRows: [Row] {
        var rows: [Row] = []
        func walk(_ dir: URL, depth: Int) {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]) else { return }
            let folders = items.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let files = items.filter { !folders.contains($0) }
                .filter { $0.pathExtension.lowercased() == "glb" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for f in folders {
                let isOpen = expanded.contains(f.path)
                rows.append(Row(id: f.path, url: f, name: f.lastPathComponent,
                                depth: depth, isFolder: true, isExpanded: isOpen))
                if isOpen { walk(f, depth: depth + 1) }
            }
            for f in files {
                rows.append(Row(id: f.path, url: f, name: f.lastPathComponent,
                                depth: depth, isFolder: false, isExpanded: false))
            }
        }
        walk(state.rootURL, depth: 0)
        return rows
    }

    // MARK: 搜索视图

    private var resultList: some View {
        VStack(spacing: 0) {
            if searching && filterResults.isEmpty {
                VStack { Spacer(); Text("搜索中…").font(.footnote).foregroundStyle(.secondary); Spacer() }
            } else if filterResults.isEmpty {
                VStack { Spacer(); Text("无匹配 GLB").font(.footnote).foregroundStyle(.secondary); Spacer() }
            } else {
                List(filterResults, id: \.path) { url in
                    Button {
                        state.openGlbSmart(url)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(url.deletingPathExtension().lastPathComponent)
                                .font(.system(size: 12)).lineLimit(1)
                                .foregroundStyle(.mint)
                            Text(relPath(url)).font(.system(size: 9))
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
                Text("\(filterResults.count) 个结果").font(.caption2).foregroundStyle(.secondary)
                    .padding(4)
            }
        }
    }

    // 相对根目录的路径（供搜索结果展示上下文）
    private func relPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: state.rootURL.path + "/", with: "")
    }

    // 后台全库搜索（防 UI 卡顿）：只搜 glb，上限 300 条
    private func scheduleFilter(_ q: String) {
        searchTask?.cancel()
        guard !q.isEmpty else {
            filterResults = []
            searching = false
            return
        }
        searching = true
        let root = state.rootURL
        var task: DispatchWorkItem!
        task = DispatchWorkItem {
            var results: [URL] = []
            let fm = FileManager.default
            let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                           options: [.skipsHiddenFiles])
            while let item = enumerator?.nextObject() as? URL {
                if task.isCancelled || results.count >= 300 { break }
                if item.pathExtension.lowercased() == "glb",
                   item.lastPathComponent.localizedCaseInsensitiveContains(q) {
                    results.append(item)
                }
            }
            guard !task.isCancelled else { return }
            DispatchQueue.main.async {
                self.filterResults = results
                self.searching = false
            }
        }
        searchTask = task
        DispatchQueue.global(qos: .userInitiated).async(execute: task)
    }
}

// MARK: - 中栏：素材网格
struct FileGrid: View {
    @EnvironmentObject var state: AppState

    // 面包屑：根目录到当前位置的相对路径
    private var breadcrumb: String {
        let rel = state.selectedFolder.path.replacingOccurrences(of: state.rootURL.path, with: "")
        return rel.isEmpty ? "/" : rel
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                // 返回上级（防御：根目录不可再退）
                Button {
                    guard state.selectedFolder != state.rootURL else { return }
                    state.selectedFolder = state.selectedFolder.deletingLastPathComponent()
                } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .disabled(state.selectedFolder == state.rootURL)
                Text(breadcrumb).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("\(state.entries.count) 项").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(8)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                    ForEach(state.entries) { entry in
                        FileTile(entry: entry)
                    }
                }
                .padding(8)
            }
        }
        .onChange(of: state.selectedFolder) { state.reloadEntries() }
    }
}

// MARK: - 单个素材块
struct FileTile: View {
    let entry: FileEntry
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                content
                // glb 右上角「+」= 叠加到场景（不清场）
                if entry.kind == .glb {
                    Button {
                        state.bridge?.loadModel(entry.url, replace: false)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.blue, .white)
                    }
                    .buttonStyle(.plain)
                    .offset(x: 4, y: -4)
                    .help("叠加到当前场景（不清空）")
                }
            }
            Text(entry.name)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(entry.kind == .folder ? "文件夹" : state.sizeText(entry.size))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
        .onTapGesture { handleTap() }
        // PNG 右键：直接贴到当前选中模型（v1.2 手动贴图）
        .contextMenu {
            if entry.kind == .png {
                Button("贴到当前模型") { state.bridge?.applyManualTexture(entry.url) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch entry.kind {
        case .folder:
            Image(systemName: "folder.fill").font(.system(size: 30)).foregroundStyle(.blue)
        case .png:
            // PNG 缩略图（等比缩放裁到 72pt）
            Image(nsImage: state.thumbnail(for: entry.url))
                .resizable().aspectRatio(contentMode: .fill)
                .frame(width: 72, height: 72)
                .clipped().cornerRadius(6)
        case .glb:
            VStack(spacing: 2) {
                Image(systemName: "cube.transparent.fill").font(.system(size: 26)).foregroundStyle(.mint)
                Text("GLB").font(.system(size: 9, weight: .bold)).foregroundStyle(.mint)
            }.frame(width: 72, height: 72)
        case .other:
            Image(systemName: "doc").font(.system(size: 28)).foregroundStyle(.secondary)
        }
    }

    private func handleTap() {
        switch entry.kind {
        case .folder:
            state.selectedFolder = entry.url      // 进入子文件夹
        case .png:
            state.previewURL = entry.url          // 大图预览
        case .glb:
            // dsts-opt 树 = 切 dsts 渲染模式；⌘点击 = 叠加（仅原版模式）；普通点击 = 替换加载
            if state.loadOpenedDstsAware(entry.url) { return }
            let add = NSEvent.modifierFlags.contains(.command)
            state.bridge?.loadModel(entry.url, replace: !add)
        case .other:
            break
        }
    }
}
