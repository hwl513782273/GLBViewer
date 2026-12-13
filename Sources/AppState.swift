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
    // v1.8 dsts 渲染模式：webview 正在展示内嵌 dsts-viewer 整站（顶栏按钮切换）
    @Published var dstsMode = false

    // v1.8：桥与 webview 由 AppState 独占持有。
    // 教训：SwiftUI 会在 onOpenURL 等状态变化时重建 NSViewRepresentable（makeNSView 重跑），
    // 若桥/webview 跟着重建，导航会打到被丢弃的旧实例上被静默吞掉。
    private var _bridge: ViewerBridge?
    var bridge: ViewerBridge? {
        get { _ = ensureBridge(); return _bridge }
        set { _bridge = newValue }          // 兼容旧赋值路径（现已不再外部赋值）
    }
    private var webViewStore: WKWebView?

    private func ensureBridge() -> ViewerBridge {
        if let b = _bridge { return b }
        let b = ViewerBridge()
        b.state = self
        _bridge = b
        return b
    }

    // v1.9 路径跳转：输入框状态放 AppState（BrandHeader 绑定；验收通道也要用）
    @Published var pathInput = ""
    @Published var pathInvalid = false

    /// v1.9 路径跳转——~ 展开；文件夹→设为浏览目录（在根外则连根一起换）；glb→直接加载
    func jumpToPath(_ raw: String) {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        p = (p as NSString).expandingTildeInPath
        // 容错：拖拽进来的常带引号
        p = p.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !p.isEmpty else { return }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let url = URL(fileURLWithPath: p).standardizedFileURL
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            pathInvalid = true
            return
        }
        if isDir.boolValue {
            if url.path.hasPrefix(rootURL.path) {
                selectedFolder = url          // 树内：只跳转，不动已保存的根
                reloadEntries()
            } else {
                setRoot(url)                  // 树外：连根一起换
            }
            pathInput = ""
        } else if url.pathExtension.lowercased() == "glb" {
            openGlbSmart(url)                 // glb：直接加载（dsts-opt 树自动切渲染）
            pathInput = ""
        } else {
            pathInvalid = true
        }
    }

    /// v1.9 取（或首次创建）全局唯一 WKWebView。创建时注册 JS 桥、dsts:// 协议并加载原版页面。
    func ensureWebView() -> WKWebView {
        if let w = webViewStore { return w }
        let cfg = WKWebViewConfiguration()
        // 注册 JS 消息通道（页面经 messageHandlers.viewer 上报 ready/loaded/screenshot/nav）
        cfg.userContentController.add(ensureBridge(), name: "viewer")
        // v1.8：dsts 页面 JS 错误捕获——onerror/console.error/unhandledrejection 全转回原生
        let errHook = WKUserScript(source: """
        window.addEventListener('error',function(e){try{window.webkit.messageHandlers.viewer.postMessage({type:'jserr',info:(e.message||'error')+' @'+(e.filename||'')+':'+(e.lineno||0)})}catch(_){}},true);
        window.addEventListener('unhandledrejection',function(e){try{window.webkit.messageHandlers.viewer.postMessage({type:'jserr',info:'rejection: '+(e.reason&&(e.reason.stack||e.reason.message)||e.reason)})}catch(_){}},true);
        (function(){var f=console.error;console.error=function(){try{window.webkit.messageHandlers.viewer.postMessage({type:'jserr',info:'console.error: '+Array.prototype.map.call(arguments,String).join(' ')})}catch(_){}f.apply(console,arguments)}})();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        cfg.userContentController.addUserScript(errHook)
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")   // 透出 App 深色背景
        wv.navigationDelegate = bridge                  // v1.8 导航生命周期日志/调试
        webViewStore = wv
        bridge?.attach(wv, state: self)                 // attach 末尾冲 pending 队列（含双击文件/dsts 页）
        // 首次加载打包进 bundle 的原版离线页面
        if let url = Bundle.main.url(forResource: "index.html", withExtension: nil, subdirectory: "web") {
            wv.loadFileURL(url, allowingReadAccessTo: Bundle.main.resourceURL ?? url.deletingLastPathComponent())
        }
        // v1.8 调试钩子：GLB_DSTS_URL 环境变量 / debugLoadURL 一次性键（HTTP 对照测试用）。
        // 注意：这里不走 SwiftUI onAppear——实测本环境下 onAppear 不触发。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            if let u = ProcessInfo.processInfo.environment["GLB_DSTS_URL"] {
                self.bridge?.loadDstsPage(u)
            } else if let slug = ProcessInfo.processInfo.environment["GLB_DSTS_SLUG"] {
                self.openDsts(slug: slug)   // 走内嵌 HTTP 服务器（LS 启动验收用）
            } else if let p = UserDefaults.standard.string(forKey: "debugGotoPath") {
                UserDefaults.standard.removeObject(forKey: "debugGotoPath")
                self.jumpToPath(p)          // v1.9 路径跳转验收
            } else if let u = UserDefaults.standard.string(forKey: "debugLoadURL") {
                UserDefaults.standard.removeObject(forKey: "debugLoadURL")
                self.bridge?.loadDstsPage(u)
            }
        }
        return wv
    }
    private let thumbCache = NSCache<NSString, NSImage>()
    // v1.5 双击打开：Finder「打开方式」发来的文件，bridge 还没挂上时先排队（防启动时序丢文件）
    private var pendingOpens: [URL] = []
    // v1.8 dsts 页面 URL 排队：bridge 未就绪时存这里，attach 后统一冲
    // （DstsScheme.swift 的 AppState 扩展也要写它，故不能 private）
    var pendingDstsPage: String?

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
        NSLog("[dsts-debug] openFile: \(url.path) bridge=\(bridge != nil)")
        DispatchQueue.main.async {
            guard url.pathExtension.lowercased() == "glb" else { return }
            if self.bridge != nil {
                self.openGlbSmart(url)
            } else {
                if !self.pendingOpens.contains(where: { $0.path == url.path }) {
                    self.pendingOpens.append(url)
                }
            }
        }
    }

    // bridge 挂上后冲排队队列（文件走智能路由：dsts-opt 树进 dsts 模式，其余原版管线）
    func flushPendingOpens() {
        DispatchQueue.main.async {
            NSLog("[dsts-debug] flushPendingOpens: files=\(self.pendingOpens.count) dstsPage=\(self.pendingDstsPage ?? "nil")")
            let q = self.pendingOpens
            self.pendingOpens = []
            for u in q { self.openGlbSmart(u) }
            if let s = self.pendingDstsPage {
                self.pendingDstsPage = nil
                self.bridge?.loadDstsPage(s)
            }
        }
    }

    // v1.8：glb 加载总入口——dsts-opt 树里的自动切 dsts 渲染模式，普通 glb 走原版管线
    func openGlbSmart(_ url: URL) {
        if loadOpenedDstsAware(url) { return }
        loadOpened(url, replace: true)
    }

    // v1.5：原版管线的实际加载动作——加载后左侧素材网格切到文件所在文件夹，方便 ←/→ 浏览同级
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
final class ViewerBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var state: AppState?
    private weak var webView: WKWebView?
    private var pendingJS: [String] = []      // 页面 ready 前的指令队列
    private var pageReady = false
    private var lastGLB: URL?                 // v1.4：最近加载的 glb，←/→ 切换的基准

    // v1.8 调试：导航生命周期（看 dsts:// 顶层导航到底有没有开始）
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        NSLog("[dsts-debug] provisional: \(webView.url?.absoluteString ?? "?")")
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("[dsts-debug] provisional FAIL: \(error.localizedDescription)")
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        NSLog("[dsts-debug] didFinish: \(webView.url?.absoluteString ?? "?")")
    }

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

    // v1.8：状态条提示（openDsts 失败等场景用）
    func reportStatus(_ s: String) { state?.status = s }

    // v1.8：切到内嵌 dsts-viewer 页面（dsts:// 自定义协议，DstsSchemeHandler 供文件）
    func loadDstsPage(_ urlString: String) {
        NSLog("[dsts-debug] loadDstsPage: \(urlString) webview=\(webView != nil)")
        guard let wv = webView else {
            // 冷启动竞态：onOpenURL 可能早于 webview 创建，先存队列等 attach 后冲
            state?.pendingDstsPage = urlString
            return
        }
        pageReady = false        // 原页面已卸载，重置就绪状态
        pendingJS = []
        // 实验结论：WKWebView.load() 对自定义 scheme 会静默无效，改走 JS location 导航
        wv.evaluateJavaScript("window.location.href='\(urlString)'", completionHandler: nil)
        NSLog("[dsts-debug] 已下发 JS location 导航")
        // v1.8 探测：导航完成后 5 秒发 evaluateJavaScript，若 4 秒无回调 = JS 主线程被卡死
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            guard let self, let w = self.webView else { return }
            NSLog("[dsts-debug] 心跳1：Swift 主线程活着（导航后 5s）")
            let done = JSProbe()
            w.evaluateJavaScript("String('probe@'+location.href)") { r, err in
                done.flag = true
                NSLog("[dsts-debug] evaluate 回调: 结果=\(r ?? "nil") err=\(err?.localizedDescription ?? "无")")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                NSLog("[dsts-debug] 心跳2：Swift 主线程活着（导航后 9s）")
                if !done.flag { NSLog("[dsts-debug] evaluate 4 秒无响应 → JS 主线程被卡死") }
            }
        }
    }

    // v1.8：从 dsts 模式回到原版查看器页面
    func reloadNativePage() {
        pageReady = false
        pendingJS = []
        if let url = Bundle.main.url(forResource: "index.html", withExtension: nil, subdirectory: "web") {
            webView?.loadFileURL(url, allowingReadAccessTo: Bundle.main.resourceURL ?? url.deletingLastPathComponent())
        }
    }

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
    // v1.6：右侧信息栏显隐（顶部三栏开关驱动）/ 拖拽视角开关（自动化验收可直达）
    func setInfoPanel(_ on: Bool) { eval("window.viewer.setInfoPanel(\(on))") }
    func setFly(_ on: Bool) { eval("window.viewer.setFly(\(on))") }
    // v1.6.6：按名字播放动画（技能动作会自动带出同名特效）
    func playClipByName(_ n: String) { eval("window.viewer.playClipByName('\(n)')") }
    // v1.7.2：切换游戏运镜（用模型自带 cam_* 相机渲染）
    func setGameCam(_ on: Bool) { eval("window.viewer.setGameCam(\(on))") }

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
            case "jserr":
                // v1.8：dsts 页面 JS 错误回传（console.error / onerror / unhandledrejection）
                NSLog("[dsts-jserr] \(body["info"] as? String ?? "")")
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

// v1.8 探测辅助：可变 flag 包装（闭包捕获用）
final class JSProbe { var flag = false }
