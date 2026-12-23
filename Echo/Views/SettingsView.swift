import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @AppStorage(EchoGlassSettings.storageKey) private var liquidGlassEnabled = EchoGlassSettings.deviceSupportsGlass

    var body: some View {
        List {
            Section("显示效果") {
                Toggle(isOn: $liquidGlassEnabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("高级模糊与液态玻璃")
                            .font(.body.weight(.medium))
                        Text("设备支持时默认开启（iOS 26 原生液态玻璃，旧版使用毛玻璃材质）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(theme.current.accentColor)
            }

            Section("主题配色") {
                ForEach(EchoTheme.allCases) { item in
                    Button {
                        theme.current = item
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(item.accentColor)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                                )

                            Text(item.displayName)
                                .foregroundStyle(.primary)

                            Spacer()

                            if theme.current == item {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(item.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("音源") {
                NavigationLink {
                    AudioSourcesView()
                } label: {
                    Label("音源管理", systemImage: "waveform.path.ecg")
                }
            }

            Section("关于") {
                HStack {
                    Text("Echo iOS")
                    Spacer()
                    Text("v0.1.0 (Phase 1)")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
