// GLB查看器 - 状态与 Web 桥接
// 用途：目录浏览状态、素材枚举、WKWebView JS 桥（加载模型/接收截图）
// 调用时机：主界面各组件共享 AppState；所有模型操作经 ViewerBridge 下发
import SwiftUI
import WebKit
import AppKit

// MARK: - 素材条目
struct FileEntry: Identifiable {
    enum Kind { case folder, glb, png, other }
    let id: String          // 用相对路径字符串做 id（稳定、可去重）
    let url: URL
    let name: String
    let size: Int64
    let kind: Kind
}

// MARK: - 全局状态
final class AppState: ObservableObject {
    // 默认浏览根目录：用户主目录（可在界面里改选任意目录，会记入 UserDefaults）
    static let defaultRoot = NSHomeDirectory()
    static let rootKey = "rootPath"

    @Published var rootURL: URL
    @Published var selectedFolder: URL
    @Published var entries: [FileEntry] = []
    @Published var previewURL: URL?          // PNG 大图预览
    @Published var status: String = ""       // 加载状态提示
    @Published var wireframeOn = false
    @Published var gridOn = true
    @Published var bgIndex = 0               // 0深色 1浅色 2透明
    let bgModes = ["dark", "light", "transparent"]
    // 光照面板（v1.1）：数值与 JS 侧 lightState 一一对应
    @Published var lightKey: Double = 1.1    // 主光强度
    @Published var lightAmb: Double = 0.6    // 环境光强度
    @Published var lightFill: Double = 0.4   // 补光强度
    @Published var lightAz: Double = 45      // 方位角（固定模式）
    @Published var lightEl: Double = 50      // 仰角（固定模式）
    @Published var lightFollow = true        // 跟随相机
    @Published var flatOn = false            // 棱角（平直着色）
    @Published var skeletonOn = false        // 显示骨骼

