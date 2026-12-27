import SwiftUI
import UIKit

struct ExportedAudioFileItem: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 替代 Menu 内 ShareLink 的系统文件导出表，避免 ShareLink 在 Menu 打开期间异步刷新导致菜单回顶。
struct EchoFileExportSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// 播放器更多菜单的稳定纯值输入；配合 UIKit UIButton + UIMenu 冻结门控，
/// 菜单打开期间绝不替换 button.menu，待关闭动画结束后再应用缓存的最新状态。
struct PlayerMoreOptionsState: Equatable, Sendable {
    let songID: String?
    let isFavorite: Bool
    let isDisliked: Bool
    let hasPlaylists: Bool
    let downloadedURL: URL?
    let displayTitle: String
    let displayArtist: String
    let publicURL: URL?
    let isShowingLyrics: Bool
    let landscapePlayer: Bool
    let lyricDisplayMode: LyricDisplayMode
    let lyricSourceStatus: LyricSourceStatus
    let buttonSize: CGFloat
    let accessibilityLabel: String

    init(
        songID: String?,
        isFavorite: Bool,
        isDisliked: Bool,
        hasPlaylists: Bool,
        downloadedURL: URL?,
        displayTitle: String,
        displayArtist: String,
        publicURL: URL?,
        isShowingLyrics: Bool,
        landscapePlayer: Bool = false,
        lyricDisplayMode: LyricDisplayMode,
        lyricSourceStatus: LyricSourceStatus = .idle(),
        buttonSize: CGFloat,
        accessibilityLabel: String
    ) {
        self.songID = songID
        self.isFavorite = isFavorite
        self.isDisliked = isDisliked
        self.hasPlaylists = hasPlaylists
        self.downloadedURL = downloadedURL
        self.displayTitle = displayTitle
        self.displayArtist = displayArtist
        self.publicURL = publicURL
        self.isShowingLyrics = isShowingLyrics
        self.landscapePlayer = landscapePlayer
        self.lyricDisplayMode = lyricDisplayMode
        self.lyricSourceStatus = lyricSourceStatus
        self.buttonSize = buttonSize
        self.accessibilityLabel = accessibilityLabel
    }

    var hasSong: Bool { songID != nil }
}

/// 播放器更多菜单的回调集合（不参与 Equatable 比较；歌曲级操作在菜单构建/打开时绑定到对应 songID）。
struct PlayerMoreOptionsActions {
    var onToggleFavorite: (() -> Void)? = nil
    var onToggleDislike: (() -> Void)? = nil
    var onShowArtist: (() -> Void)? = nil
    var onEditSong: (() -> Void)? = nil
    var onAddToPlaylist: (() -> Void)? = nil
    var onExportDownloaded: ((URL) -> Void)? = nil
    var onSelectDisplayMode: ((LyricDisplayMode) -> Void)? = nil
    var onSelectLyricSource: ((LyricSourcePreference) -> Void)? = nil
    var onShowBiliSubtitles: (() -> Void)? = nil
    var onShowLyricPreferences: (() -> Void)? = nil
    var onStartSelectingLines: (() -> Void)? = nil
    var onEditLyrics: (() -> Void)? = nil
    var onSwitchSource: (() -> Void)? = nil
    var onShowQuality: (() -> Void)? = nil
    var onShowArtwork: (() -> Void)? = nil
    var onImmersive: (() -> Void)? = nil
    var onShowSongWiki: (() -> Void)? = nil
}

/// UIKit 菜单打开期冻结与待更新状态门控（纯值状态机，支持单测）：
/// - 菜单关闭时：状态变化立即生效并返回待应用快照；
/// - 菜单打开时：绝不替换 `button.menu`，仅缓存最新 `pendingState` 并锁定打开时的 `openSongID`；
/// - 关闭动画结束后：统一释放冻结并应用挂起的最新状态。
struct PlayerMoreMenuGate: Equatable, Sendable {
    private(set) var isMenuOpen: Bool = false
    private(set) var appliedState: PlayerMoreOptionsState?
    private(set) var pendingState: PlayerMoreOptionsState?
    private(set) var openSongID: String?

    @discardableResult
    mutating func receive(_ state: PlayerMoreOptionsState) -> PlayerMoreOptionsState? {
        if isMenuOpen {
            pendingState = (state != appliedState) ? state : nil
            return nil
        }
        guard state != appliedState else { return nil }
        appliedState = state
        pendingState = nil
        return state
    }

    mutating func menuWillDisplay() {
        isMenuOpen = true
        openSongID = appliedState?.songID
    }

