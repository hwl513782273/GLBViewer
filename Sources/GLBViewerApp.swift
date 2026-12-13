// GLB查看器 - 应用入口
// 用途：@main 入口、窗口、品牌头、关于界面
// 调用时机：应用启动即走这里
import SwiftUI
import AppKit

// MARK: - AppDelegate（关于窗口路由）
final class AppDelegate: NSObject, NSApplicationDelegate {
    // showAbout：品牌头「关于」按钮与 OPEN_ABOUT 环境变量共用，版权只维护这一处
    func showAbout() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let alert = NSAlert()
        alert.messageText = "GLB查看器"
        alert.informativeText = """
        轻量 GLB 模型查看器
        支持动画播放、材质贴图编辑、渲染模式、技能特效查看、多模型叠加

        版本 \(version)
        Copyright © 2026 banqiu. Released under the MIT License.
        """
        alert.icon = NSImage(named: "NSApplicationIcon")
        alert.alertStyle = .informational
        alert.runModal()
    }
}

@main
struct GLBViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("GLB查看器") {
            MainView()
                .environmentObject(state)
                .frame(minWidth: 1200, minHeight: 720)
                .preferredColorScheme(.dark)
                .tint(Color.blue)
                // v1.5 文件关联：Finder 双击 .glb /「打开方式」进来的文件都走这里
                // App 未启动时会先启动再回调一次；已启动时每次双击都回调（替换当前模型）
                .onOpenURL { url in
                    state.openFile(url)
                }
                .onAppear {
                    // GLB_DSTS_URL 环境变量：启动后把 webview 导到该 URL（HTTP 对照测试用）
                    if let u = ProcessInfo.processInfo.environment["GLB_DSTS_URL"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            state.bridge?.loadDstsPage(u)
                        }
                    }
                    // debugLoadURL 一次性调试：启动后直接把 webview 导到该 URL（HTTP 对照测试用，读一次即清）
                    if let u = UserDefaults.standard.string(forKey: "debugLoadURL") {
                        UserDefaults.standard.removeObject(forKey: "debugLoadURL")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            state.bridge?.loadDstsPage(u)
                        }
                    }
                    // OPEN_ABOUT=1 启动时自动弹关于（DMG 验证用）
                    if ProcessInfo.processInfo.environment["OPEN_ABOUT"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { appDelegate.showAbout() }
                    }
                    // GLB_OPEN=<路径> 启动自动加载该模型（命令行打开/自动化验证用）
                    if let p = ProcessInfo.processInfo.environment["GLB_OPEN"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            state.bridge?.loadModel(URL(fileURLWithPath: p), replace: true)
                        }
                    }
                    // autoLoadPath 一次性自动加载：defaults 写入 → 启动读一次即清（自动化验收用，LS 启动也能生效）
                    if let p = UserDefaults.standard.string(forKey: "autoLoadPath") {
                        UserDefaults.standard.removeObject(forKey: "autoLoadPath")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            state.bridge?.loadModel(URL(fileURLWithPath: p), replace: true)
                        }
                    }
                    // autoLoadFx 一次性功能验收：skeleton/flat/light 依次自动开启（读一次即清）
                    if let fx = UserDefaults.standard.string(forKey: "autoLoadFx") {
                        UserDefaults.standard.removeObject(forKey: "autoLoadFx")
                        let parts = fx.split(separator: ",").map(String.init)
                        func later(_ sec: Double, _ f: @escaping () -> Void) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + sec, execute: f)
                        }
                        if parts.contains("skeleton") { later(2.5) { state.bridge?.setSkeleton(true) } }
                        if parts.contains("anchor") { later(3.0) { state.bridge?.setAnchor(true) } }
                        if parts.contains("flat") { later(3.5) { state.bridge?.setFlat(true) } }
                        // v1.4：渲染模式验收（tex/nolight/clay/wire 任一）
                        if let mode = parts.first(where: { ["tex","nolight","clay","wire"].contains($0) }) {
                            later(4.5) { state.bridge?.setRenderMode(mode) }
                        }
                        // 固定角度强光：顺带验证非跟随模式（follow=false 走 az/el 球坐标）
                        if parts.contains("light") { later(4.5) { state.bridge?.setLight("{\"key\":2.2,\"amb\":0.15,\"fill\":0.0,\"az\":45,\"el\":50,\"follow\":false}") } }
                        // v1.6 拖拽视角 / 信息栏收起：自动化验收用（App 内没有 URL 参数，只能走桥接）
                        if parts.contains("fly") { later(5.0) { state.bridge?.setFly(true) } }
                        if parts.contains("nopanel") { later(5.5) { state.bridge?.setInfoPanel(false) } }
                        // v1.6.6 验收：clip_bs01 → 自动播放该技能（验证特效是否跟着出来）
                        if parts.contains("gamecam") { later(5.2) { state.bridge?.setGameCam(true) } }
                        if let c = parts.first(where: { $0.hasPrefix("clip_") }) {
                            let name = String(c.dropFirst(5))
                            later(6.0) { state.bridge?.playClipByName(name) }
                        }
                    }
                }
        }
    }
}

