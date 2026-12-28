import SwiftUI

/// 引导流程页定义与导航决策（纯值类型，便于单元测试）
enum OnboardingStep: Int, CaseIterable, Identifiable, Equatable, Sendable {
    case welcome = 0
    case disclaimer = 1
    case theme = 2
    case platformLogin = 3
    case ready = 4

    var id: Int { rawValue }

    static var pageCount: Int { allCases.count }
    static var lastIndex: Int { allCases.count - 1 }

    var isLast: Bool { self == .ready }
    var showsTopSkipAllButton: Bool { !isLast }
    var supportsStepSkip: Bool { self == .platformLogin }

    var primaryButtonTitle: String {
        isLast ? "开始使用" : "继续"
    }

    func next() -> OnboardingStep? {
        OnboardingStep(rawValue: rawValue + 1)
    }

    static func clamped(rawIndex: Int) -> OnboardingStep {
        let clamped = max(0, min(lastIndex, rawIndex))
        return OnboardingStep(rawValue: clamped) ?? .welcome
    }
}

/// 引导主题页预览状态（封面取色 vs 平台预设）
struct OnboardingThemePreview: Equatable, Sendable {
    let title: String
    let subtitle: String
    let isCoverColor: Bool

    static func make(theme: EchoTheme, coverColorEnabled: Bool) -> OnboardingThemePreview {
        if coverColorEnabled {
            return OnboardingThemePreview(
                title: "封面取色",
                subtitle: "随当前播放歌曲封面自动提取强调色",
                isCoverColor: true
            )
        }
        return OnboardingThemePreview(
            title: theme.displayName,
            subtitle: "当前主题强调色预览",
            isCoverColor: false
        )
    }
}

@MainActor
struct OnboardingView: View {
    var onFinish: () -> Void
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var coverColor = CoverColorStore.shared
    @ObservedObject private var credentialStore = PlatformCredentialStore.shared

    @State private var page = OnboardingStep.welcome.rawValue
    @State private var showingBiliQrLogin = false
    @State private var qrLoginPlatform: CredentialPlatform?
    @State private var pendingLoginNotice: String?
    @State private var loginNotice: String?
    @State private var profileRefreshToken = 0

    private var currentStep: OnboardingStep {
        OnboardingStep.clamped(rawIndex: page)
    }

