#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""贴图导出器（GLB查看器 v1.2）
用途：扫描新世纪 4 目录（PufferAssets/role+fbx、HotFixFolder/role+fbx）的 .ab，
  1) 收集所有 Material 及其贴图槽位（_MainTex 等），建 材质名→贴图名 映射；
  2) 建包内 CAB 名索引，解析跨包外部依赖；
  3) 把「被任何材质引用到的贴图」导出 PNG 到 textures库/；
  4) 产出 texture_map.json（查看器自动贴图用）。
调用时机：v1.2 一次性资产构建；换数据源或增量补包后重跑（已导出的 PNG 自动跳过）。
用法: export_textures.py [--out 输出目录] [--limit N] [--no-export]
"""
import os, sys, json, warnings, argparse, re

warnings.filterwarnings("ignore")
import UnityPy
UnityPy.config.FALLBACK_UNITY_VERSION = "2020.3.37f1"

# 游戏数据根目录（含 PufferAssets/HotFixFolder）：环境变量 DM_FILES_ROOT 指定
ROOT = os.environ.get("DM_FILES_ROOT", "")
if not ROOT:
    sys.exit("用法：先 export DM_FILES_ROOT=<游戏数据根目录>（含 PufferAssets/HotFixFolder）再运行本脚本")
# HotFix 优先（热更版本内容更新），同名贴图先到先得
DIRS = [
    f"{ROOT}/HotFixFolder/StreamingAssets/role",
    f"{ROOT}/HotFixFolder/StreamingAssets/fbx",
    f"{ROOT}/PufferAssets/role",
    f"{ROOT}/PufferAssets/fbx",
]

def find_all_ab():
    out = []
    for d in DIRS:
        for dp, _, fns in os.walk(d):
            for fn in fns:
                if fn.endswith(".ab"):
                    out.append(os.path.join(dp, fn))
    return sorted(out)

def get_sf(bundle):
    """取 BundleFile 里的 SerializedFile（含 CAB 名/externals）"""
    stack = list(bundle.files.values()) if hasattr(bundle, "files") else []
    while stack:
        f = stack.pop()
        if type(f).__name__ == "SerializedFile":
            return f
        for c in (getattr(f, "files", {}) or {}).values():
            stack.append(c)
    return None

def sanitize(name):
    """贴图名转安全文件名（Unity 名可能带空格/#/斜杠）"""
    return re.sub(r'[\\/:#*?"<>|]', "_", name).strip() or "unnamed"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.expanduser(
        "~/Library/Application Support/GLBViewer"))
    ap.add_argument("--limit", type=int, default=0, help="只扫前 N 个包（调试用）")
    ap.add_argument("--no-export", action="store_true", help="只建映射不导 PNG")
    args = ap.parse_args()

    texdir = os.path.join(args.out, "textures库")
    os.makedirs(texdir, exist_ok=True)
    abs_ = find_all_ab()
    if args.limit: abs_ = abs_[:args.limit]
    print(f"待扫描 {len(abs_)} 个包", flush=True)

    # ---------- Pass A：扫材质 + 包内贴图元数据 + CAB 索引 ----------
    # cab_index[CAB名] = {path_id: {"n":贴图名,"w":w,"h":h}}
    # bundle_mats[ab路径] = {材质名: {槽: [fileID, pathID]}}
    cab_index, bundle_mats = {}, {}
    touched = []  # 处理过的包路径
    for i, p in enumerate(abs_, 1):
        try:
            env = UnityPy.load(p)
            sf = get_sf(env)
            cab = sf.name if sf else None
            ext_names = []
            if sf:
                for e in (sf.externals or []):
                    # FileIdentifier 的路径在 .path（形如 archive:/CAB-xxx/CAB-xxx），
                    # path_name/pathName 在此版本 UnityPy 均为 None
                    nm = getattr(e, "path", None) or ""
                    ext_names.append(nm.rstrip("/").rsplit("/", 1)[-1])
            texs, mats = {}, {}
            for o in env.objects:
                if o.type.name == "Texture2D":
                    t = o.read()
                    texs[o.path_id] = {"n": t.m_Name,
                                       "w": getattr(t, "m_Width", 0),
                                       "h": getattr(t, "m_Height", 0)}
                elif o.type.name == "Material":
                    m = o.read()
                    slots = {}
                    sp = getattr(m, "m_SavedProperties", None)
                    if sp:
                        for te in sp.m_TexEnvs:
                            nm, envd = te[0], te[1]
                            ptr = getattr(envd, "m_Texture", None)
                            if ptr is None: continue
                            slots[nm] = [ptr.m_FileID, ptr.m_PathID]
                    if slots:
                        mats[m.m_Name] = slots
            if cab:
                cab_index.setdefault(cab, {})
                # HotFix 先扫到，后面重复 CAB 不覆盖（先到先得）
                for pid, info in texs.items():
                    cab_index[cab].setdefault(pid, info)
            bundle_mats[p] = {"cab": cab, "ext": ext_names, "mats": mats,
                              "texs": {str(k): v for k, v in texs.items()}}
        except Exception as e:
            print(f"[{i}] SKIP {os.path.basename(p)}: {str(e)[:80]}", flush=True)
        if i % 200 == 0:
            print(f"进度 {i}/{len(abs_)} 材质包 {len(bundle_mats)}", flush=True)
    print(f"Pass A 完成: {len(bundle_mats)} 包, {len(cab_index)} 个 CAB", flush=True)

    # ---------- Pass B：解析材质槽位 → 贴图名 ----------
    # material_map[材质名] = {"main": 主贴图名, "slots": {槽: 贴图名}, "bundle": ab文件名}
    material_map = {}
    for ab_path, info_bundle in bundle_mats.items():
        for mname, slots in info_bundle["mats"].items():
            resolved = {}
            for slot, ptr in slots.items():
                fid, pid = ptr
                n = None
                if fid == 0:
                    # fileID=0 → 引用同包贴图
                    t = info_bundle["texs"].get(str(pid)); n = t["n"] if t else None
                else:
                    # fileID>0 → externals[fileID-1] 指向的 CAB 包
                    cab = info_bundle["ext"][fid - 1] if 0 < fid <= len(info_bundle["ext"]) else None
                    if cab and cab in cab_index:
                        t = cab_index[cab].get(pid); n = t["n"] if t else None
                if n: resolved[slot] = n
            if resolved:
                # 同名材质跨包并存（body_0_b_LOD2 这类通用名到处都是），不许 setdefault 丢弃
                material_map.setdefault(mname, []).append({
                    "main": resolved.get("_MainTex") or next(iter(resolved.values())),
                    "slots": resolved, "bundle": os.path.basename(ab_path)})

    # 可达贴图集合（被任何材质引用过）+ 元数据（名字→w/h/来源ab完整路径）
    # ★键用完整路径：HotFix 与 PufferAssets 存在大量同名包，basename 会互相覆盖
    tex_meta = {}
    for ab_path, info_bundle in bundle_mats.items():
        for pid, t in info_bundle["texs"].items():
            tex_meta.setdefault(t["n"], {"w": t["w"], "h": t["h"],
                                         "bundle": ab_path})
    reachable = set()
    for v in material_map.values():
        for e in v:
            reachable.add(e["main"])
            reachable.update(e["slots"].values())
    tex_map = {n: m for n, m in tex_meta.items() if n in reachable}
    print(f"材质 {len(material_map)} 个, 可达贴图 {len(tex_map)}/{len(tex_meta)} 张", flush=True)

    # ---------- Pass C：导出 PNG（跳过已存在） ----------
    exported, failed = 0, 0
    if not args.no_export:
        by_bundle = {}
        for n in reachable:
            if n in tex_meta:
                by_bundle.setdefault(tex_meta[n]["bundle"], []).append(n)
        for i, (p, names) in enumerate(by_bundle.items(), 1):
            want = set(names)
            try:
                env = UnityPy.load(p)
                for o in env.objects:
                    if o.type.name != "Texture2D": continue
                    t = o.read()
                    if t.m_Name not in want: continue
                    outp = os.path.join(texdir, sanitize(t.m_Name) + ".png")
                    if os.path.exists(outp):
                        exported += 1; continue
                    try:
                        img = t.image
                        if img.mode not in ("RGB", "RGBA"): img = img.convert("RGBA")
                        img.save(outp); exported += 1
                    except Exception as e:
                        failed += 1
                        print(f"  导出失败 {t.m_Name}: {str(e)[:60]}", flush=True)
            except Exception as e:
                print(f"  包重载失败 {os.path.basename(p)}: {str(e)[:60]}", flush=True)
            if i % 100 == 0:
                print(f"导出进度 {i}/{len(by_bundle)} 已导 {exported} 失败 {failed}", flush=True)

    # ---------- 产出 texture_map.json ----------
    # textures: 贴图名 → 相对文件路径（供查看器按名取 PNG）
    texs_out = {}
    for n, m in tex_map.items():
        fn = sanitize(n) + ".png"
        texs_out[n] = {"file": "textures库/" + fn,
                       "w": m["w"], "h": m["h"]}
        if not args.no_export and not os.path.exists(os.path.join(args.out, "textures库", fn)):
            texs_out[n]["missing"] = True
    out = {"materials": material_map, "textures": texs_out,
           "generated": {"scanned_bundles": len(abs_), "note":
                         "材质名→主贴图；本体glb无材质时用 mesh名前缀匹配材质"}}
    map_path = os.path.join(args.out, "texture_map.json")
    with open(map_path, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False)
    print(f"完成! 材质 {len(material_map)}, 贴图 {len(texs_out)}, "
          f"已导出 {exported} 失败 {failed}\n映射表: {map_path}", flush=True)

if __name__ == "__main__":
    main()
