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

/// 播放器更多菜单的稳定纯值输入（去掉歌词加载态/来源文案/音质文案/DownloadStore 订阅等易变字段），
/// 避免异步歌词、音质、音源或下载状态变化触发 Menu 重建与回顶。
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
    let lyricDisplayMode: LyricDisplayMode
    let buttonSize: CGFloat
    let accessibilityLabel: String

    var hasSong: Bool { songID != nil }
}

/// 播放器更多菜单的回调集合（不参与 Equatable 比较；已清理查看歌词/分享歌曲/播放队列/一起听/收起播放器/下载死回调）。
struct PlayerMoreOptionsActions {
    var onToggleFavorite: (() -> Void)? = nil
    var onToggleDislike: (() -> Void)? = nil
    var onShowArtist: (() -> Void)? = nil
    var onEditSong: (() -> Void)? = nil
    var onAddToPlaylist: (() -> Void)? = nil
    var onExportDownloaded: ((URL) -> Void)? = nil
    var onSelectDisplayMode: ((LyricDisplayMode) -> Void)? = nil
    var onSelectLyricSource: ((LyricSourcePreference) -> Void)? = nil
    var onShowLyricPreferences: (() -> Void)? = nil
    var onStartSelectingLines: (() -> Void)? = nil
    var onEditLyrics: (() -> Void)? = nil
    var onSwitchSource: (() -> Void)? = nil
    var onShowQuality: (() -> Void)? = nil
    var onShowArtwork: (() -> Void)? = nil
    var onImmersive: (() -> Void)? = nil
    var onShowSongWiki: (() -> Void)? = nil
}

/// 播放器右上角「...」菜单叶视图：不订阅 DownloadStore/AudioPlayerManager/LibraryStore，
/// 仅在稳定快照变化时才重绘 Menu，防止菜单刷新回顶。
@MainActor
struct PlayerMoreOptionsMenuLeaf: View, Equatable {
    let state: PlayerMoreOptionsState
    let actions: PlayerMoreOptionsActions

