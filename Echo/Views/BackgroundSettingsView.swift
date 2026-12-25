import PhotosUI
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
                Toggle("播放页封面模糊背景", isOn: $store.playerCoverBlurEnabled)
                Toggle("动态缓慢缩放背景", isOn: $store.dynamicBackgroundEnabled)
            } header: {
                Text("播放页与动效")
            } footer: {
                Text("当系统开启「减弱动态效果」时，动态背景会自动暂停。")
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
    func echoPageBackground(ignoresSafeArea: Bool = false) -> some View {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animateScale = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                EchoSurfaceTokens.level0
                if let image = store.customImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(shouldAnimate && animateScale ? 1.08 : 1.0)
                        .blur(radius: store.blurRadius)
                        .opacity(store.opacity)
                        .overlay(Color.black.opacity(store.dimming))
                        .clipped()
                        .onAppear {
                            updateAnimation()
                        }
                        .onChange(of: shouldAnimate) { _, _ in
                            updateAnimation()
                        }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }

    private var shouldAnimate: Bool {
        store.dynamicBackgroundEnabled && !reduceMotion
    }

    private func updateAnimation() {
        if shouldAnimate {
            withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) {
                animateScale = true
            }
        } else {
            animateScale = false
        }
    }
}

@MainActor
struct PlayerCoverBackgroundLayer: View {
    let coverURL: URL?
    let fallbackColors: [Color]

    @ObservedObject private var store = BackgroundSettingsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animateScale = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: fallbackColors,
                    startPoint: .top,
                    endPoint: .bottom
                )

                if store.playerCoverBlurEnabled, let coverURL {
                    CachedImage(url: coverURL) { image in
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .scaleEffect(shouldAnimate && animateScale ? 1.15 : 1.05)
                            .blur(radius: max(18, store.blurRadius))
                            .opacity(max(0.45, store.opacity))
                            .overlay(Color.black.opacity(max(0.25, store.dimming)))
                            .clipped()
                    } placeholder: {
                        Color.clear
                    }
                    .onAppear { updateAnimation() }
                    .onChange(of: shouldAnimate) { _, _ in updateAnimation() }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }

    private var shouldAnimate: Bool {
        store.dynamicBackgroundEnabled && !reduceMotion
    }

    private func updateAnimation() {
        if shouldAnimate {
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) {
                animateScale = true
            }
        } else {
            animateScale = false
        }
    }
}
