<p align="center">
  <img src="app-icon.png" width="128" alt="GLBViewer">
</p>

<h1 align="center">GLBViewer / GLB 查看器</h1>

<p align="center">
  <b>中文</b> | <a href="#english">English</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B-black" alt="platform">
  <img src="https://img.shields.io/badge/arch-Apple%20Silicon-blue" alt="arch">
  <img src="https://img.shields.io/badge/engine-SwiftUI%20%2B%20three.js-orange" alt="engine">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="license">
</p>
<p align="center">
  <img src="https://img.shields.io/badge/network-offline%20100%25-8250df" alt="network">
  <img src="https://img.shields.io/badge/released-2026--11--30-0969da" alt="released">
  <img src="https://img.shields.io/github/last-commit/hwl513782273/GLBViewer" alt="last commit">
  <a href="https://github.com/hwl513782273/GLBViewer/releases/latest"><img src="https://img.shields.io/github/v/release/hwl513782273/GLBViewer?sort=semver" alt="release"></a>
</p>


---

<p align="center">
  <a href="https://github.com/hwl513782273/GLBViewer/releases/latest">下载最新版 / Download</a>
  ·
  <a href="https://github.com/hwl513782273/GLBViewer/issues">问题反馈 / Issues</a>
</p>

> 一款 macOS 原生的 GLB 三维模型查看器：专业预览布局（顶栏 / 信息面板 / 工具条），支持自动贴图、骨骼动画与特效动画播放、四种渲染模式切换，three.js 全离线内嵌，类似专业 DCC 软件的模型检视窗口但零依赖开箱即用。 / A native macOS GLB model viewer with a professional preview layout (top bar / info panel / toolbar), auto-texturing, skeletal & effect animation playback and four render modes — three.js is fully embedded and works 100% offline.
>
> **作者 Author：banqiu** **许可证 License：MIT**（详见 LICENSE）。可自由使用、修改与再分发，须保留版权与许可声明。



## 中文

### 主要功能

- **专业预览布局**：顶栏（文件名 / 动画下拉 / 渲染模式 / 环境曝光）+ 右侧信息栏（模型统计 + 材质贴图编辑）+ 底部工具条 + 左下角坐标轴指示器，按 M 键或 ←/→ 快捷键高效操作。
- **系统级文件关联（v1.5）**：`.glb` 已注册进系统「打开方式」，Finder 里任意路径的 GLB 文件双击即可直接加载（App 未启动会自动拉起；已启动则替换当前模型，多选打开支持叠加）。
- **dsts 渲染模式（v1.8）**：内嵌 dsts-viewer 整站（游戏原版 cel 渲染管线：cel 着色 / bloom / 火焰合成 / 图鉴目录）。双击 dsts-opt 树里的 GLB 自动进入该模式；也可点顶栏 ✨ 按钮手动进出。模型库（5.8GB）不入包，经内嵌本地 HTTP 服务器从磁盘模型目录读取。
- **自动贴图**：扫描本地游戏资源库的材质映射表，为无贴图的模型自动匹配贴图（需在设置中指定贴图库路径）；也支持直接把 PNG 拖进窗口手动贴图。
- **动画播放**：播放 glb 内嵌的骨骼动画与特效动画，支持循环开关与 0.25x ~ 2x 倍速调节，动画片段下拉框直接显示时长。
- **渲染模式**：贴图 / 无光 / 素模 / 线框四种模式一键切换；显示骨骼、平滑 / 棱角着色随时切换，多模型可叠加显示并单独显隐。
- **智能材质编辑**：右栏实时调节基础颜色、不透明度、金属度、粗糙度、双面渲染与贴图启用，所见即所得且不修改模型文件。
- **离线技术形态**：SwiftUI + WKWebView 外壳，three.js / GLTFLoader 完整内嵌于 App 资源，无任何网络请求，拷到无网机器照常用。

> **平台说明 Platform Note：本工具为 macOS 原生应用（SwiftUI + AppKit + WebKit，打包为 `.app` / `.dmg`），暂无 Windows / Linux 版本。**

### 快速开始