    mutating func menuDidEnd() -> PlayerMoreOptionsState? {
        isMenuOpen = false
        openSongID = nil
        guard let pending = pendingState else { return nil }
        pendingState = nil
        guard pending != appliedState else { return nil }
        appliedState = pending
        return pending
    }

    mutating func resetIfDetached() -> PlayerMoreOptionsState? {
        guard isMenuOpen else { return nil }
        return menuDidEnd()
    }
}

/// 原生 UIKit `UIMenu` 构建器：支持内联分组、副标题与勾选状态，完全兼容 iOS 17+ 与 iOS 26 Liquid Glass。
@MainActor
enum PlayerMoreMenuBuilder {
    static func buildMenu(state: PlayerMoreOptionsState, actions: PlayerMoreOptionsActions) -> UIMenu {
        var sections: [UIMenuElement] = []

        if state.hasSong {
            let songItems = buildSongItems(state: state, actions: actions)
            if !songItems.isEmpty {
                sections.append(UIMenu(title: "歌曲", options: .displayInline, children: songItems))
            }
        }

        let lyricItems = buildLyricItems(state: state, actions: actions)
        if !lyricItems.isEmpty {
            sections.append(UIMenu(title: "歌词", options: .displayInline, children: lyricItems))
        }

        let playbackItems = buildPlaybackAndPageItems(state: state, actions: actions)
        if !playbackItems.isEmpty {
            sections.append(UIMenu(title: "播放与页面", options: .displayInline, children: playbackItems))
        }

        return UIMenu(title: "", children: sections)
    }

