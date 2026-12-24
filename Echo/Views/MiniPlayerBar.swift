import SwiftUI

@MainActor
struct MiniPlayerBar: View {
    var coverNamespace: Namespace.ID? = nil
    var isExpanded: Bool = false
    let onExpand: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        if let song = player.currentSong {
            let display = library.displaySong(song)
            let isFav = library.isFavorite(song)
            let subtitleText = display.artist.isEmpty ? display.title : "\(display.artist) - \(display.title)"

            HStack(spacing: 8) {
                Button(action: onExpand) {
                    HStack(spacing: 12) {
                        artworkView(url: display.coverURL)
                        Text(subtitleText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("展开播放器，正在播放 \(subtitleText)")

                Button {
                    library.toggleFavorite(song)
                } label: {
                    Image(systemName: isFav ? "heart.fill" : "heart")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isFav ? .red : .primary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .accessibilityLabel(isFav ? "取消喜欢" : "喜欢")

                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying || player.isLoading ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.coverPalette != nil ? theme.accentColor : .primary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .accessibilityLabel(player.isPlaying || player.isLoading ? "暂停" : "播放")
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .frame(height: 60)
            .echoGlassCapsule()
            .shadow(color: Color.black.opacity(0.1), radius: 10, x: 0, y: 3)
            .highPriorityGesture(DragGesture(minimumDistance: 20).onEnded { value in
                let offset = value.translation
                if abs(offset.width) > abs(offset.height) {
                    if offset.width < -72 { player.next() }
                    if offset.width > 72 { player.previous() }
                } else if offset.height < -40 {
                    onExpand()
                }
            })
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func artworkView(url: URL?) -> some View {
        if let ns = coverNamespace, !isExpanded {
            SongArtworkView(url: url, size: 44, cornerRadius: 10)
                .matchedGeometryEffect(id: "sharedPlayerCover", in: ns)
        } else {
            SongArtworkView(url: url, size: 44, cornerRadius: 10)
        }
    }
}
