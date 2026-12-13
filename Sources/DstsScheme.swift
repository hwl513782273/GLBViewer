// GLB查看器 - dsts:// 自定义协议处理器
// 用途：把内嵌的 dsts-viewer 整站（Resources/dsts）和磁盘上的模型库
//       （如 dsts-viewer离线版/models，5.8GB 不打包）经同一协议喂给 WKWebView。
//       /models/* → 磁盘模型根目录；其余 → 内嵌 dist 静态文件。
// 调用时机：ViewerWebView 创建 WKWebViewConfiguration 时注册；
//           页面里 fetch('/models/v3/.../xxx.glb') 会落到这里。
import WebKit
import AppKit

// MARK: - dsts:// 协议处理器（静态站点 + 磁盘模型二合一）
final class DstsSchemeHandler: NSObject, WKURLSchemeHandler {

    /// 模型库根目录（磁盘上的 .../models 目录），UserDefaults 可覆盖
    static var modelsRoot: URL {
        if let p = UserDefaults.standard.string(forKey: "dstsModelsRoot"), fm.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return defaultModelsRoot ?? URL(fileURLWithPath: "/nonexistent-models")
    }

    /// 自动探测默认模型库根目录：优先 dsts-viewer离线版 工程目录
    static let defaultModelsRoot: URL? = {
        let candidates = [
            "/Users/banqiu/Downloads/workbuddy 项目/测试/dsts-viewer离线版/models",
            NSHomeDirectory() + "/dsts-viewer离线版/models"
        ]
        return candidates.first { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }()

    /// 内嵌 dist 站点目录（bundle Resources/dsts）
    static var distRoot: URL? {
        Bundle.main.url(forResource: "dsts", withExtension: nil, subdirectory: "Resources")
            ?? Bundle.main.url(forResource: "dsts", withExtension: nil)
    }

    private static let fm = FileManager.default
    private var liveTasks: [ObjectIdentifier: Bool] = [:]   // true=已 stopped，防迟到回调崩溃（task 不可哈希，用对象 id）

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let tid = ObjectIdentifier(task)
        guard let url = task.request.url else { return }
        let path = url.path.isEmpty ? "/" : url.path

        // 记录任务（锁内），随后全部工作转后台队列——大文件（几十 MB glb）绝不在
        // WebKit 线程里同步读+投，这是实测会直接杀进程的操作
        objc_sync_enter(self); liveTasks[tid] = false; objc_sync_exit(self)
        let modelsRoot = Self.modelsRoot
        let distRoot = Self.distRoot

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let filePath: URL
            if path.hasPrefix("/models/") {
                // 模型请求 → 磁盘模型库（URL decode 已由 URL.path 处理）
                let rel = String(path.dropFirst("/models/".count))
                filePath = modelsRoot.appendingPathComponent(rel)
                NSLog("[dsts-debug] scheme request(模型): \(filePath.lastPathComponent)")
            } else if path.hasPrefix("/models") && !path.hasPrefix("/models/") {
                // 兼容根级 /models → 404（模型必须带子路径）
                self.deliver(task, tid) { t in self.fail(t) }
                return
            } else {
                // 静态站点 → 内嵌 dist（/ 或空路径回 index.html）
                let rel = path == "/" ? "index.html" : String(path.dropFirst())
                filePath = (distRoot ?? URL(fileURLWithPath: "/nonexistent-dsts")).appendingPathComponent(rel)
            }

            guard Self.fm.fileExists(atPath: filePath.path),
                  let data = try? Data(contentsOf: filePath) else {
                self.deliver(task, tid) { t in self.fail(t) }
                return
            }
            NSLog("[dsts-debug] 读毕 \(filePath.lastPathComponent) \(data.count)B")
            NSLog("[dsts-debug] 读毕 \(filePath.lastPathComponent) \(data.count)B")
            // 必须用带 CORS 头的 HTTPURLResponse：dist 里的 <script type="module" crossorigin>
            // 以 CORS 模式加载，无 Access-Control-Allow-Origin 会被静默拦截（整个 JS 层不执行）
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Access-Control-Allow-Origin": "*",
                                                      "Access-Control-Allow-Methods": "GET, OPTIONS",
                                                      "Content-Type": Self.mime(for: filePath),
                                                      "Content-Length": String(data.count)])!
            self.deliver(task, tid) { t in
                t.didReceive(resp)
                t.didReceive(data)
                t.didFinish()
            }
            NSLog("[dsts-debug] 投毕 \(filePath.lastPathComponent)")
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        // 页面取消加载（如切换模型）时标记；之后任何 didReceive/didFinish 都不允许再调，
        // 否则 WebKit 直接抛 "task was already stopped" 异常杀进程
        objc_sync_enter(self); defer { objc_sync_exit(self) }
        liveTasks[ObjectIdentifier(task)] = true
    }

    // MARK: 辅助

    /// 在互斥锁内执行 task 回调（若已被 stop 则直接丢弃），确保「回调后无 stop、stop 后无回调」
    private func deliver(_ task: WKURLSchemeTask, _ tid: ObjectIdentifier, _ body: (WKURLSchemeTask) -> Void) {
        objc_sync_enter(self); defer { objc_sync_exit(self) }
        guard liveTasks[tid] != true else {
            liveTasks[tid] = nil      // 清掉已停任务的记录
            return
        }
        body(task)
        liveTasks[tid] = nil
    }

    private func fail(_ task: WKURLSchemeTask) {
        let resp = HTTPURLResponse(url: task.request.url ?? URL(fileURLWithPath: "/"),
                                   statusCode: 404, httpVersion: "HTTP/1.1",
                                   headerFields: ["Access-Control-Allow-Origin": "*"])!
        task.didReceive(resp)
        task.didFinish()
    }

    /// 常见静态资源 MIME（wasm/woff2 供 three.js 与字体使用）
    static func mime(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html": return "text/html"
        case "js":   return "text/javascript"
        case "css":  return "text/css"
        case "json": return "application/json"
        case "png":  return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "svg":  return "image/svg+xml"
        case "ico":  return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "wasm": return "application/wasm"
        case "glb":  return "model/gltf-binary"
        case "gltf": return "model/gltf+json"
        case "txt":  return "text/plain"
        default:     return "application/octet-stream"
        }
    }
}

