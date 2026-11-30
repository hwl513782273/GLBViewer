import Foundation

// MARK: - 特效动画 sidecar（v1.3）
// 由 scripts/export_fx_anim.py 产出：effect_anim/<glb stem>.json
// 内容 = Unity AnimationClip 解出的 Transform 位移/旋转关键帧（JSON 形式）
// 查看器加载同名 glb 时注入 three.js 播放——原始 glb 文件不做任何改动

struct FxTrack: Codable {
    let node: String      // 节点名（与 glb 内节点同名匹配）
    let prop: String      // "translation" | "rotation"（v1.3 只用 translation）
    let comp: Int         // translation: 0=x 1=y 2=z；rotation: 0..3=xyzw
    let times: [Double]   // 关键帧时间（秒）
    let values: [Double]  // 对应分量值
}

struct FxClip: Codable {
    let name: String
    let duration: Double?   // 秒（无则用末帧时间）
    var tracks: [FxTrack]   // var：瘦身时按预算过滤
}

struct FxAnimDoc: Codable {
    let bundle: String
    var clips: [FxClip]      // var：瘦身时按预算截断
}

final class EffectAnimLibrary {
    static let shared = EffectAnimLibrary()
    private let dir: URL?   // sidecar 目录；不存在=无动画可注入
    private var cache: [String: FxAnimDoc] = [:]   // stem → 已解析文档（进程内缓存）

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GLBViewer", isDirectory: true)
            .appendingPathComponent("effect_anim", isDirectory: true)
        dir = FileManager.default.fileExists(atPath: base.path) ? base : nil
    }

    // 单轨注入的字节预算（time+value 全部按 JSON 传输，超过就丢 rotation，再超就截断）
    private static let budgetBytes = 6_000_000

    /// 取指定 glb（按文件 stem）的特效动画文档；无 sidecar 返回 nil
    func doc(forStem stem: String) -> FxAnimDoc? {
        guard let dir else { return nil }
        if let c = cache[stem] { return c.clips.isEmpty ? nil : c }
        let p = dir.appendingPathComponent(stem + ".json")
        guard let data = try? Data(contentsOf: p),
              let doc = try? JSONDecoder().decode(FxAnimDoc.self, from: data) else {
            cache[stem] = FxAnimDoc(bundle: stem, clips: [])
            return nil
        }
        // 瘦身：特效动画主要价值在位移轨迹；rotation（多为骨骼骨骼链）体积大，超预算先丢
        var trimmed = doc
        func bytes(_ d: FxAnimDoc) -> Int {
            (try? JSONEncoder().encode(d))?.count ?? Int.max
        }
        if bytes(trimmed) > Self.budgetBytes {
            for i in trimmed.clips.indices {
                trimmed.clips[i] = FxClip(name: trimmed.clips[i].name,
                                          duration: trimmed.clips[i].duration,
                                          tracks: trimmed.clips[i].tracks.filter { $0.prop == "translation" })
            }
        }
        if bytes(trimmed) > Self.budgetBytes {
            // 仍超：只保留靠前的 clip（特效通常第一条最关键）
            var keep: [FxClip] = []
            for c in trimmed.clips {
                let probe = FxAnimDoc(bundle: trimmed.bundle, clips: keep + [c])
                if bytes(probe) > Self.budgetBytes { break }
                keep.append(c)
            }
            trimmed = FxAnimDoc(bundle: trimmed.bundle, clips: keep)
        }
        cache[stem] = trimmed
        return trimmed.clips.isEmpty ? nil : trimmed
    }
}
