import SwiftUI
import UIKit

/// 播放器更多菜单的纯值输入，用于 Equatable 比较，避免播放态高频发布导致打开中的菜单闪烁。
struct PlayerMoreOptionsState: Equatable {
    let song: Song?
    let isFavorite: Bool
    let isDisliked: Bool
    let hasPlaylists: Bool
    let downloadedURL: URL?
    let displayTitle: String
    let displayArtist: String
    let shareText: String
    let publicURL: URL?
    let isShowingLyrics: Bool
    let hasLyrics: Bool
    let lyricDisplayMode: LyricDisplayMode
    let lyricSourceLabel: String
    let qualityLabel: String
    let buttonSize: CGFloat
    let accessibilityLabel: String
}

/// 播放器更多菜单的回调集合（不参与 Equatable 比较）。
struct PlayerMoreOptionsActions {
    var onToggleFavorite: (() -> Void)? = nil
    var onToggleDislike: (() -> Void)? = nil
    var onShowArtist: (() -> Void)? = nil
    var onEditSong: (() -> Void)? = nil
    var onAddToPlaylist: (() -> Void)? = nil
    var onDownload: (() -> Void)? = nil
    var onToggleLyrics: (() -> Void)? = nil
    var onSelectDisplayMode: ((LyricDisplayMode) -> Void)? = nil
    var onSelectLyricSource: ((LyricSourcePreference) -> Void)? = nil
    var onShowLyricPreferences: (() -> Void)? = nil
    var onStartSelectingLines: (() -> Void)? = nil
    var onEditLyrics: (() -> Void)? = nil
    var onSwitchSource: (() -> Void)? = nil
    var onShowQuality: (() -> Void)? = nil
    var onShowArtwork: (() -> Void)? = nil
    var onImmersive: (() -> Void)? = nil
    var onShowQueue: (() -> Void)? = nil
    var onShowSongWiki: (() -> Void)? = nil
    var onShowTogether: (() -> Void)? = nil
    var onDismissPlayer: (() -> Void)? = nil
}

/// 播放器右上角「...」菜单叶视图：仅观察 DownloadStore 解析本地下载文件 URL，
/// 不订阅 player/library/theme，再将稳定值传给 Equatable 菜单内容。
@MainActor
struct PlayerMoreOptionsMenuLeaf: View {
    let state: PlayerMoreOptionsState
    let actions: PlayerMoreOptionsActions

    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        let downloadedURL = state.song.flatMap { downloads.localFileURL(for: $0.id) }
        let resolvedState = PlayerMoreOptionsState(
            song: state.song,
            isFavorite: state.isFavorite,
            isDisliked: state.isDisliked,
            hasPlaylists: state.hasPlaylists,
            downloadedURL: downloadedURL,
            displayTitle: state.displayTitle,
            displayArtist: state.displayArtist,
            shareText: state.shareText,
            publicURL: state.publicURL,
            isShowingLyrics: state.isShowingLyrics,
            hasLyrics: state.hasLyrics,
            lyricDisplayMode: state.lyricDisplayMode,
            lyricSourceLabel: state.lyricSourceLabel,
            qualityLabel: state.qualityLabel,
            buttonSize: state.buttonSize,
            accessibilityLabel: state.accessibilityLabel
        )
        var resolvedActions = actions
        if let song = state.song, resolvedActions.onDownload == nil {
            resolvedActions.onDownload = { downloads.enqueue(song) }
        }
        return PlayerMoreOptionsMenuContent(state: resolvedState, actions: resolvedActions)
            .equatable()
    }
}

/// 封面态与歌词态共用的统一更多菜单（Equatable 叶子，内部无 ObservableObject 订阅）。
@MainActor
struct PlayerMoreOptionsMenuContent: View, Equatable {
    let state: PlayerMoreOptionsState
    let actions: PlayerMoreOptionsActions

    static func == (lhs: PlayerMoreOptionsMenuContent, rhs: PlayerMoreOptionsMenuContent) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        Menu {
            if state.song != nil {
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
                    Label("插入到歌单…", systemImage: "text.badge.plus")
                }
                .disabled(!state.hasPlaylists)
            }
            if let downloadedURL = state.downloadedURL {
                ShareLink(item: downloadedURL) {
                    Label("导出已下载音频文件", systemImage: "square.and.arrow.up")
                }
            } else if let onDownload = actions.onDownload {
                Button(action: onDownload) {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                }
            }
            ShareLink(item: state.shareText) {
                Label("分享歌曲", systemImage: "square.and.arrow.up")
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
            if let onToggleLyrics = actions.onToggleLyrics {
                Button(action: onToggleLyrics) {
                    Label(
                        state.isShowingLyrics ? "返回封面" : "查看歌词",
                        systemImage: state.isShowingLyrics ? "chevron.left" : "quote.bubble"
                    )
                }
            }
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
                    Label("切换歌词来源（\(state.lyricSourceLabel)）", systemImage: "text.magnifyingglass")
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
                .disabled(!state.isShowingLyrics || !state.hasLyrics)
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
                    Label("音质与规格（\(state.qualityLabel)）", systemImage: "hifispeaker")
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
            if let onShowQueue = actions.onShowQueue {
                Button(action: onShowQueue) {
                    Label("播放队列", systemImage: "music.note.list")
                }
            }
            if let onShowSongWiki = actions.onShowSongWiki {
                Button(action: onShowSongWiki) {
                    Label("歌曲百科", systemImage: "book.pages")
                }
            }
            if let onShowTogether = actions.onShowTogether {
                Button(action: onShowTogether) {
                    Label("一起听", systemImage: "person.2")
                }
            }
            if let onDismissPlayer = actions.onDismissPlayer {
                Button(action: onDismissPlayer) {
                    Label("收起播放器", systemImage: "chevron.down")
                }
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

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词偏移")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(String(format: "%+.1f 秒", player.lyricOffset))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if player.lyricOffsetSteps != 0 {
                        Button("重置") {
                            player.setLyricOffset(0)
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                Stepper(
                    "微调 0.5 秒",
                    value: Binding(
                        get: { player.lyricOffsetSteps },
                        set: { player.setLyricOffset($0) }
                    ),
                    in: -600...600,
                    step: 5
                )
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(width: 280)
    }
}
