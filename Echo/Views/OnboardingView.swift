import SwiftUI

@MainActor
struct OnboardingView: View {
    var onFinish: () -> Void
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var coverColor = CoverColorStore.shared
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < 3 {
                    Button("跳过") { onFinish() }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            TabView(selection: $page) {
                welcomePage.tag(0)
                disclaimerPage.tag(1)
                themePage.tag(2)
                readyPage.tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            HStack {
                if page < 3 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { page += 1 }
                    } label: {
                        Text("继续")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        onFinish()
                    } label: {
                        Text("开始使用")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
        .background(EchoSurfaceTokens.level0.ignoresSafeArea())
    }

    private var welcomePage: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "music.note.house.fill")
                .font(.system(size: 68))
                .foregroundStyle(theme.accentColor)
                .padding(24)
                .background(theme.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            Text("欢迎使用 Echo")
                .font(.largeTitle.weight(.bold))
            Text("原生 iOS 体验的个人音乐播放器，聚合多平台检索、本地曲库与自定义音源。")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
    }

    private var disclaimerPage: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 58))
                .foregroundStyle(theme.accentColor)
            Text("使用声明")
                .font(.title.weight(.bold))
            VStack(alignment: .leading, spacing: 14) {
                Label("本应用仅供个人学习与日常听歌使用。", systemImage: "person.fill")
                Label("在线音源均来自第三方平台或你自行导入的自定义音源脚本。", systemImage: "waveform")
                Label("本应用不托管、不存储任何第三方版权音频内容。", systemImage: "externaldrive.badge.checkmark")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 24)
            Spacer()
        }
    }

    private var themePage: some View {
        VStack(spacing: 20) {
            Spacer()
            Text("选择主题色")
                .font(.title.weight(.bold))
            Text("点按下方色块实时预览，之后可随时在设置中更改。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            HStack(spacing: 14) {
                Image(systemName: "play.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(theme.current.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.current.displayName)
                        .font(.headline)
                    Text("当前主题强调色预览")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .echoGlass(cornerRadius: 16)
            .padding(.horizontal, 24)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
                ForEach(EchoTheme.allCases) { item in
                    let selected = ThemePresetSelection.isPlatformThemeSelected(
                        item, current: theme.current, useCustomSeedColor: theme.useCustomSeedColor,
                        coverColorEnabled: coverColor.isEnabled
                    )
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            ThemePresetSelection.selectPlatformTheme(item, theme: theme, coverColor: coverColor)
                        }
                    } label: {
                        VStack(spacing: 8) {
                            Circle()
                                .fill(item.accentColor)
                                .frame(width: 36, height: 36)
                                .overlay {
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            Text(item.displayName)
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(item.accentColor, lineWidth: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            Spacer()
        }
    }

    private var readyPage: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 60))
                .foregroundStyle(theme.accentColor)
            Text("准备就绪")
                .font(.title.weight(.bold))
            Text("你可以在「设置 → 首页与启动」中随时调整启动默认页、首页分组顺序或重看本引导。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
    }
}