    nonisolated static func == (lhs: PlayerMoreOptionsMenuLeaf, rhs: PlayerMoreOptionsMenuLeaf) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        Menu {
            if state.hasSong {
                songSection
            }
            lyricsSection
            playbackAndPageSection
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: state.buttonSize, height: state.buttonSize)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(state.accessibilityLabel)
    }

    @ViewBuilder
    private var songSection: some View {
        Section("歌曲") {
            if let onToggleFavorite = actions.onToggleFavorite {
                Button(action: onToggleFavorite) {
                    Label(
                        state.isFavorite ? "取消收藏" : "收藏歌曲",
                        systemImage: state.isFavorite ? "heart.fill" : "heart"
                    )
                }
            }
            if let onToggleDislike = actions.onToggleDislike {
                Button(action: onToggleDislike) {
                    Label(
                        state.isDisliked ? "取消不喜欢" : "不喜欢",
                        systemImage: state.isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                    )
                }
            }
            if let onShowArtist = actions.onShowArtist {
                Button(action: onShowArtist) {
                    Label("查看歌手", systemImage: "person")
                }
            }
            if let onEditSong = actions.onEditSong {
                Button(action: onEditSong) {
                    Label("编辑歌曲信息", systemImage: "pencil")
                }
            }
            if let onAddToPlaylist = actions.onAddToPlaylist {
                Button(action: onAddToPlaylist) {
                    Label("加入到歌单…", systemImage: "text.badge.plus")
                }
                .disabled(!state.hasPlaylists)
            }
            if let downloadedURL = state.downloadedURL, let onExportDownloaded = actions.onExportDownloaded {
                Button {
                    onExportDownloaded(downloadedURL)
                } label: {
                    Label("导出已下载音频文件", systemImage: "square.and.arrow.up")
                }
            }
            if let publicURL = state.publicURL {
                Button {
                    UIPasteboard.general.string = publicURL.absoluteString
                } label: {
                    Label("复制歌曲链接", systemImage: "link")
                }
            }
            Button {
                UIPasteboard.general.string = "\(state.displayTitle) - \(state.displayArtist)"
            } label: {
                Label("复制歌曲信息", systemImage: "doc.on.doc")
            }
        }
    }

    @ViewBuilder
    private var lyricsSection: some View {
        Section("歌词") {
            if let onSelectDisplayMode = actions.onSelectDisplayMode {
                Menu {
                    ForEach(LyricDisplayMode.allCases) { mode in
                        Button {
                            onSelectDisplayMode(mode)
                        } label: {
                            if mode == state.lyricDisplayMode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                    }
                } label: {
                    Label("显示模式（\(state.lyricDisplayMode.displayName)）", systemImage: "character.bubble")
                }
            }
            if let onSelectLyricSource = actions.onSelectLyricSource {
                Menu {
                    ForEach(LyricSourcePreference.allCases) { source in
                        Button {
                            onSelectLyricSource(source)
                        } label: {
                            Text(source.isAvailable ? source.displayName : "\(source.displayName)（需镜像配置）")
                        }
                        .disabled(!source.isAvailable)
                    }
                } label: {
                    Label("切换歌词来源", systemImage: "text.magnifyingglass")
                }
            }
            if let onShowLyricPreferences = actions.onShowLyricPreferences {
                Button(action: onShowLyricPreferences) {
                    Label("字号与歌词偏移", systemImage: "textformat.size")
                }
            }
            if let onStartSelectingLines = actions.onStartSelectingLines {
                Button(action: onStartSelectingLines) {
                    Label("选行复制 / 分享卡", systemImage: "checkmark.circle")
                }
                .disabled(!state.isShowingLyrics)
            }
            if let onEditLyrics = actions.onEditLyrics {
                Button(action: onEditLyrics) {
                    Label("编辑与匹配歌词", systemImage: "square.and.pencil")
                }
            }
        }
    }

    @ViewBuilder
    private var playbackAndPageSection: some View {
        Section("播放与页面") {
            if let onSwitchSource = actions.onSwitchSource {
                Button(action: onSwitchSource) {
                    Label("切换音源", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            if let onShowQuality = actions.onShowQuality {
                Button(action: onShowQuality) {
                    Label("音质与规格", systemImage: "hifispeaker")
                }
            }
            if let onShowArtwork = actions.onShowArtwork {
                Button(action: onShowArtwork) {
                    Label("查看封面原图", systemImage: "photo")
                }
            }
            if let onImmersive = actions.onImmersive {
                Button(action: onImmersive) {
                    Label("沉浸模式", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .disabled(state.isShowingLyrics)
            }
            if let onShowSongWiki = actions.onShowSongWiki {
                Button(action: onShowSongWiki) {
                    Label("歌曲百科", systemImage: "book.pages")
                }
            }
        }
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
                    .foregroundStyle(.tint)
                    .buttonStyle(.plain)
                }
            }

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
                        .padding(.vertical, 8)
                        .background(EchoSurfaceTokens.level2, in: Capsule(style: .continuous))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canDecrease)
                .opacity(canDecrease ? 1 : 0.4)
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
                        .padding(.vertical, 8)
                        .background(EchoSurfaceTokens.level2, in: Capsule(style: .continuous))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canIncrease)
                .opacity(canIncrease ? 1 : 0.4)
                .accessibilityLabel("歌词延后 0.5 秒")
            }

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

/// 字号与歌词偏移快捷弹窗（封面态与歌词态共用）。
@MainActor
struct LyricQuickPreferencesPopover: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @AppStorage(EchoPlayerStorageKeys.pageLyricFontSize) private var pageFontSize: Double = 24
    @AppStorage(EchoPlayerStorageKeys.translationFontSize) private var translationFontSize: Double = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("歌词字号")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(pageFontSize)) pt")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $pageFontSize, in: 16...34, step: 1)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("翻译 / 音译字号")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(translationFontSize)) pt")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $translationFontSize, in: 11...22, step: 1)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                LyricOffsetControlView()
                Text("正值延后显示，负值提前显示（每次 ±0.5 秒）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 292)
        .echoPresentedSemanticReset()
    }
}
