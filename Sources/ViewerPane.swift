// GLB查看器 - 3D 查看器面板 + WKWebView 封装
// 用途：3D 区（v1.4 起全部 UI 内置于 three.js 页面：顶栏/右栏/底部工具条）、PNG 大图预览
// 调用时机：主界面右栏；点击 PNG 时弹出预览
import SwiftUI
import WebKit
import AppKit
import UniformTypeIdentifiers

// MARK: - 右栏：查看器（v1.4：UI 全在网页层，这里只剩画布 + 拖拽）
struct ViewerPane: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ViewerWebView()
            .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
                handleDrop(providers)
            }
    }

    // 拖入文件：glb 替换加载；png = 贴到当前模型（v1.2 手动贴图）
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers {
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                DispatchQueue.main.async {
                    if url.pathExtension.lowercased() == "glb" {
                        state.bridge?.loadModel(url, replace: true)
                    } else if url.pathExtension.lowercased() == "png" {
                        state.bridge?.applyManualTexture(url)
                    }
                }
            }
            handled = true
        }
        return handled
    }
}

// MARK: - WKWebView 封装（NSViewRepresentable）
struct ViewerWebView: NSViewRepresentable {
    @EnvironmentObject var state: AppState

    func makeCoordinator() -> ViewerBridge { ViewerBridge() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // 注册 JS 消息通道（页面经 messageHandlers.viewer 上报 ready/loaded/screenshot/nav）
        cfg.userContentController.add(context.coordinator, name: "viewer")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")   // 透出 App 深色背景
        context.coordinator.attach(wv, state: state)
        state.bridge = context.coordinator
        // 加载打包进 bundle 的离线页面
        if let url = Bundle.main.url(forResource: "index.html", withExtension: nil, subdirectory: "web") {
            wv.loadFileURL(url, allowingReadAccessTo: Bundle.main.resourceURL ?? url.deletingLastPathComponent())
        }
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - PNG 大图预览（滚轮/捏合缩放）
struct ImagePreview: View {
    let url: URL?
    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(url?.lastPathComponent ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("重置") { scale = 1; offset = .zero }.buttonStyle(.borderless)
                Button("关闭") { scale = 1; offset = .zero; NSApp.keyWindow?.close() }.buttonStyle(.borderless)
            }
            .padding(10)
            Divider()
            if let url, let img = NSImage(contentsOfFile: url.path) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .scaleEffect(scale)
                    .offset(offset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .gesture(MagnificationGesture()
                        .onChanged { scale = max(0.2, min(8, $0)) }
                        .onEnded { _ in })
                    .gesture(DragGesture()
                        .onChanged { offset = CGSize(width: $0.translation.width, height: $0.translation.height) }
                        .onEnded { _ in })
            } else {
                Text("无法读取图片").foregroundStyle(.secondary).padding(40)
            }
        }
        .frame(minWidth: 640, minHeight: 560)
    }
}
