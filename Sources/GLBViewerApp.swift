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