    private static func buildSongItems(
        state: PlayerMoreOptionsState,
        actions: PlayerMoreOptionsActions
    ) -> [UIMenuElement] {
        var items: [UIMenuElement] = []

        if let onToggleFavorite = actions.onToggleFavorite {
            items.append(UIAction(
                title: state.isFavorite ? "取消收藏" : "收藏歌曲",
                image: UIImage(systemName: state.isFavorite ? "heart.fill" : "heart")
            ) { _ in
                onToggleFavorite()
            })
        }

        if let onToggleDislike = actions.onToggleDislike {
            items.append(UIAction(
                title: state.isDisliked ? "取消不喜欢" : "不喜欢",
                image: UIImage(systemName: state.isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
            ) { _ in
                onToggleDislike()
            })
        }

        if let onShowArtist = actions.onShowArtist {
            items.append(UIAction(
                title: "查看歌手",
                image: UIImage(systemName: "person")
            ) { _ in
                onShowArtist()
            })
        }

        if let onEditSong = actions.onEditSong {
            items.append(UIAction(
                title: "编辑歌曲信息",
                image: UIImage(systemName: "pencil")
            ) { _ in
                onEditSong()
            })
        }

        if let onAddToPlaylist = actions.onAddToPlaylist {
            items.append(UIAction(
                title: "加入到歌单…",
                image: UIImage(systemName: "text.badge.plus"),
                attributes: state.hasPlaylists ? [] : [.disabled]
            ) { _ in
                onAddToPlaylist()
            })
        }

        if let downloadedURL = state.downloadedURL, let onExportDownloaded = actions.onExportDownloaded {
            items.append(UIAction(
                title: "导出已下载音频文件",
                image: UIImage(systemName: "square.and.arrow.up")
            ) { _ in
                onExportDownloaded(downloadedURL)
            })
        }

        if let publicURL = state.publicURL {
            items.append(UIAction(
                title: "复制歌曲链接",
                image: UIImage(systemName: "link")
            ) { _ in
                UIPasteboard.general.string = publicURL.absoluteString
            })
        }

        let copyText = "\(state.displayTitle) - \(state.displayArtist)"
        items.append(UIAction(
            title: "复制歌曲信息",
            image: UIImage(systemName: "doc.on.doc")
        ) { _ in
            UIPasteboard.general.string = copyText
        })

        return items
    }

    private static func buildLyricItems(
        state: PlayerMoreOptionsState,
        actions: PlayerMoreOptionsActions
    ) -> [UIMenuElement] {
        var items: [UIMenuElement] = []

        if let onSelectDisplayMode = actions.onSelectDisplayMode {
            let modeChildren = LyricDisplayMode.allCases.map { mode in
                UIAction(
                    title: mode.displayName,
                    state: mode == state.lyricDisplayMode ? .on : .off
                ) { _ in
                    onSelectDisplayMode(mode)
                }
            }
            let displayMenu = UIMenu(
                title: "显示模式",
                image: UIImage(systemName: "character.bubble"),
                children: modeChildren
            )
            displayMenu.subtitle = state.lyricDisplayMode.displayName
            items.append(displayMenu)
        }

        if let onSelectLyricSource = actions.onSelectLyricSource {
            let status = state.lyricSourceStatus
            let sourceChildren = LyricSourcePreference.allCases.map { source -> UIAction in
                let title = source.isAvailable ? source.displayName : "\(source.displayName)（需镜像配置）"
                let action = UIAction(
                    title: title,
                    attributes: source.isAvailable ? [] : [.disabled],
                    state: source == status.preferredSource ? .on : .off
                ) { _ in
                    onSelectLyricSource(source)
                }
                action.subtitle = status.submenuItemSubtitle(for: source)
                return action
            }
            let sourceMenu = UIMenu(
                title: "切换歌词来源",
                image: UIImage(systemName: "text.magnifyingglass"),
                children: sourceChildren
            )
            sourceMenu.subtitle = status.menuSubtitle
            items.append(sourceMenu)
        }

        if let show = actions.onShowBiliSubtitles {
            items.append(UIAction(title: "CC 字幕", image: UIImage(systemName: "captions.bubble")) { _ in show() })
        }

        if let onShowLyricPreferences = actions.onShowLyricPreferences {
            items.append(UIAction(
                title: "调整歌词行为",
                image: UIImage(systemName: "textformat.size")
            ) { _ in
                onShowLyricPreferences()
            })
        }

        if let onStartSelectingLines = actions.onStartSelectingLines {
            items.append(UIAction(
                title: "选行复制 / 分享卡",
                image: UIImage(systemName: "checkmark.circle"),
                attributes: state.isShowingLyrics ? [] : [.disabled]
            ) { _ in
                onStartSelectingLines()
            })
        }

        if let onEditLyrics = actions.onEditLyrics {
            items.append(UIAction(
                title: "编辑与匹配歌词",
                image: UIImage(systemName: "square.and.pencil")
            ) { _ in
                onEditLyrics()
            })
        }

        return items
    }

    private static func buildPlaybackAndPageItems(
        state: PlayerMoreOptionsState,
        actions: PlayerMoreOptionsActions
    ) -> [UIMenuElement] {
        var items: [UIMenuElement] = []

        if let onSwitchSource = actions.onSwitchSource {
            items.append(UIAction(
                title: "切换音源",
                image: UIImage(systemName: "arrow.triangle.2.circlepath")
            ) { _ in
                onSwitchSource()
            })
        }

        if let onShowQuality = actions.onShowQuality {
            items.append(UIAction(
                title: "音质与规格",
                image: UIImage(systemName: "hifispeaker")
            ) { _ in
                onShowQuality()
            })
        }

        if let onShowArtwork = actions.onShowArtwork {
            items.append(UIAction(
                title: "查看封面原图",
                image: UIImage(systemName: "photo")
            ) { _ in
                onShowArtwork()
            })
        }

        if let onImmersive = actions.onImmersive {
            items.append(UIAction(
                title: "沉浸模式",
                image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"),
                attributes: state.isShowingLyrics && !state.landscapePlayer ? [.disabled] : []
            ) { _ in
                onImmersive()
            })
        }

        if let onShowSongWiki = actions.onShowSongWiki {
            items.append(UIAction(
                title: "歌曲百科",
                image: UIImage(systemName: "book.pages")
            ) { _ in
                onShowSongWiki()
            })
        }

        return items
    }
}

@MainActor
private final class PlayerMoreMenuButton: UIButton {
    var onMenuWillDisplay: (() -> Void)?
    var onMenuWillEnd: ((UIContextMenuInteractionAnimating?) -> Void)?
    var onDetachedFromWindow: (() -> Void)?

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionAnimating?
    ) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        onMenuWillDisplay?()
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionAnimating?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        onMenuWillEnd?(animator)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            onDetachedFromWindow?()
        }
    }
}

/// UIKit `UIButton(showsMenuAsPrimaryAction)` 桥接：彻底避免 SwiftUI `Menu` 在异步状态更新或切歌时重建跳回顶部。
@MainActor
private struct PlayerMoreOptionsUIKitBridge: UIViewRepresentable {
    let state: PlayerMoreOptionsState
    let actions: PlayerMoreOptionsActions

    @MainActor
    final class Coordinator {
        var gate = PlayerMoreMenuGate()
        var appliedActions = PlayerMoreOptionsActions()
        var pendingActions: PlayerMoreOptionsActions?
        weak var button: PlayerMoreMenuButton?