// MARK: - 品牌头（skill 规范：图标+名称+版本，右侧操作按钮）
struct BrandHeader: View {
    @EnvironmentObject var state: AppState
    var appDelegateRef: () -> Void   // 关于按钮路由到 showAbout
    var onPickFolder: () -> Void
    var onDsts: () -> Void           // v1.8：dsts 渲染模式进出
    // v1.6 四分栏显隐状态：与 MainView 共用同一批键，任一处切换另一边自动同步
    @AppStorage("showFolders") private var showFolders = true
    @AppStorage("showFiles") private var showFiles = true
    @AppStorage("showInfo") private var showInfo = true
    // v1.9 路径输入框（状态在 AppState，验收通道共用）
    @State private var pathInput = ""
    @State private var pathInvalid = false

    var body: some View {
        HStack(spacing: 10) {
            // 左上角应用图标 36pt（与 App 图标一致）
            if let icon = NSImage(named: "NSApplicationIcon") {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .cornerRadius(8)
            }
            Text("GLB查看器").font(.title2.bold())
            Text("v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            /* v1.6 四分栏开关：第 1 栏目录 / 第 2 栏素材 / 第 4 栏信息。
               用途：任意一栏都能收起，收起后视口自动占满剩余宽度。
               调用时机：点击按钮；状态经 @AppStorage 持久化，下次启动保持。 */
            HStack(spacing: 2) {
                Button { showFolders.toggle() } label: {
                    Image(systemName: "sidebar.left")
                        .foregroundStyle(showFolders ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("显示 / 收起目录栏（第 1 栏）")

                Button { showFiles.toggle() } label: {
                    Image(systemName: "square.grid.2x2")
                        .foregroundStyle(showFiles ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("显示 / 收起素材栏（第 2 栏）")

                Button { showInfo.toggle() } label: {
                    Image(systemName: "sidebar.right")
                        .foregroundStyle(showInfo ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("显示 / 收起信息栏（第 4 栏）")
            }
            .padding(.trailing, 10)
            // v1.8：dsts 渲染模式（内嵌 dsts-viewer 整站，游戏原版 cel 画质）
            Button(action: onDsts) {
                Image(systemName: state.dstsMode ? "rectangle.arrowtriangle.2.inward" : "sparkles")
            }
            .buttonStyle(.borderless)
            .help(state.dstsMode ? "返回原版查看器" : "dsts 渲染模式（游戏原版画质）")
            .padding(.trailing, 8)
            // v1.9：路径输入框——粘贴任意路径回车：文件夹跳转浏览 / glb 直接加载
            TextField("输入路径，回车跳转 / 加载", text: $state.pathInput, onCommit: { state.jumpToPath(state.pathInput) })
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)
                .overlay(RoundedRectangle(cornerRadius: 4)
                    .stroke(state.pathInvalid ? Color.red : Color.clear, lineWidth: 1.5))
                .onChange(of: state.pathInput) { _ in state.pathInvalid = false }
                .padding(.trailing, 8)
            // 选择根目录
            Button(action: onPickFolder) {
                Image(systemName: "folder.badge.plus")
            }
            .buttonStyle(.borderless)
            .help("选择素材根目录")
            .padding(.trailing, 8)
            // 关于
            Button(action: appDelegateRef) {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .help("关于")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(NSColor.windowBackgroundColor))
    }
}