    weak var bridge: ViewerBridge?
    private let thumbCache = NSCache<NSString, NSImage>()
    // v1.5 双击打开：Finder「打开方式」发来的文件，bridge 还没挂上时先排队（防启动时序丢文件）
    private var pendingOpens: [URL] = []

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.rootKey) ?? Self.defaultRoot
        let fm = FileManager.default
        // 默认目录不存在则退回用户主目录，避免空列表
        let root = fm.fileExists(atPath: saved) ? URL(fileURLWithPath: saved)
                 : URL(fileURLWithPath: NSHomeDirectory())
        rootURL = root
        selectedFolder = root
        reloadEntries()
    }

    // 保存根目录（下次启动记住）
    func setRoot(_ url: URL) {
        rootURL = url
        UserDefaults.standard.set(url.path, forKey: Self.rootKey)
        selectedFolder = url
    }

    // v1.5：Finder 双击 /「打开方式」入口。多选打开时第一个清场加载、其余叠加
    func openFile(_ url: URL) {
        DispatchQueue.main.async {
            guard url.pathExtension.lowercased() == "glb" else { return }
            if let b = self.bridge {
                self.loadOpened(url, replace: true)
            } else {
                if !self.pendingOpens.contains(where: { $0.path == url.path }) {
                    self.pendingOpens.append(url)
                }
            }
        }
    }

    // bridge 挂上后冲排队队列（首个 replace，其余叠加进场景）
    func flushPendingOpens() {
        DispatchQueue.main.async {
            let q = self.pendingOpens
            self.pendingOpens = []
            for (i, u) in q.enumerated() { self.loadOpened(u, replace: i == 0) }
        }
    }

    // v1.5：双击打开的实际加载动作——加载后左侧素材网格切到文件所在文件夹，方便 ←/→ 浏览同级
    private func loadOpened(_ url: URL, replace: Bool) {
        bridge?.loadModel(url, replace: replace)
        let folder = url.deletingLastPathComponent()
        if selectedFolder.path != folder.path {
            selectedFolder = folder
            reloadEntries()
        }
    }

    // 光照滑杆变动 → 全量 JSON 下发给 JS（对象字面量，省去增量对账）
    func pushLight() {
        let json = "{\"key\":\(lightKey),\"amb\":\(lightAmb),\"fill\":\(lightFill),"
                 + "\"az\":\(lightAz),\"el\":\(lightEl),\"follow\":\(lightFollow ? "true" : "false")}"
        bridge?.setLight(json)
    }

    // 根目录下的全部文件夹（供左侧列表，按本地化数字排序）
    var allFolders: [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else { return [] }
        return items.filter { $0.hasDirectoryPath }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // 重新枚举当前文件夹内容：文件夹在前，glb 次之，png 再次
    func reloadEntries() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: selectedFolder, includingPropertiesForKeys: [.fileSizeKey]) else {
            entries = []; return
        }
        let rel = selectedFolder.path.replacingOccurrences(of: rootURL.path + "/", with: "")
        entries = items.map { url -> FileEntry in
            var kind: FileEntry.Kind = .other
            if url.hasDirectoryPath { kind = .folder }
            else if url.pathExtension.lowercased() == "glb" { kind = .glb }
            else if url.pathExtension.lowercased() == "png" { kind = .png }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let nameInRel = rel == selectedFolder.path ? "" : rel + "/"
            return FileEntry(id: nameInRel + url.lastPathComponent,
                             url: url, name: url.lastPathComponent, size: Int64(size), kind: kind)
        }
        .sorted { a, b in
            let rank: [FileEntry.Kind: Int] = [.folder: 0, .glb: 1, .png: 2, .other: 3]
            if rank[a.kind] != rank[b.kind] { return rank[a.kind]! < rank[b.kind]! }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    // 缩略图（NSCache 缓存，网格滚动不重复解码）
    func thumbnail(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let hit = thumbCache.object(forKey: key) { return hit }
        let img = NSImage(contentsOfFile: url.path) ?? NSImage()
        thumbCache.setObject(img, forKey: key)
        return img
    }

    // 面数格式化（KB/MB）
    func sizeText(_ s: Int64) -> String {
        s >= 1024 * 1024 ? String(format: "%.1f MB", Double(s) / 1048576)
        : s >= 1024 ? String(format: "%.0f KB", Double(s) / 1024) : "\(s) B"
    }
}

// MARK: - Web 桥（Swift → JS 指令；JS → Swift 事件）
final class ViewerBridge: NSObject, WKScriptMessageHandler {
    weak var state: AppState?
    private weak var webView: WKWebView?
    private var pendingJS: [String] = []      // 页面 ready 前的指令队列
    private var pageReady = false
    private var lastGLB: URL?                 // v1.4：最近加载的 glb，←/→ 切换的基准

    func attach(_ wv: WKWebView, state: AppState) {
        self.webView = wv
        self.state = state
        // v1.5：双击打开的文件若早于页面就绪，这里补冲队列
        state.flushPendingOpens()
    }

    private func eval(_ js: String) {
        // 页面未 ready 时先入队，ready 后统一冲（防启动时序丢指令）
        if pageReady {
            webView?.evaluateJavaScript(js, completionHandler: nil)
        } else {
            pendingJS.append(js)
        }
    }

