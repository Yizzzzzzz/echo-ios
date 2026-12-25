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
                Toggle("模糊封面", isOn: $store.backdrop.blurEnabled)
                if store.backdrop.blurEnabled {
                    VStack {
                        LabeledContent("模糊强度", value: "\(Int(store.coverBlurAmount.rounded()))")
                        Slider(value: $store.coverBlurAmount, in: 0...500, step: 5)
                    }
                    VStack {
                        LabeledContent("压暗程度", value: "\(Int((store.coverBlurDarken * 100).rounded()))%")
                        Slider(value: $store.coverBlurDarken, in: 0...0.8, step: 0.05)
                    }
                }
                Toggle("动态背景", isOn: $store.backdrop.dynamicEnabled)
                Toggle("音频律动", isOn: $store.backdrop.reactiveEnabled)
            } header: {
                Text("播放页与动效")
            } footer: {
                Text("音频律动会同时开启动态背景。开启「减弱动态效果」后暂停动效，低电量模式下降低帧率。")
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

    @ObservedObject private var store = BackgroundSettingsStore.shared

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: fallbackColors,
                    startPoint: .top,
                    endPoint: .bottom
                )

                if store.backdrop.dynamicEnabled {
                    FlowingCoverBackground(coverURL: coverURL, reactive: store.backdrop.reactiveEnabled)
                } else if store.backdrop.blurEnabled, let coverURL {
                    CachedImage(url: coverURL) { image in
                        // Android blurs a 640px remote or 384px local thumbnail before cropping.
                        let size = proxy.size
                        let strength = coverURL.isFileURL ? min(64, store.coverBlurAmount) : store.coverBlurAmount
                        let reference: CGFloat = coverURL.isFileURL ? 384 : 640
                        let scale = max(1, strength / 25)
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: size.width / scale, height: size.height / scale)
                            .clipped()
                            .blur(radius: min(25, strength) * max(size.width, size.height) / reference, opaque: true)
                            .scaleEffect(scale)
                            .frame(width: size.width, height: size.height)
                            .overlay(Color.black.opacity(store.coverBlurDarken))
                            .clipped()
                    } placeholder: {
                        Color.clear
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}