        func applyUpdate(state: PlayerMoreOptionsState, actions: PlayerMoreOptionsActions, to button: PlayerMoreMenuButton) {
            self.button = button
            button.accessibilityLabel = state.accessibilityLabel
            if gate.isMenuOpen {
                _ = gate.receive(state)
                pendingActions = actions
                return
            }
            if let nextState = gate.receive(state) {
                appliedActions = actions
                pendingActions = nil
                button.menu = PlayerMoreMenuBuilder.buildMenu(state: nextState, actions: actions)
            }
        }

        func handleMenuWillDisplay() {
            gate.menuWillDisplay()
        }

        func handleMenuWillEnd(animator: UIContextMenuInteractionAnimating?) {
            let finish: @MainActor () -> Void = { [weak self] in
                self?.flushAfterClose()
            }
            if let animator {
                animator.addCompletion {
                    Task { @MainActor in finish() }
                }
            } else {
                Task { @MainActor in finish() }
            }
        }

        func handleDetachedFromWindow() {
            guard gate.isMenuOpen else { return }
            let nextState = gate.resetIfDetached()
            applyPendingAfterClose(nextState: nextState)
        }

        private func flushAfterClose() {
            guard gate.isMenuOpen else { return }
            let nextState = gate.menuDidEnd()
            applyPendingAfterClose(nextState: nextState)
        }

        private func applyPendingAfterClose(nextState: PlayerMoreOptionsState?) {
            let queuedActions = pendingActions
            pendingActions = nil
            if let queuedActions {
                appliedActions = queuedActions
            }
            guard let button else { return }
            if let nextState {
                button.menu = PlayerMoreMenuBuilder.buildMenu(state: nextState, actions: appliedActions)
            } else if queuedActions != nil, let current = gate.appliedState {
                button.menu = PlayerMoreMenuBuilder.buildMenu(state: current, actions: appliedActions)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PlayerMoreMenuButton {
        let button = PlayerMoreMenuButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .white
        config.contentInsets = .zero
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        config.image = UIImage(systemName: "ellipsis", withConfiguration: symbolConfig)
        button.configuration = config
        button.tintColor = .white
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.accessibilityLabel = state.accessibilityLabel
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .vertical)

        let coordinator = context.coordinator
        button.onMenuWillDisplay = { [weak coordinator] in
            coordinator?.handleMenuWillDisplay()
        }
        button.onMenuWillEnd = { [weak coordinator] animator in
            coordinator?.handleMenuWillEnd(animator: animator)
        }
        button.onDetachedFromWindow = { [weak coordinator] in
            coordinator?.handleDetachedFromWindow()
        }

        coordinator.applyUpdate(state: state, actions: actions, to: button)
        return button
    }

    func updateUIView(_ uiView: PlayerMoreMenuButton, context: Context) {
        context.coordinator.applyUpdate(state: state, actions: actions, to: uiView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlayerMoreMenuButton, context: Context) -> CGSize? {
        CGSize(width: state.buttonSize, height: state.buttonSize)
    }
}

/// 播放器右上角「...」菜单叶视图：基于 UIKit `UIButton` + 预构建 `UIMenu`，
/// 菜单展开期间完全冻结，关闭动画完成后再同步待更新状态，防止菜单刷新回顶或切歌误操作。
@MainActor
struct PlayerMoreOptionsMenuLeaf: View, Equatable {
    let state: PlayerMoreOptionsState
    let actions: PlayerMoreOptionsActions

    nonisolated static func == (lhs: PlayerMoreOptionsMenuLeaf, rhs: PlayerMoreOptionsMenuLeaf) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        PlayerMoreOptionsUIKitBridge(state: state, actions: actions)
            .frame(width: state.buttonSize, height: state.buttonSize)
    }
}

/// 统一的 0.5 秒歌词偏移控制组件（显式按钮组替代易受样式影响的 Stepper，
/// 浅色/深色均清晰可读，正值=歌词延迟，负值=歌词提前）。
@MainActor
struct LyricOffsetControlView: View {
    @EnvironmentObject private var player: AudioPlayerManager

    private var canDecrease: Bool {
        player.lyricOffsetSteps > AudioPlayerManager.lyricOffsetStepRange.lowerBound
    }

