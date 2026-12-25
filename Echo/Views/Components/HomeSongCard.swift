import SwiftUI

enum HomeSongCardLayout {
    static let songsPerCard = 3
    static let horizontalMargin: CGFloat = 16
    static let cardSpacing: CGFloat = 12
    static let rowSpacing: CGFloat = 10
    static let cardPadding: CGFloat = 12
    static let cardCornerRadius: CGFloat = 14

    struct Page: Identifiable, Equatable {
        let id: Int
        let songs: [Song]
        let placeholderCount: Int
    }

    /// 将歌曲按每组 3 首分页；多组且末组不足 3 首时补齐占位槽位数以保持卡片等高。
    static func pages(from songs: [Song], perCard: Int = songsPerCard) -> [Page] {
        guard !songs.isEmpty, perCard > 0 else { return [] }
        let targetSlots = min(perCard, songs.count)
        return stride(from: 0, to: songs.count, by: perCard).enumerated().map { pageIndex, start in
            let end = min(start + perCard, songs.count)
            let slice = Array(songs[start..<end])
            return Page(
                id: pageIndex,
                songs: slice,
                placeholderCount: max(0, targetSlots - slice.count)
            )
        }
    }
}

/// 首页 3 首一组横向歌曲卡片组件：统一 16pt 水平内容边距、容器等宽与 viewAligned 吸附，末组自动补齐等高。
@MainActor
struct HomeSongCardStrip: View {
    let songs: [Song]
    let currentSongId: String?
    let coverActive: Bool
    let actionsForSong: (Song) -> SongRowActions
    let onSelectSong: (Song) -> Void

    var body: some View {
        let pages = HomeSongCardLayout.pages(from: songs)
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: HomeSongCardLayout.cardSpacing) {
                ForEach(pages) { page in
                    HomeSongCard(
                        songs: page.songs,
                        placeholderCount: page.placeholderCount,
                        currentSongId: currentSongId,
                        coverActive: coverActive,
                        actionsForSong: actionsForSong,
                        onSelectSong: onSelectSong
                    )
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, HomeSongCardLayout.horizontalMargin, for: .scrollContent)
        .contentMargins(.vertical, 0, for: .scrollContent)
    }
}

@MainActor
struct HomeSongCard: View {
    let songs: [Song]
    let placeholderCount: Int
    let currentSongId: String?
    let coverActive: Bool
    let actionsForSong: (Song) -> SongRowActions
    let onSelectSong: (Song) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HomeSongCardLayout.rowSpacing) {
            ForEach(songs) { song in
                SongRowView(
                    song: song,
                    isCurrent: currentSongId == song.id,
                    actions: actionsForSong(song)
                ) {
                    onSelectSong(song)
                }
            }
            ForEach(0..<placeholderCount, id: \.self) { _ in
                HomeSongRowPlaceholder()
            }
        }
        .padding(HomeSongCardLayout.cardPadding)
        .echoCardSurface(
            cornerRadius: HomeSongCardLayout.cardCornerRadius,
            coverActive: coverActive
        )
    }
}

/// 与 SongRowView 同高、无副作用的隐藏占位行，随列表密度与动态字体同步缩放。
@MainActor
private struct HomeSongRowPlaceholder: View {
    @AppStorage(EchoAppStorageKeys.listDensity) private var listDensityRaw = EchoListDensity.comfortable.rawValue

    private var density: EchoListDensity {
        EchoListDensity(rawValue: listDensityRaw) ?? .comfortable
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: density.rowSpacing) {
                Color.clear
                    .frame(width: density.artworkSize, height: density.artworkSize)
                VStack(alignment: .leading, spacing: density == .compact ? 1 : 3) {
                    Text(" ")
                        .font(density == .compact ? .subheadline.weight(.medium) : .body.weight(.medium))
                    Text(" ")
                        .font(.caption)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, density.verticalPadding)
            Color.clear
                .frame(width: 32, height: density == .compact ? 34 : 40)
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
