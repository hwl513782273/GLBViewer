// GLB查看器 - 内嵌本地 HTTP 服务器
// 用途：给内嵌 dsts-viewer 整站提供同源 HTTP 服务。
//       为什么不用 WKURLSchemeHandler：ES module（<script type=module>）在自定义
//       scheme 下会被 WebKit 静默拦截/不执行（实测），HTTP 同源下一切正常。
//       路由：/models/* → 磁盘模型库；其余 → Resources/dsts 静态文件。
//       只绑 127.0.0.1、随机端口，不对外监听。
import Network
import Foundation

final class LocalHTTPServer {
    static let shared = LocalHTTPServer()

    private var listener: NWListener?
    private(set) var baseURL: URL?          // 如 http://127.0.0.1:53417
    private let queue = DispatchQueue(label: "glbviewer.localhttp", qos: .userInitiated)

    /// 启动（幂等）。端口就绪前最多等 2 秒；失败返回 nil
    @discardableResult
    func startIfNeeded() -> URL? {
        if let b = baseURL { return b }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: .any) else { return nil }
        let ready = DispatchSemaphore(value: 0)
        l.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        l.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.baseURL = l.port.map { URL(string: "http://127.0.0.1:\($0.rawValue)")! }
                ready.signal()
            }
            if case .failed = state { ready.signal() }
        }
        listener = l
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
        return baseURL
    }

    // MARK: - 连接处理

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveRequest(conn, buffer: Data())
    }

    private func receiveRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self, error == nil else { conn.cancel(); return }
            var buf = buffer
            if let d = data { buf.append(d) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                // 头部收齐（GET 无 body，不读 body）
                let headerText = String(data: buf[buf.startIndex..<range.lowerBound], encoding: .utf8) ?? ""
                let path = Self.requestPath(headerText)
                self.respond(conn, path: path)
            } else if buf.count > 65536 {
                conn.cancel()
            } else {
                self.receiveRequest(conn, buffer: buf)
            }
        }
    }

    /// 从请求头第一行 "GET /path?query HTTP/1.1" 提取路径
    static func requestPath(_ header: String) -> String {
        guard let line = header.split(separator: "\r\n").first else { return "/" }
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return "/" }
        return String(parts[1])
    }

    private func respond(_ conn: NWConnection, path rawPath: String) {
        // 去掉 query/fragment，URL 解码（中文目录名）
        let path = rawPath.split(separator: "?").first.map(String.init) ?? "/"
        let decoded = path.removingPercentEncoding ?? path
        let fm = FileManager.default

        let filePath: URL
        if decoded.hasPrefix("/models/") {
            let rel = String(decoded.dropFirst("/models/".count))
            filePath = DstsSchemeHandler.modelsRoot.appendingPathComponent(rel)
        } else {
            let rel = decoded == "/" || decoded == "" ? "index.html" : String(decoded.dropFirst())
            let dist = DstsSchemeHandler.distRoot ?? URL(fileURLWithPath: "/nonexistent-dsts")
            filePath = dist.appendingPathComponent(rel).standardizedFileURL
            // 防目录穿越：必须仍在 dist 目录内
            if !filePath.path.hasPrefix(dist.path) {
                send(conn, code: 403, data: Data(), mime: "text/plain"); return
            }
        }

        guard fm.fileExists(atPath: filePath.path), let data = try? Data(contentsOf: filePath) else {
            send(conn, code: 404, data: Data("not found".utf8), mime: "text/plain"); return
        }
        send(conn, code: 200, data: data, mime: DstsSchemeHandler.mime(for: filePath))
    }

    private func send(_ conn: NWConnection, code: Int, data: Data, mime: String) {
        let header = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "NG")\r\n"
            + "Content-Type: \(mime)\r\n"
            + "Content-Length: \(data.count)\r\n"
            + "Access-Control-Allow-Origin: *\r\n"
            + "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(data)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()   // Connection: close，一次一发
        })
    }
}
