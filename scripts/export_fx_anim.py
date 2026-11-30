#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""特效动画导出器（GLB查看器 v1.3）
用途：扫描新世纪 4 目录 .ab 包里的 AnimationClip（特效的 Legacy/Generic 动画），
  解出 Transform 位移/旋转关键帧（muscle clip 三源：streamed/dense/constant），
  存成 JSON sidecar 到 ~/Library/Application Support/GLBViewer/effect_anim/<包名>.json，
  查看器加载同名 glb 时注入播放——不改动任何原始 glb 文件。

格式依据（AssetStudio AnimationClip.cs 权威解析）：
  streamed clip 流结构 = 逐帧块 [float time][int numKeys][numKeys × (int 曲线号 + 4 float 系数)]
  曲线值 = coeff[3]，outSlope = coeff[2]；curve index 按 genericBindings 展开顺序对应通道
  （Transform position 占 3 通道 / rotation 占 4 通道 / scale 占 3 通道 / float 占 1 通道）

调用时机：v1.3 一次性资产构建；换数据源后重跑（JSON 直接覆盖写，无增量语义）。
用法: export_fx_anim.py [--limit N] [--dry]
"""
import os, sys, json, warnings, argparse, struct

warnings.filterwarnings("ignore")
import UnityPy
UnityPy.config.FALLBACK_UNITY_VERSION = "2020.3.37f1"

# 游戏数据根目录（含 PufferAssets/HotFixFolder）：环境变量 DM_FILES_ROOT 指定
ROOT = os.environ.get("DM_FILES_ROOT", "")
if not ROOT:
    sys.exit("用法：先 export DM_FILES_ROOT=<游戏数据根目录>（含 PufferAssets/HotFixFolder）再运行本脚本")
# 顺序故意让 HotFix/effect 在最后：同 stem 名包重复时，后扫的覆盖前者（热更内容更新）
# effect 与 aniclip 是特效/动画专用目录（v1.3 补扫），里面是 AnimationClip 的主要来源
DIRS = [
    f"{ROOT}/PufferAssets/role",
    f"{ROOT}/PufferAssets/fbx",
    f"{ROOT}/PufferAssets/effect",
    f"{ROOT}/PufferAssets/aniclip",
    f"{ROOT}/HotFixFolder/StreamingAssets/role",
    f"{ROOT}/HotFixFolder/StreamingAssets/fbx",
    f"{ROOT}/HotFixFolder/StreamingAssets/effect",
]
# rig 目录（特效 glb 都在这里，sidecar 只服务它们，避免 295MB 全量骨骼动画 JSON）
# rig 目录（特效 glb 都在这里，sidecar 只服务它们，避免 295MB 全量骨骼动画 JSON）：环境变量 DM_RIG_DIR 指定
RIG_DIR = os.environ.get("DM_RIG_DIR", "")
if not RIG_DIR:
    sys.exit("用法：先 export DM_RIG_DIR=<rig 模型目录> 再运行本脚本")

# genericBindings.attribute → 通道数与属性名
# 依据 AssetStudio/Unity：0=rotation(4) 1..3=localEuler xyz? 数据实证 3=position(3)
# 特效动画绝大多数是 position 位移轨迹；其余属性按通道数占位
ATTR_MAP = {0: ("rotation", 4), 1: ("euler_x", 1), 2: ("euler_y", 1), 3: ("translation", 3),
            4: ("scale", 3), 5: ("euler_z", 1)}


def find_all_ab():
    out = []
    for d in DIRS:
        for dp, _, fns in os.walk(d):
            for fn in fns:
                if fn.endswith(".ab"):
                    out.append(os.path.join(dp, fn))
    return sorted(out)


def get_sf(bundle):
    stack = list(bundle.files.values()) if hasattr(bundle, "files") else []
    while stack:
        f = stack.pop()
        if type(f).__name__ == "SerializedFile":
            return f
        for c in (getattr(f, "files", {}) or {}).values():
            stack.append(c)
    return None


def ab_transform_names(env):
    """取本包 Transform 树节点名列表（深度优先 ≈ binding 遍历顺序）"""
    gos, trs = {}, {}
    for o in env.objects:
        if o.type.name == "GameObject":
            try: gos[o.path_id] = o.read()
            except Exception: pass
        elif o.type.name == "Transform":
            try: trs[o.path_id] = o.read()
            except Exception: pass
    # 树排序：父→子，同层按序列化顺序
    def gname(tr):
        gid = getattr(tr.m_GameObject, "path_id", None) or getattr(tr.m_GameObject, "m_PathID", None)
        g = gos.get(gid)
        return g.m_Name if g else "?"
    def pid_of(pptr):
        return getattr(pptr, "path_id", None) or getattr(pptr, "m_PathID", None)
    ordered = []
    used = set()
    # 先根后子：父 transform 在前
    for pid, tr in trs.items():
        fp = pid_of(tr.m_Father)
        if fp in trs or fp in used:
            continue
    # 简化：按父子层级 DFS
    children = {}
    roots = []
    for pid, tr in trs.items():
        fp = pid_of(tr.m_Father)
        if fp in trs:
            children.setdefault(fp, []).append(pid)
        else:
            roots.append(pid)
    def dfs(pid):
        if pid in used: return
        used.add(pid)
        ordered.append(gname(trs[pid]))
        for c in children.get(pid, []): dfs(c)
    for r in roots: dfs(r)
    for pid in trs: dfs(pid)  # 兜底漏网
    return ordered


def parse_clip(clip, node_names):
    """一个 AnimationClip → tracks 列表（node+prop+times+values）"""
    mc = clip.m_MuscleClip
    bindings = getattr(clip.m_ClipBindingConstant, "genericBindings", []) or []
    # 展开 binding → 通道归属表
    # channels[k] = (binding_idx, offset_in_binding, attr)
    channels = []
    for bi, b in enumerate(bindings):
        attr = b.attribute
        prop, n = ATTR_MAP.get(attr, ("float", 1))
        for off in range(n):
            channels.append((bi, off, prop, attr))
    stop = mc.m_StopTime or 0.0
    # 收集 (curve_index → [(t, v), ...])；t=负哨兵帧丢弃
    curve_pts = {}  # curve_index -> list[(t, v)]
    # --- 源 1：streamed（显式关键帧，主要来源） ---
    clip_data = mc.m_Clip.data if hasattr(mc.m_Clip, "data") else mc.m_Clip
    try:
        streamed = clip_data.m_StreamedClip
        raw = b"".join(struct.pack("<I", x) for x in (streamed.data or []))
        i = 0
        while i + 8 <= len(raw):
            t = struct.unpack_from("<f", raw, i)[0]; i += 4
            num = struct.unpack_from("<i", raw, i)[0]; i += 4
            if t < 0:  # -FLT_MAX 哨兵帧：只吃它的键值（作 t=0 前 pose），不记时间
                keys = []
                for _ in range(num):
                    idx = struct.unpack_from("<i", raw, i)[0]
                    coeff = struct.unpack_from("<4f", raw, i + 4)
                    i += 20
                    keys.append((idx, coeff[3]))
                for idx, v in keys:
                    curve_pts.setdefault(idx, [])
                continue
            for _ in range(num):
                idx = struct.unpack_from("<i", raw, i)[0]
                coeff = struct.unpack_from("<4f", raw, i + 4)
                i += 20
                curve_pts.setdefault(idx, []).append((t, coeff[3]))
    except Exception as e:
        print(f"    streamed 解析失败: {e}", file=sys.stderr)
    # --- 源 2：dense（均匀采样） ---
    try:
        dense = clip_data.m_DenseClip
        arr = dense.m_SampleArray or []
        nc = int(dense.m_CurveCount or 0)
        if arr and nc:
            begin = dense.m_BeginTime or 0.0
            sr = dense.m_SampleRate or clip.m_SampleRate or 30.0
            for f in range(dense.m_FrameCount):
                t = begin + f / sr
                for c in range(nc):
                    curve_pts.setdefault(c, []).append((t, arr[f * nc + c]))
    except Exception:
        pass
    # --- 源 3：constant（常量） → 转首尾两帧 ---
    try:
        cc = clip_data.m_ConstantClip
        arr = cc.data if hasattr(cc, "data") else (cc.m_ConstantClip if hasattr(cc, "m_ConstantClip") else None)
        if arr:
            for c, v in enumerate(arr):
                curve_pts.setdefault(c, []).append((0.0, v))
                if stop > 0: curve_pts[c].append((stop, v))
    except Exception:
        pass
    # 按通道组装 track
    tracks = {}
    for ci, pts in sorted(curve_pts.items()):
        if ci >= len(channels) or not pts:
            continue
        bi, off, prop, attr = channels[ci]
        pts = sorted(pts)
        node = node_names[bi] if bi < len(node_names) else f"binding_{bi}"
        key = (node, prop, off)
        tracks.setdefault(key, []).extend(pts)
    out_tracks = []
    for (node, prop, off), pts in tracks.items():
        pts.sort()
        # 去重同时间帧（streamed+dense 可能重叠）
        seen_t = set(); dedup = []
        for t, v in pts:
            tt = round(t, 6)
            if tt in seen_t: continue
            seen_t.add(tt); dedup.append((t, v))
        if len(dedup) < 1: continue
        out_tracks.append({"node": node, "prop": prop, "comp": off,
                           "times": [round(t, 6) for t, _ in dedup],
                           "values": [v for _, v in dedup]})
    return out_tracks, stop


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.expanduser(
        "~/Library/Application Support/GLBViewer/effect_anim"))
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    # 收集 rig 目录全部 glb stem——sidecar 只做给这些包（非 rig 相关的骨骼动画 JSON 不导出）
    stems = set()
    for dp, _, fns in os.walk(RIG_DIR):
        for fn in fns:
            if fn.endswith(".glb"):
                stems.add(fn[:-4])
    print(f"rig glb stem 数: {len(stems)}", flush=True)

    abs_ = find_all_ab()
    if args.limit: abs_ = abs_[:args.limit]
    abs_ = [p for p in abs_ if os.path.splitext(os.path.basename(p))[0] in stems]
    print(f"待扫描 {len(abs_)} 个包", flush=True)

    n_pkg = n_clip = 0
    for i, p in enumerate(abs_, 1):
        stem = os.path.splitext(os.path.basename(p))[0]
        try:
            env = UnityPy.load(p)
            clip_objs = [o for o in env.objects if o.type.name == "AnimationClip"]
            if not clip_objs:
                continue
            node_names = ab_transform_names(env)
            clips = []
            for o in clip_objs:
                try:
                    c = o.read()
                    tracks, stop = parse_clip(c, node_names)
                    if tracks:
                        clips.append({"name": c.m_Name, "duration": round(stop, 6) or None,
                                      "tracks": tracks})
                        n_clip += 1
                except Exception as e:
                    print(f"    clip 读失败 {stem}: {e}", file=sys.stderr)
            if clips:
                doc = {"bundle": stem, "clips": clips}
                with open(os.path.join(args.out, stem + ".json"), "w") as f:
                    json.dump(doc, f, ensure_ascii=False)
                n_pkg += 1
                print(f"  [{i}] {stem}: {len(clips)} clips, 节点 {node_names}", flush=True)
        except Exception as e:
            print(f"  [{i}] 包读失败 {stem}: {e}", file=sys.stderr)
        if i % 500 == 0:
            print(f"  进度 {i}/{len(abs_)}（已出 {n_pkg} 个动画 JSON / {n_clip} clips）", flush=True)
    print(f"完成：{n_pkg} 个包含特效动画，共 {n_clip} 条 clip", flush=True)


if __name__ == "__main__":
    main()