    var body: some View {
        let _ = profileRefreshToken
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if currentStep.showsTopSkipAllButton {
                    Button("跳过") { onFinish() }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 28)
            .padding(.horizontal, 20)
            .padding(.top, 12)

            TabView(selection: $page) {
                welcomePage.tag(OnboardingStep.welcome.rawValue)
                disclaimerPage.tag(OnboardingStep.disclaimer.rawValue)
                themePage.tag(OnboardingStep.theme.rawValue)
                platformLoginPage.tag(OnboardingStep.platformLogin.rawValue)
                readyPage.tag(OnboardingStep.ready.rawValue)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            HStack(spacing: 12) {
                if currentStep.supportsStepSkip {
                    Button {
                        advancePage()
                    } label: {
                        Text("跳过此页")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.bordered)
                }

                if currentStep.isLast {
                    Button {
                        onFinish()
                    } label: {
                        Text(currentStep.primaryButtonTitle)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        advancePage()
                    } label: {
                        Text(currentStep.primaryButtonTitle)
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
        .sheet(isPresented: $showingBiliQrLogin, onDismiss: {
            profileRefreshToken += 1
            if let pending = pendingLoginNotice {
                pendingLoginNotice = nil
                loginNotice = pending
            }
        }) {
            BiliQrLoginSheet { message in
                pendingLoginNotice = message
            }
        }
        .sheet(item: $qrLoginPlatform, onDismiss: {
            profileRefreshToken += 1
            if let pending = pendingLoginNotice {
                pendingLoginNotice = nil
                loginNotice = pending
            }
        }) { platform in
            PlatformQrLoginSheet(platform: platform) { message in
                pendingLoginNotice = message
            }
        }
    }

    private func advancePage() {
        guard let next = currentStep.next() else {
            onFinish()
            return
        }
        withAnimation(.easeInOut(duration: 0.25)) {
            page = next.rawValue
        }
    }

    private var welcomePage: some View {
        VStack(spacing: 20) {
            Spacer()
            Image("EchoIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 108, height: 108)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                .accessibilityLabel("Echo 应用图标")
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

    private var coverColorGradient: AngularGradient {
        AngularGradient(
            colors: [
                EchoTheme.qqGreen.accentColor,
                EchoTheme.kugouBlue.accentColor,
                EchoTheme.wisteria.accentColor,
                EchoTheme.bilibiliPink.accentColor,
                EchoTheme.neteaseRed.accentColor,
                EchoTheme.qqGreen.accentColor
            ],
            center: .center
        )
    }

    private var themePage: some View {
        let preview = OnboardingThemePreview.make(
            theme: theme.current,
            coverColorEnabled: coverColor.isEnabled
        )
        let coverSelected = ThemePresetSelection.isCoverColorSelected(
            coverColorEnabled: coverColor.isEnabled
        )

        return ScrollView {
            VStack(spacing: 18) {
                Spacer(minLength: 16)
                Text("选择主题色")
                    .font(.title.weight(.bold))
                Text("点按下方选项实时预览，之后可随时在设置中更改。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                HStack(spacing: 14) {
                    if preview.isCoverColor {
                        if let coverPrimary = coverColor.palette?.primary {
                            Image(systemName: "play.circle.fill")
                                .font(.largeTitle)
                                .foregroundStyle(coverPrimary)
                        } else {
                            Image(systemName: "paintpalette.fill")
                                .font(.title)
                                .foregroundStyle(coverColorGradient)
                        }
                    } else {
                        Image(systemName: "play.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(theme.current.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preview.title)
                            .font(.headline)
                        Text(preview.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(16)
                .echoGlass(cornerRadius: 16)
                .padding(.horizontal, 24)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        ThemePresetSelection.selectCoverColor(theme: theme, coverColor: coverColor)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(coverColorGradient)
                            .frame(width: 36, height: 36)
                            .overlay {
                                if coverSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                }
                            }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("封面取色")
                                .font(.subheadline.weight(coverSelected ? .semibold : .medium))
                                .foregroundStyle(.primary)
                            Text("跟随当前播放歌曲封面自动提取强调色")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        if coverSelected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(theme.accentColor, lineWidth: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
                    ForEach(EchoTheme.allCases) { item in
                        let selected = ThemePresetSelection.isPlatformThemeSelected(
                            item,
                            current: theme.current,
                            useCustomSeedColor: theme.useCustomSeedColor,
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
                Spacer(minLength: 24)
            }
        }
    }

    private var platformLoginPage: some View {
        ScrollView {
            VStack(spacing: 18) {
                Spacer(minLength: 12)
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 46))
                    .foregroundStyle(theme.accentColor)
                Text("第三方平台登录")
                    .font(.title.weight(.bold))
                Text("可选登录常用音乐平台以同步歌单或提升体验。扫码时支持保存二维码到相册并用对应 App 扫相册登录；也可直接跳过，之后随时在设置中配置。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                VStack(spacing: 10) {
                    ForEach(CredentialPlatform.allCases.filter { $0 != .ximalaya }) { platform in
                        onboardingPlatformRow(platform)
                    }
                }
                .padding(.horizontal, 24)

                if let loginNotice {
                    Text(loginNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                Spacer(minLength: 24)
            }
        }
    }

    private func onboardingPlatformRow(_ platform: CredentialPlatform) -> some View {
        let meta = credentialStore.meta(for: platform)
        let isLoggedIn = meta.length > 0
        let nickname = isLoggedIn ? PlatformProfileStorage.nickname(for: platform) : nil

        return HStack(spacing: 12) {
            PlatformIconView(platform: platform, containerSize: 42, cornerRadius: 12, iconSize: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(platform.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if isLoggedIn {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(platform.brandColor)
                        Text(nickname.map { "已登录 · \($0)" } ?? "已登录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("未登录 · 支持扫码或存图扫相册")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                if platform == .bilibili {
                    showingBiliQrLogin = true
                } else {
                    qrLoginPlatform = platform
                }
            } label: {
                Text(isLoggedIn ? "重新登录" : "扫码登录")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.bordered)
            .tint(isLoggedIn ? .secondary : theme.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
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