// MARK: - dsts 模式入口/模型识别（AppState 扩展）
extension AppState {

    /// 打开 dsts-viewer 图鉴首页（slug 为空）或直达某模型（?m=slug）
    /// 站点经内嵌本地 HTTP 服务器提供（ES module 无法在自定义 scheme 下执行，见 LocalServer.swift）
    /// bridge 未就绪（启动竞态）时先排队，attach 后统一冲
    func openDsts(slug: String?) {
        dstsMode = true
        guard let base = LocalHTTPServer.shared.startIfNeeded() else {
            bridge?.reportStatus("❌ 内嵌服务器启动失败")
            return
        }
        var s = base.appendingPathComponent("index.html").absoluteString
        if let slug, !slug.isEmpty {
            // slug 本身就是 URL 安全字符（小写字母/数字/连字符），仅做标准转义兜底
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
            s += "?m=" + enc
        }
        if bridge != nil {
            bridge?.loadDstsPage(s)
        } else {
            pendingDstsPage = s
        }
    }
    /// 返回原版查看器页面
    func backToNative() {
        dstsMode = false
        pendingDstsPage = nil
        bridge?.reloadNativePage()
    }

    /// 识别 dsts-opt 树里的 glb：<…>/models/v3/dsts-opt/<kind>/<slug>/<slug>.glb
    /// 命中则切 dsts 模式并深链加载；普通 glb 返回 false 走原版管线
    func loadOpenedDstsAware(_ url: URL) -> Bool {
        let parts = url.pathComponents
        NSLog("[dsts-debug] loadOpenedDstsAware: \(url.path)")
        guard let i = parts.firstIndex(of: "dsts-opt"),
              i >= 2, parts[i - 1] == "v3", parts[i - 2] == "models",  // 结构必须是 .../models/v3/dsts-opt/...
              i + 2 < parts.count else { return false }
        // 模型库根目录 = 向上取到 .../models 整棵树
        let root = "/" + parts[...(i - 2)].joined(separator: "/")
        let kind = parts[i + 1]                       // digimon / npcs
        let slug = parts[i + 2]                       // 模型文件夹名 == slug == glb stem
        guard ["digimon", "npcs"].contains(kind) else { return false }
        UserDefaults.standard.set(root, forKey: "dstsModelsRoot")
        openDsts(slug: slug)
        return true
    }
}