    // 加载 GLB：replace=true 清场后加载（单模型）；false 叠加进当前场景
    // v1.2：顺手解析 glb JSON 块，从贴图库算出 mesh/材质→贴图 payload 一并下发
    // v1.4：携带元数据（路径/大小/日期）给右侧信息栏；记录 lastGLB 供 ←/→ 切换
    func loadModel(_ url: URL, replace: Bool) {
        guard url.pathExtension.lowercased() == "glb", let state = state else { return }
        DispatchQueue.main.async {
            guard let data = try? Data(contentsOf: url) else {
                state.status = "❌ 读取失败：\(url.lastPathComponent)"
                return
            }
            self.lastGLB = url
            let id = "m" + UUID().uuidString.prefix(8)
            let name = url.lastPathComponent
            let b64 = data.base64EncodedString()   // base64 字符集安全，可直接内嵌 JS 字符串
            // 自动贴图：映射表命中 → dataURL payload（setTexPayload 先于 addModel 入队，JS 存起来等 parse 完应用）
            let lib = TextureLibrary.shared
            lib.loadIfNeeded()
            var texInfo = ""
            if lib.loaded {
                let r = lib.resolve(glbData: data, stem: url.deletingPathExtension().lastPathComponent)
                var meshDict: [String: String] = [:], matDict: [String: String] = [:]
                for (k, texName) in r.meshTex { if let u = lib.pngDataURL(texName) { meshDict[k] = u } }
                for (k, texName) in r.matTex { if let u = lib.pngDataURL(texName) { matDict[k] = u } }
                if matDict.isEmpty && !r.matTex.isEmpty { texInfo += " ⚠️\(lib.lastErr)" }
                if let payload = try? JSONSerialization.data(withJSONObject: ["mesh": meshDict, "mat": matDict]),
                   let s = String(data: payload, encoding: .utf8), s.count > 8 {
                    // payload 必须先于 addModel 到达（JS 侧先存后用）
                    self.eval("window.viewer.setTexPayload('\(id)',\(s))")
                    texInfo = " · 自动贴图 \(r.matched)/\(r.total)"
                }
            }
            if replace { self.eval("window.viewer.clearScene()") }
            // 特效动画 sidecar（v1.3）：同名包 AnimationClip 解出的位移轨迹，先于 addModel 入队
            var animInfo = ""
            let stem = url.deletingPathExtension().lastPathComponent
            if let doc = EffectAnimLibrary.shared.doc(forStem: stem) {
                let clipJSON: [[String: Any]] = doc.clips.map { c in
                    ["name": c.name,
                     "duration": c.duration ?? 0,
                     "tracks": c.tracks.map { t in
                         ["node": t.node, "prop": t.prop, "comp": t.comp,
                          "times": t.times, "values": t.values] }]
                }
                if let payload = try? JSONSerialization.data(withJSONObject: ["clips": clipJSON]),
                   let s = String(data: payload, encoding: .utf8) {
                    self.eval("window.viewer.setAnimPayload('\(id)',\(s))")
                    animInfo = " · 特效动画 \(doc.clips.count) 条"
                }
            }
            // v1.4 元数据：路径/大小/添加日期（信息栏展示用）
            let df = DateFormatter()
            df.dateFormat = "yyyy/MM/dd HH:mm:ss"
            let date = df.string(from: (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date())
            let meta = "{\"path\":\"\(url.path.escapedForJS)\",\"size\":\"\(state.sizeText(Int64(data.count)))\",\"date\":\"\(date)\"}"
            self.eval("window.viewer.addModel('\(id)','\(name.escapedForJS)',\"\(b64)\",\(meta))")
            state.status = "已加载：\(name)（\(state.sizeText(Int64(data.count)))）\(texInfo)\(animInfo)"
        }
    }

    // v1.4：←/→ 切换资产。以最近加载的 glb 为基准，在其所在文件夹的 glb 列表里前后移动（循环）
    private func navRelative(_ dir: Int) {
        guard let state = state, let cur = lastGLB else { return }
        let folder = cur.deletingLastPathComponent()
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])) ?? []
        let glbs = items
            .filter { $0.pathExtension.lowercased() == "glb" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !glbs.isEmpty else { return }
        let idx = glbs.firstIndex(where: { $0.path == cur.path }) ?? 0
        let next = glbs[(((idx + dir) % glbs.count) + glbs.count) % glbs.count]
        // 让左侧素材网格跟着切到目标所在文件夹
        if state.selectedFolder.path != folder.path {
            state.selectedFolder = folder
            state.reloadEntries()
        }
        loadModel(next, replace: true)
    }

    func clearScene() { eval("window.viewer.clearScene()") }
    func resetCamera() { eval("window.viewer.resetCamera()") }
    func setWireframe(_ on: Bool) { eval("window.viewer.setWireframe(\(on))") }
    // v1.4：渲染模式（tex/nolight/clay/wire）
    func setRenderMode(_ mode: String) { eval("window.viewer.setRenderMode('\(mode)')") }
    func setGrid(_ on: Bool) { eval("window.viewer.setGrid(\(on))") }
    func setBackground(_ mode: String) { eval("window.viewer.setBackground('\(mode)')") }
    // v1.1：棱角/骨骼/光照。光照一次传全量 JSON（对象字面量），JS 侧 Object.assign 合并
    func setFlat(_ on: Bool) { eval("window.viewer.setFlat(\(on))") }
    func setSkeleton(_ on: Bool) { eval("window.viewer.setSkeleton(\(on))") }
    // v1.4.1 轨迹锚点可视化开关（App 自动化/未来 UI 用）
    func setAnchor(_ on: Bool) { eval("window.viewer.setAnchor(\(on))") }
    func setLight(_ json: String) { eval("window.viewer.setLight(\(json))") }

    func screenshot() {
        // JS 回传 dataURL 后弹保存面板
        eval("window.viewer.screenshot()")
    }

    // v1.2 手动贴图：把 PNG 贴到当前选中模型的全部 mesh（拖图进 3D 区 / 右键菜单走这里）
    func applyManualTexture(_ url: URL) {
        DispatchQueue.main.async {
            guard let data = try? Data(contentsOf: url) else {
                self.state?.status = "❌ 贴图读取失败：\(url.lastPathComponent)"
                return
            }
            let dataURL = "data:image/png;base64," + data.base64EncodedString()
            self.eval("window.viewer.applyManualTexture('\(dataURL)')")
            self.state?.status = "贴图：\(url.lastPathComponent)"
        }
    }

    // MARK: JS → Swift 事件
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        DispatchQueue.main.async {
            switch type {
            case "ready":
                self.pageReady = true
                // 冲待发队列（如 GLB_OPEN 启动加载）
                let queue = self.pendingJS
                self.pendingJS = []
                for js in queue { self.webView?.evaluateJavaScript(js, completionHandler: nil) }
                self.state?.status = "渲染内核就绪"
            case "loaded":
                let ok = body["ok"] as? Bool ?? false
                if !ok {
                    let msg = body["msg"] as? String ?? "未知错误"
                    self.state?.status = "❌ 模型加载失败：\(msg)"
                }
            case "debug":
                // v1.3 验收期：轨道绑定诊断直接上状态条（loaded 不覆盖）
                self.state?.status = "[debug] \(body["info"] as? String ?? "")"
            case "nav":
                // v1.4：←/→ 切换资产（JS 键盘事件转发过来）
                self.navRelative(body["dir"] as? Int ?? 1)
            case "screenshot":
                if let dataURL = body["data"] as? String, let idx = dataURL.range(of: "base64,") {
                    let b64 = String(dataURL[idx.upperBound...])
                    if let png = Data(base64Encoded: b64) { self.savePNG(png) }
                }
            default: break
            }
        }
    }

    // 截图保存：默认名 GLB截图_时间戳.png，用户可选位置
    private func savePNG(_ data: Data) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let ts = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        panel.nameFieldStringValue = "GLB截图_\(ts).png"
        panel.begin { resp in
            if resp == .OK, let url = panel.url {
                try? data.write(to: url)
                self.state?.status = "截图已保存：\(url.lastPathComponent)"
            }
        }
    }
}

// MARK: - JS 字符串转义（文件名带中文/引号也安全）
extension String {
    var escapedForJS: String {
        self.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