    private var canIncrease: Bool {
        player.lyricOffsetSteps < AudioPlayerManager.lyricOffsetStepRange.upperBound
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("歌词延迟")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(String(format: "%+.1f 秒", player.lyricOffset))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                if player.lyricOffsetSteps != 0 {
                    Button("重置") {
                        EchoHaptics.impact(.light)
                        player.setLyricOffset(0)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(EchoGlassActionButtonStyle())
                }
            }

            EchoGlassContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        EchoHaptics.impact(.light)
                        player.adjustLyricOffset(bySteps: -AudioPlayerManager.lyricOffsetHalfSecondSteps)
                    } label: {
                        Label("-0.5 秒", systemImage: "minus")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(EchoGlassActionButtonStyle())
                    .disabled(!canDecrease)
                    .accessibilityLabel("歌词提前 0.5 秒")

                    Button {
                        EchoHaptics.impact(.light)
                        player.adjustLyricOffset(bySteps: AudioPlayerManager.lyricOffsetHalfSecondSteps)
                    } label: {
                        Label("+0.5 秒", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(EchoGlassActionButtonStyle())
                    .disabled(!canIncrease)
                    .accessibilityLabel("歌词延后 0.5 秒")
                }
            }

            Text(player.lyricSourceStatus.detailLineText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)

            if let sourceKey = player.lyricSourceKey, abs(player.lyricDefaultOffset) > 0.001 {
                Text(String(
                    format: "来源默认（%@）%+.1f 秒 · 单曲微调 %+.1f 秒",
                    sourceKey.displayName,
                    player.lyricDefaultOffset,
                    Double(player.lyricOffsetSteps) / 10.0
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }
}

extension Binding where Value == Double {
    /// 旧版写入的较小字号只在读取时钳制，避免滑块显示与实际字形不符。
    func lyricSize(in range: ClosedRange<Double>) -> Binding<Double> {
        Binding(get: { LyricsTypography.clamp(wrappedValue, range) },
                set: { wrappedValue = LyricsTypography.clamp($0, range) })
    }
}

@MainActor
struct LyricQuickPreferencesDock: View {
    typealias Page = LyricQuickPreferencesLayout.Page
    let close: () -> Void
    @EnvironmentObject private var player: AudioPlayerManager
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var primary = 24.0
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var secondary = 15.0
    @State private var page = LyricQuickPreferencesLayout.initialPage
    @ScaledMetric private var scaledHeight: CGFloat = 162

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Picker("歌词偏好", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭歌词偏好")
            }
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .frame(height: LyricQuickPreferencesLayout.height(scaledHeight))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .playerDarkLiquidGlass(cornerRadius: 24)
        .accessibilityAction(.escape, close)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .delay:
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    step(-1)
                    Button {
                        EchoHaptics.impact(.light)
                        player.setLyricOffset(0)
                    } label: {
                        VStack(spacing: 0) {
                            Text(String(format: "%+.1f s", player.lyricOffset)).monospacedDigit()
                            Text("点按重置").font(.caption2)
                        }.frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityHint("正值延后显示，负值提前显示")
                    step(1)
                }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.65).buttonStyle(.plain)
                Text(player.lyricSourceStatus.detailLineText)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                if let source = player.lyricSourceKey, abs(player.lyricDefaultOffset) > 0.001 {
                    Text(String(format: "%@默认 %+.1f 秒 · 单曲微调 %+.1f 秒", source.displayName,
                                player.lyricDefaultOffset, Double(player.lyricOffsetSteps) / 10))
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        case .size:
            VStack(spacing: 4) {
                slider("原文", $primary, LyricsTypography.primaryRange)
                slider("翻译 / 音译", $secondary, LyricsTypography.secondaryRange)
            }
        case .alignment:
            if player.currentSong != nil { NlaSongActions(nla: player.nla, quick: true) }
            else { Text("请先选择歌曲") }
        }
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        let bounded = value.lyricSize(in: range)
        return HStack {
            Text(label).font(.caption)
            Slider(value: bounded, in: range, step: 1).accessibilityLabel(label)
            Text("\(Int(bounded.wrappedValue)) pt").font(.caption).monospacedDigit()
        }.frame(minHeight: 40)
    }

    private func step(_ direction: Int) -> some View {
        let bounds = AudioPlayerManager.lyricOffsetStepRange
        return Button {
            EchoHaptics.impact(.light)
            player.adjustLyricOffset(bySteps: direction * AudioPlayerManager.lyricOffsetHalfSecondSteps)
        } label: {
            Text(direction < 0 ? "−0.5 s" : "+0.5 s")
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.white.opacity(0.12), in: Capsule())
        }
        .disabled(direction < 0 ? player.lyricOffsetSteps <= bounds.lowerBound : player.lyricOffsetSteps >= bounds.upperBound)
        .accessibilityLabel(direction < 0 ? "歌词提前半秒" : "歌词延后半秒")
    }
}
