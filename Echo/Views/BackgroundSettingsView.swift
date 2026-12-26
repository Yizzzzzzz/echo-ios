import PhotosUI
import Combine
import SwiftUI

@MainActor
struct BackgroundSettingsView: View {
    @ObservedObject private var store = BackgroundSettingsStore.shared
    @State private var selectedItem: PhotosPickerItem?
    @State private var statusMessage = ""

    var body: some View {
        List {
            Section {
                if let image = store.customImage {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 150)
                            .blur(radius: store.blurRadius * 0.4)
                            .overlay(Color.black.opacity(store.dimming))
                            .opacity(store.opacity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Text("当前背景预览")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }

                PhotosPicker(selection: $selectedItem, matching: .images) {
                    Label(store.customImage == nil ? "选择背景图片" : "更换背景图片", systemImage: "photo.on.rectangle")
                }

                if store.customImage != nil {
                    Button("清除背景图片", role: .destructive) {
                        store.removeCustomImage()
                        statusMessage = "已清除自定义背景图片"
                    }
                }
            } header: {
                Text("应用背景图")
            } footer: {
                Text("图片会降采样后缓存在本地文档目录，仅用于界面背景展示。")
            }

            Section("背景参数") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("透明度")
                        Spacer()
                        Text("\(Int((store.opacity * 100).rounded()))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $store.opacity, in: 0.05...1.0, step: 0.05)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("模糊半径")
                        Spacer()
                        Text("\(Int(store.blurRadius.rounded())) pt")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $store.blurRadius, in: 0...40, step: 1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("明暗遮罩")
                        Spacer()
                        Text("\(Int((store.dimming * 100).rounded()))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $store.dimming, in: 0...0.8, step: 0.05)
                }
            }

            Section {
                Button("恢复默认背景设置", role: .destructive) {
                    store.restoreDefaults()
                    statusMessage = "已恢复默认背景设置"
                }
            }

            if !statusMessage.isEmpty {
                Section {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("背景")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selectedItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    store.saveCustomImageData(data)
                    statusMessage = "背景图片已更新"
                } else {
                    statusMessage = "无法读取所选图片"
                }
            }
        }
    }
}

// 放在 NavigationStack 内，避免系统导航容器遮住背景图。
@MainActor
private struct EchoPageBackgroundModifier: ViewModifier {
    let ignoresSafeArea: Bool
    @ObservedObject private var store = BackgroundSettingsStore.shared

    func body(content: Content) -> some View {
        content.background {
            if store.customImage != nil {
                AppBackgroundLayer()
            } else if ignoresSafeArea {
                EchoSurfaceTokens.level0.ignoresSafeArea()
            } else {
                EchoSurfaceTokens.level0
            }
        }
    }
}

@MainActor
private struct EchoListBackground: ViewModifier {
    @ObservedObject private var store = BackgroundSettingsStore.shared

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(store.customImage == nil ? .automatic : .hidden)
            .background {
                if store.customImage != nil { AppBackgroundLayer() }
            }
    }
}

@MainActor
private struct EchoRowBackground: ViewModifier {
    @ObservedObject private var store = BackgroundSettingsStore.shared

    func body(content: Content) -> some View {
        let fill: Material? = store.customImage == nil ? nil : .ultraThin
        content.listRowBackground(fill.map { Rectangle().fill($0) })
    }
}

extension View {
    @MainActor
    func echoPageBackground(ignoresSafeArea: Bool = true) -> some View {
        modifier(EchoPageBackgroundModifier(ignoresSafeArea: ignoresSafeArea))
    }

    @MainActor
    func echoListBackground() -> some View { modifier(EchoListBackground()) }
    @MainActor
    func echoRowBackground() -> some View { modifier(EchoRowBackground()) }
}

@MainActor
struct AppBackgroundLayer: View {
    @ObservedObject private var store = BackgroundSettingsStore.shared

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                EchoSurfaceTokens.level0
                if let image = store.customImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: store.blurRadius)
                        .opacity(store.opacity)
                        .overlay(Color.black.opacity(store.dimming))
                        .clipped()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}

@MainActor
struct PlayerCoverBackgroundLayer: View {
    let coverURL: URL?
    let fallbackColors: [Color]
    var effectsSettled: Bool = true

    @ObservedObject private var store = BackgroundSettingsStore.shared
    @StateObject private var renderState = PlayerBackdropRenderState()
    @ObservedObject private var colors = CoverColorStore.shared
    @Environment(\.scenePhase) private var phase
    @State private var retry = 0

    private struct RenderID: Equatable {
        let request: PlayerBackdropRenderState.Request
        let retry: Int
    }

    private var request: PlayerBackdropRenderState.Request {
        .init(mode: store.backdrop, url: coverURL, blur: store.coverBlurAmount, darken: store.coverBlurDarken)
    }

    private var cachedPalette: CoverColorPalette? { colors.cachedPalette(for: coverURL) }

    private var baseGradientColors: [Color] {
        guard store.backdrop != .off, coverURL != nil else { return fallbackColors }
        return cachedPalette?.backgroundGradientColors ?? [
            Color(red: 0.20, green: 0.24, blue: 0.38), Color(red: 0.06, green: 0.08, blue: 0.16)
        ]
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: baseGradientColors,
                    startPoint: .top,
                    endPoint: .bottom
                )

                if store.backdrop.dynamicEnabled {
                    // 过渡期间不实例化/驱动 Metal Shader，仅保留配色一致的轻量渐变底；不加 opacity 过渡避免拖动首帧动画抖动。
                    if effectsSettled {
                        FlowingCoverBackground(
                            coverURL: coverURL,
                            reactive: store.backdrop.reactiveEnabled,
                            initialPalette: cachedPalette,
                            effectsSettled: effectsSettled
                        )
                    }
                } else if let blurred = renderState.image(for: request) {
                    Image(uiImage: blurred)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .task(id: RenderID(request: request, retry: retry)) { [request] in
            await renderState.render(request)
        }
        .onChange(of: phase) { _, next in
            if next == .active { retry &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: CoverImageCache.didLoad)
            .receive(on: DispatchQueue.main)) { event in
            if let url = event.object as? URL, renderState.coverDidLoad(url, for: request) {
                retry &+= 1
            }
        }
    }
}
