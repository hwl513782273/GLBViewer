// GLB查看器 - 贴图库（v1.2 自动贴图）
// 用途：读取 texture_map.json（材质名→贴图名，由 scripts/export_textures.py 生成），
//       解析 glb 的 JSON 块取出 mesh/材质名，算出该模型需要的贴图子集并转 dataURL
// 调用时机：ViewerBridge.loadModel 每次加载 glb 时调用；手动贴图取 PNG 也走这里
import Foundation

final class TextureLibrary {
    static let shared = TextureLibrary()

    struct MatEntry { let main: String; let bundle: String }
    struct TexInfo { let file: String; let w: Int; let h: Int }

    private(set) var materials: [String: [MatEntry]] = [:]  // 材质名 → 多包同名材质（body_0_b_LOD2 这类通用名跨包并存）
    private(set) var textures: [String: TexInfo] = [:]     // 贴图名 → PNG 相对路径
    // 同名包索引：bundle 文件名 → [(材质名, 主贴图名)]（本体 mesh 匹配专用）
    private var bundleIndex: [String: [(String, String)]] = [:]
    private(set) var loaded = false
    private var urlCache: [String: String] = [:]           // 贴图名 → dataURL（进程内缓存）

    // 贴图库根目录：默认 App Support/GLBViewer（与导出器默认输出一致），
    // 可用 defaults textureLibPath 指向别的库（换数据源时用）
    var libRoot: URL {
        if let custom = UserDefaults.standard.string(forKey: "textureLibPath") {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("GLBViewer", isDirectory: true)
    }

    var mapPath: URL { libRoot.appendingPathComponent("texture_map.json") }

    // 读映射表（懒加载，失败静默——没库就维持白模行为）
    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: mapPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let mats = obj["materials"] as? [String: Any] {
            for (name, v) in mats {
                guard let list = v as? [[String: Any]] else { continue }
                var entries: [MatEntry] = []
                for d in list {
                    let main = d["main"] as? String ?? ""
                    guard !main.isEmpty else { continue }
                    let e = MatEntry(main: main, bundle: d["bundle"] as? String ?? "")
                    entries.append(e)
                    bundleIndex[e.bundle, default: []].append((name, main))
                }
                if !entries.isEmpty { materials[name] = entries }
            }
        }
        if let texs = obj["textures"] as? [String: Any] {
            for (name, v) in texs {
                guard let d = v as? [String: Any], let file = d["file"] as? String else { continue }
                textures[name] = TexInfo(file: file,
                                         w: d["w"] as? Int ?? 0, h: d["h"] as? Int ?? 0)
            }
        }
    }

    // MARK: - glb 解析（纯手工读 GLB 头 + JSONSerialization，不引第三方库）
    struct Resolved {
        var meshTex: [String: String] = [:]   // mesh名(去lod) → 贴图名
        var matTex: [String: String] = [:]    // 材质名(去重后缀) → 贴图名
        var matched = 0                        // 命中数（mesh + 材质）
        var total = 0                          // 需求总数
    }

    // GLB chunk0 = JSON：12B 头 + [4B 长度][4B "JSON"][内容]
    private func glbJSON(_ data: Data) -> Data? {
        guard data.count > 24 else { return nil }
        let b = [UInt8](data.prefix(24))
        let chunkLen = Int(b[12]) | Int(b[13]) << 8 | Int(b[14]) << 16 | Int(b[15]) << 24
        let chunkType = (b[16], b[17], b[18], b[19])
        // GLB chunk type 为四字节 ASCII："J","S","O","N" 顺序存储
        guard chunkType == (0x4A, 0x53, 0x4F, 0x4E),
              20 + chunkLen <= data.count else { return nil }
        return data.subdata(in: 20..<20 + chunkLen)
    }

    // 去掉 glb 去重后缀（"s102_zifu_xm 2" → "s102_zifu_xm"）
    private func cleanMat(_ s: String) -> String {
        s.replacingOccurrences(of: " \\d+$", with: "", options: .regularExpression)
    }
    // 去掉 lod 后缀（"body_0_lod0" → "body_0"）
    private func cleanMesh(_ s: String) -> String {
        s.replacingOccurrences(of: "_lod\\d+$", with: "", options: [.regularExpression, .caseInsensitive])
    }
    private func stripLOD(_ s: String) -> String {
        s.replacingOccurrences(of: "_LOD\\d+$", with: "", options: [.regularExpression, .caseInsensitive])
    }

