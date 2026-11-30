#!/usr/bin/env python3
# make_icon.py - GLB查看器 图标生成（SwitchLink 风格：满铺背景 + 大主体 + 逐档蒙版）
# 用法：python3 make_icon.py   （产物 Resources/AppIcon.icns）
import subprocess, shutil, sys, os
from PIL import Image, ImageDraw

S = 1024
OUT = os.path.join(os.path.dirname(__file__), "..", "Resources")
ICONSET = os.path.join(OUT, "AppIcon.iconset")

def hex2rgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i+2], 16) for i in (0, 2, 4))

def base_icon():
    """满铺背景渐变 + 等距立方体线框主体（占画布 ~78%）"""
    img = Image.new("RGBA", (S, S))
    # 纵向渐变背景：深蓝夜空 → 石板蓝（贴合 App 暗色主题）
    top, bottom = hex2rgb("#1c2333"), hex2rgb("#33415f")
    px = img.load()
    for y in range(S):
        t = y / (S - 1)
        r = int(top[0] + (bottom[0]-top[0]) * t)
        g = int(top[1] + (bottom[1]-top[1]) * t)
        b = int(top[2] + (bottom[2]-top[2]) * t)
        for x in range(S):
            px[x, y] = (r, g, b, 255)

    d = ImageDraw.Draw(img)
    mint, blue, white = hex2rgb("#5eead4"), hex2rgb("#60a5fa"), hex2rgb("#f8fafc")

    # 主体：大等距立方体线框（三面用半透明填充营造 3D 感）
    cx, cy, r = S/2, S/2 + 30, 320  # 中心与半径
    # 立方体等距投影顶点
    import math
    ang = math.radians(30)
    # 顶面四点 + 前后深度偏移
    def pt(dx, dy, dz):
        # 简易等距：x 右下为正
        x = cx + (dx - dy) * r * math.cos(ang)
        y = cy + (dx + dy) * r * math.sin(ang) - dz * r * 0.85
        return (x, y)
    A, B, C, D = pt(0,0,0), pt(1,0,0), pt(1,1,0), pt(0,1,0)          # 底面
    A2, B2, C2, D2 = pt(0,0,1), pt(1,0,1), pt(1,1,1), pt(0,1,1)      # 顶面
    # 三个可见面半透明填充
    def poly_fill(pts, color, alpha):
        layer = Image.new("RGBA", (S, S), (0,0,0,0))
        ImageDraw.Draw(layer).polygon(pts, fill=color + (alpha,))
        img.alpha_composite(layer)
    poly_fill([A, B, B2, A2], hex2rgb("#3b82f6"), 110)   # 右面
    poly_fill([B, C, C2, B2], hex2rgb("#2563eb"), 150)   # 顶面
    poly_fill([C, D, D2, C2], hex2rgb("#1d4ed8"), 90)    # 左面
    # 线框描边（mint 色，醒目）
    edges = [(A,B),(B,C),(C,D),(D,A),(A2,B2),(B2,C2),(C2,D2),(D2,A2),
             (A,A2),(B,B2),(C,C2),(D,D2)]
    for p, q in edges:
        d.line([p, q], fill=mint + (255,), width=18)
    # 顶点圆点
    for v in (A, B, C, D, A2, B2, C2, D2):
        rr = 26
        d.ellipse([v[0]-rr, v[1]-rr, v[0]+rr, v[1]+rr], fill=white + (255,))
    # 点缀：左上小方块（素材感）+ 右下小三角（特效感）
    d.rounded_rectangle([150, 150, 270, 270], radius=28, outline=blue + (220,), width=16)
    d.polygon([(870, 800), (950, 890), (810, 890)], outline=mint + (220,), width=14)
    return img

def main():
    os.makedirs(ICONSET, exist_ok=True)
    img = base_icon()
    ok = True
    # 逐档：先 resize 再套蒙版（技能规范：先蒙版后 resize 会让小档透明角失效）
    jobs = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
        ("icon_64x64.png", 64),
    ]
    for fname, target in jobs:
        # 1024 档独占 icon_512x512@2x 命名；64 档补齐（skill 要求含 icon_64x64.png）
        if target == 1024:
            cur = img
        else:
            cur = img.resize((target, target), Image.LANCZOS)
        # 套圆角蒙版：radius = 尺寸 * 0.225（macOS squircle 比例）
        m = Image.new("L", cur.size, 0)
        ImageDraw.Draw(m).rounded_rectangle([0, 0, cur.size[0]-1, cur.size[1]-1],
                                            radius=int(cur.size[0]*0.225), fill=255)
        cur.putalpha(m)
        cur.save(os.path.join(ICONSET, fname))
        # 逐档核对像素尺寸（不只看文件名）
        w = Image.open(os.path.join(ICONSET, fname)).size[0]
        print(f"  {fname}: {w}x{w}", "OK" if w == cur.size[0] else "FAIL")
        if w != target and target != 1024: ok = False
    # 转 ICNS
    icns = os.path.join(OUT, "AppIcon.icns")
    subprocess.run(["iconutil", "-c", "icns", "-o", icns, ICONSET], check=True)
    print("ICNS 生成：", icns, os.path.getsize(icns), "bytes")
    # 四角 alpha 采样验证（1024 基图四角必须是透明）
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, S-1, S-1], radius=int(S*0.225), fill=255)
    base = base_icon(); base.putalpha(m)
    corners = [base.getpixel(p)[3] for p in [(0,0), (S-1,0), (0,S-1), (S-1,S-1)]]
    print("四角 alpha：", corners, "✅" if all(a == 0 for a in corners) else "❌")
    print("校验", "通过" if ok and all(a == 0 for a in corners) else "有失败项")
    if not ok or not all(a == 0 for a in corners): sys.exit(1)

if __name__ == "__main__":
    main()
