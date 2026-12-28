import PhotosUI
import Combine
import SwiftUI

@MainActor
struct BackgroundSettingsView: View {
    private enum ResetTarget: Equatable {
        case clearImage
        case restoreDefaults
    }

    @ObservedObject private var store = BackgroundSettingsStore.shared
    @State private var selectedItem: PhotosPickerItem?
    @State private var statusMessage = ""
    @State private var resetConfirmation = DestructiveConfirmationState<ResetTarget>()

    static func previewScale(width: CGFloat, screen: CGSize) -> CGFloat {
        min(width / max(1, screen.width), 240 / max(1, screen.height))
    }

    var body: some View {
        List {
            Section {
                if store.customImage != nil {
                    GeometryReader { geo in
                        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                            .first { $0.activationState == .foregroundActive }?.keyWindow?.bounds.size
                            ?? UIScreen.main.bounds.size
                        let scale = Self.previewScale(width: geo.size.width, screen: screen)
                        AppBackgroundLayer(previewScale: scale)
                            .frame(width: screen.width * scale, height: screen.height * scale)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: 240)
                    Picker("显示方式", selection: $store.contentMode) {
                        Text("充满屏幕").tag(CustomBackgroundContentMode.fill)
                        Text("完整显示").tag(CustomBackgroundContentMode.fitBlurred)
                    }.pickerStyle(.segmented)
                    if store.contentMode == .fill {
                        Picker("裁切焦点", selection: $store.focus) {
                            Text("居中").tag(BackgroundFocus.center)
                            Text("偏上").tag(BackgroundFocus.top)
                            Text("偏下").tag(BackgroundFocus.bottom)
                        }.pickerStyle(.segmented)
                    }
                }

                PhotosPicker(selection: $selectedItem, matching: .images) {
                    Label(store.customImage == nil ? "选择背景图片" : "更换背景图片", systemImage: "photo.on.rectangle")
                }

                if store.customImage != nil {
                    Button("清除背景图片", role: .destructive) {
                        resetConfirmation.request(.clearImage)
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
                    resetConfirmation.request(.restoreDefaults)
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
        .echoDestructiveConfirmation($resetConfirmation) { target in
            switch target {
            case .clearImage:
                return DestructiveConfirmationSpec(
                    title: "清除自定义背景图片？",
                    message: "将删除本地缓存的自定义背景图片文件，恢复为纯色背景。",
                    confirmTitle: "清除背景图片"
                )
            case .restoreDefaults:
                return DestructiveConfirmationSpec(
                    title: "恢复默认背景设置？",
                    message: "将清除自定义背景图片并将透明度、模糊半径与明暗遮罩恢复为默认值。",
                    confirmTitle: "恢复默认设置"
                )
            }
        } onConfirm: { target in
            switch target {
            case .clearImage:
                store.removeCustomImage()
                statusMessage = "已清除自定义背景图片"
            case .restoreDefaults:
                store.restoreDefaults()
                statusMessage = "已恢复默认背景设置"
            }
        }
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

    var previewScale: CGFloat? = nil
    private var anchor: Alignment {
        switch store.focus {
        case .center: return .center
        case .top: return .top
        case .bottom: return .bottom
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                EchoSurfaceTokens.level0
                if let image = store.customImage {
                    ZStack {
                        if store.contentMode == .fill {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: size.width, height: size.height, alignment: anchor)
                        } else {
                            if let edge = store.edgeImage {
                                Image(uiImage: edge).resizable().scaledToFill()
                                    .frame(width: size.width, height: size.height)
                                    .overlay(Color.black.opacity(0.22))
                            }
                            Image(uiImage: image).resizable().scaledToFit()
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .blur(radius: store.blurRadius * (previewScale ?? 1))
                    .opacity(store.opacity)
                    .overlay(Color.black.opacity(store.dimming))
                }
            }
            .clipped()
        }
        .ignoresSafeArea(edges: previewScale == nil ? .all : [])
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
        .current(store, url: coverURL)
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
                if store.backdrop != .off {
                    Color.black.opacity(min(0.85, max(0, store.coverBlurDarken)))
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