    func resolve(glbData: Data, stem: String) -> Resolved {
        var r = Resolved()
        guard loaded, !materials.isEmpty,
              let jd = glbJSON(glbData),
              let obj = try? JSONSerialization.jsonObject(with: jd) as? [String: Any] else { return r }
        // ★同名包限定：材质 meta 里的 bundle 文件名（去 .ab）== glb 文件名 才可信。
        //   mesh 名（body_0 等）是通用名，跨包前缀匹配会把别的怪的贴图贴上来
        let bundleName = stem + ".ab"
        // 材质名缓存（材质基础名 → 主贴图），同一模型内复用
        var matCache: [String: String] = [:]
        if let mats = obj["materials"] as? [[String: Any]] {
            for m in mats {
                guard let raw = m["name"] as? String else { continue }
                let key = cleanMat(raw)
                r.total += 1
                if let hit = lookupMat(key, bundleName: bundleName, cache: &matCache) {
                    r.matTex[key] = hit; r.matched += 1
                }
            }
        }
        if let meshes = obj["meshes"] as? [[String: Any]] {
            for m in meshes {
                guard let raw = m["name"] as? String else { continue }
                let key = cleanMesh(raw)
                guard !key.isEmpty else { continue }
                r.total += 1
                if let hit = lookupMesh(key, bundleName: bundleName) { r.meshTex[key] = hit; r.matched += 1 }
            }
        }
        return r
    }

    // 材质名 → 主贴图名：同名包命中优先（特效 glb 材质也可能跨包重名），全局第一条兜底
    // ★匿名材质（Material #0 / No Name / Default）跨包重名严重，全局兜底会贴错 → 只认同名包
    private func isGenericMat(_ k: String) -> Bool {
        let lower = k.lowercased()
        return lower.hasPrefix("material #") || lower == "no name"
            || lower.hasPrefix("default") || lower == "none" || lower.isEmpty
    }
    private func lookupMat(_ key: String, bundleName: String, cache: inout [String: String]) -> String? {
        if let c = cache[key] { return c.isEmpty ? nil : c }
        var hit: String? = nil
        if let list = materials[key] {
            let same = list.first { $0.bundle == bundleName }
            hit = (same ?? (isGenericMat(key) ? nil : list.first))?.main
        }
        if hit == nil, !isGenericMat(key) {
            let lower = key.lowercased()
            for (k, v) in materials where k.lowercased() == lower {
                hit = (v.first { $0.bundle == bundleName } ?? v.first)?.main
                break
            }
        }
        cache[key] = hit ?? ""
        return hit
    }

    // mesh 名 → 贴图名：本体 glb 无材质，靠「同名包内、材质名以 mesh 名为前缀」匹配
    // 例：s102_m.glb → s102_m.ab 里材质 body_0_b_LOD2（去 LOD = body_0_b）→ 主贴图
    // ★严格限定同名包：body_0 这类通用 mesh 名跨包前缀匹配必然贴错别的怪的图
    private func lookupMesh(_ key: String, bundleName: String) -> String? {
        var best: String? = nil
        var bestScore = 3
        for (k, main) in bundleIndex[bundleName] ?? [] {
            guard k.hasPrefix(key) || stripLOD(k).hasPrefix(key) else { continue }
            let base = stripLOD(k)
            // 优先级：基础名完全等于 mesh 名 > _b 主体 > 其他（保证确定性）
            let score = base == key ? 0 : (base == key + "_b" ? 1 : 2)
            if score < bestScore { best = main; bestScore = score }
        }
        return best
    }

    // 贴图名 → dataURL（读 textures库 PNG，转 base64；命中失败的返回 nil）
    // lastErr：最后一次失败原因（诊断用，显示到状态条）
    private(set) var lastErr: String = ""
    func pngDataURL(_ texName: String) -> String? {
        if let c = urlCache[texName] { return c.isEmpty ? nil : c }
        var out: String? = nil
        if let info = textures[texName] {
            let p = libRoot.appendingPathComponent(info.file)
            if let data = try? Data(contentsOf: p) {
                out = "data:image/png;base64," + data.base64EncodedString()
            } else {
                lastErr = "读失败:\(p.path)"
            }
        } else {
            lastErr = "无此贴图:\(texName)"
        }
        urlCache[texName] = out ?? ""
        return out
    }
}