1. 在 [Releases](https://github.com/hwl513782273/GLBViewer/releases/latest) 下载对应系统的 DMG（见下方「macOS 版本选择」）。
2. 打开 DMG，把 `GLB查看器.app` 拖入「应用程序」。
3. 首次打开：右键 → 打开（或终端执行 `xattr -dr com.apple.quarantine /Applications/GLB查看器.app`）。
4. 左侧选文件夹加载 GLB 列表，点选模型即可预览；拖 PNG 进窗口可为模型手动贴图。

从源码构建（需 macOS 15+ 与 Swift 工具链）：

```
git clone https://github.com/hwl513782273/GLBViewer.git
cd GLBViewer
./build.sh
```

打包 DMG（需 macOS 自带 hdiutil）：

```
./make_dmg.sh
```

### macOS 版本选择

- **Apple Silicon（M1 及更新）— 推荐**：下载 `macOS15-GLBViewer-1.8.0-arm64.dmg`（原生 arm64，覆盖 macOS 15 及以上全部版本）。

> 各档 DMG 均为 ad-hoc 签名、**未公证（notarized）**，首次打开请右键「打开」放行 Gatekeeper；Intel Mac 版本可按下方构建命令自行编译。DMG 由同一套源码构建，源码零改动。

> 仓库「发行版 / Releases」的命名格式为：`支持最低版本-软件英文名-版本-架构`（如 `macOS15-GLBViewer-1.4-arm64.dmg`）。第一段为该包实际支持的最低 macOS 版本号。

### 支持的功能

| 类别 | 项目 | 说明 |
|------|--------|------|
| 模型 | GLB / glTF 二进制 | 拖拽或列表点选加载；支持多模型叠加、单独显隐与移除 |
| 动画 | 骨骼动画 | 自动列出全部动画片段（含时长），循环 / 倍速 / 暂停可控 |
| 渲染 | 四种模式 | 贴图 / 无光 / 素模 / 线框，另有平滑与棱角（flat shading）切换 |
| 统计 | 模型信息面板 | 面数 / 顶点数 / 材质数 / 网格数 / 骨骼数 / 动画片段数 / 文件大小与路径 |
| 材质 | 实时编辑 | 颜色 / 不透明度 / 金属度 / 粗糙度 / 双面渲染 / 贴图启用与重置 |
| 贴图 | 自动 + 手动 | 自动匹配本地贴图库；手动拖 PNG 即贴，重置开关一键还原 |
| 光照 | 光照面板 | 主光 / 环境光 / 补光强度与方位角、仰角，另有多档环境预设与 ±EV 曝光 |

### 差异化亮点

- 🎯 **为游戏资源而生**：无材质的解包 glb 也能靠贴图库映射自动"穿衣服"，命中率按包名与材质名双重限定，不贴错怪。
- ⚡ **零依赖离线**：three.js、GLTFLoader 全部内嵌，不联网、不注册、不收集任何数据。
- 🦴 **骨骼级调试**：骨骼可视化 + 棱角着色 + 逐材质参数编辑，检视美术资源足够专业。
- 🖱️ **顺手**：←/→ 直接切换资产、空格暂停动画、M 键显隐信息栏、左下角轴指示随视角转动。
- 📊 **所见即统计**：面数、顶点数、骨骼数、动画数在右栏一目了然，不用开第三方工具数。
- 🔒 **只读安全**：所有材质 / 贴图编辑仅影响当前预览，永不修改模型文件本身。

### 已知限制

- 未公证签名导致首次打开被 Gatekeeper 拦截 → 右键「打开」即可放行，并非应用损坏。
- 自动贴图依赖本地游戏资源解包目录（可选功能）；没有资源库时全部功能照常可用，只是需要手动拖贴图。
- 暂不支持 glTF 文本格式（.gltf）与 FBX / OBJ 等其他格式，仅覆盖 GLB 二进制。

## English

### Highlights

- **Professional preview layout**: top bar (filename / animation picker / render modes / EV exposure) + right info panel (model stats + material & texture editing) + bottom toolbar + axis gizmo; shortcuts M, ←/→ and Space keep everything at your fingertips.
- **Auto-texturing**: scans a local game asset texture library and maps materials onto untextured models (configure the library path in settings); drag-and-drop PNG manual texturing also supported.
- **Animation playback**: plays skeletal and effect animations embedded in the glb, with loop toggle and 0.25x–2x speed control; the animation picker shows each clip's duration.
- **Render modes**: one-click switch between textured / unlit / clay / wireframe; skeleton display and smooth / flat shading toggle; multiple models can be stacked with per-model visibility.
- **Live material editing**: tweak base color, opacity, metalness, roughness, double-sided rendering and texture enablement in real time — preview only, never touches the file.
- **Offline by design**: SwiftUI + WKWebView shell with three.js / GLTFLoader fully embedded — zero network requests, works on air-gapped machines.

> **Platform Note: this is a native macOS app (SwiftUI + AppKit + WebKit, packaged as `.app` / `.dmg`). There is no Windows / Linux build.**

### Quick start

1. Download the DMG for your system from [Releases](https://github.com/hwl513782273/GLBViewer/releases/latest) (see "Choose a macOS build" below).
2. Open the DMG and drag `GLB查看器.app` into "Applications".
3. First launch: right-click → Open (or run `xattr -dr com.apple.quarantine /Applications/GLB查看器.app`).
4. Pick a folder on the left to list GLB files, click to preview; drag a PNG onto the window to texture the model manually.

Build from source (requires macOS 15+ and the Swift toolchain):

```
git clone https://github.com/hwl513782273/GLBViewer.git
cd GLBViewer
./build.sh
```

Package the DMG (requires the built-in hdiutil):

```
./make_dmg.sh
```

### Choose a macOS build

- **Apple Silicon (M1 or newer) — Recommended**: download `macOS15-GLBViewer-1.4-arm64.dmg` (native arm64, covers macOS 15 and later).

> All DMGs are ad-hoc signed and **not notarized**. Right-click → Open on first launch to pass Gatekeeper. Intel builds can be produced from the same source with the build commands above — zero source modification.

> Release naming format: `minimum-macOS-version-GLBViewer-version-arch` (e.g. `macOS15-GLBViewer-1.4-arm64.dmg`).

### Supported features

| Category | Item | Description |
|----------|--------|-------------|
| Models | GLB / glTF binary | Drag-drop or list loading; multi-model stacking with per-model visibility and removal |
| Animation | Skeletal clips | All embedded clips listed with durations; loop / speed / pause controls |
| Rendering | Four modes | Textured / unlit / clay / wireframe, plus smooth & flat shading toggle |
| Stats | Info panel | Faces / vertices / materials / meshes / bones / animation count / file size and path |
| Materials | Live editing | Color / opacity / metalness / roughness / double-sided / texture enable & reset |
| Textures | Auto + manual | Auto-mapped from a local texture library; drag PNG to apply; one-click reset |
| Lighting | Light panel | Key / ambient / fill intensity with azimuth & elevation, plus presets and ±EV exposure |

### Why this tool

- 🎯 **Built for game assets**: unpacked glbs without materials get dressed automatically via texture-library mapping, double-constrained by package and material names so textures never land on the wrong mesh.
- ⚡ **Zero dependency, fully offline**: three.js and GLTFLoader are embedded — no network, no account, no telemetry.
- 🦴 **Bone-level inspection**: skeleton visualization, flat shading and per-material editing make it a proper asset-inspection tool.
- 🖱️ **Frictionless**: ←/→ switches assets, Space pauses playback, M toggles the info panel, and the axis gizmo follows the camera.
- 📊 **Stats in sight**: faces, vertices, bones, animations — all visible in the right panel, no third-party counter needed.
- 🔒 **Read-only safe**: every material / texture edit affects the current preview only and never modifies the model file.

### Known limitations

- Ad-hoc signature trips Gatekeeper on first launch → right-click → Open; the app is not broken.
- Auto-texturing depends on a local unpacked game-asset directory (optional); without a texture library everything still works — you just drag textures by hand.
- glTF text format (.gltf) and other formats like FBX / OBJ are not supported yet; GLB binary only.

## 隐私与安全 / Privacy and security

- 完全本地运行：模型、贴图与统计信息不经过任何服务器，无遥测、无埋点 / Fully local: models, textures and stats never leave your machine — no telemetry, no tracking.
- 文件访问走 macOS 标准授权弹窗，处理过程全部可见可控 / File access goes through standard macOS permission prompts; every step is visible and revocable.
- 应用未公证（notarized），请仅从你信任的来源获取，并在首次打开时右键放行 / The app is not notarized — obtain it only from sources you trust and right-click → Open on first launch.

## 许可证 / License

> **MIT License** — 版权归 **banqiu** 所有（2026）。
>
> - 允许个人与商业免费使用、修改、再分发，须保留版权与许可声明。
> - 完整条款见 [LICENSE](https://github.com/hwl513782273/GLBViewer/blob/main/LICENSE)。

## 支持 / Support

GLB 查看器是一款免费开源工具，基于 MIT 许可发布，离线、无广告。如果你觉得好用，欢迎在 GitHub 上点个 Star，或反馈问题 / 提交 PR 帮它变得更好 —— 纯自愿。 GLBViewer is free, open-source, and ad-free. If it helps you, a GitHub Star or an issue/PR is warmly welcome — entirely optional.
