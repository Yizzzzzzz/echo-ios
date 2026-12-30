import SwiftUI

@MainActor
struct MiniPlayerBar: View {
    var coverOpacity: Double = 1
    var isAnchorActive: Bool = true
    var inBottomAccessory: Bool = false
    let onExpand: () -> Void
    @Environment(\.compactSidebar) private var compactSidebar
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        if let song = player.currentSong {
            let display = library.displaySong(song)
            let isFav = library.isFavorite(song)
            let subtitleText = display.artist.isEmpty ? display.title : "\(display.artist) - \(display.title)"
            let iconSize: CGFloat = inBottomAccessory ? 16 : 18
            let buttonSize: CGFloat = inBottomAccessory ? 34 : (compactSidebar ? 44 : 40)

            let content = HStack(spacing: inBottomAccessory ? 6 : 8) {
                Button(action: onExpand) {
                    HStack(spacing: inBottomAccessory ? 10 : 12) {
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
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(isFav ? .red : .primary)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Circle())
                }
                .accessibilityLabel(isFav ? "取消喜欢" : "喜欢")

                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying || player.isLoading ? "pause.fill" : "play.fill")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(theme.coverPalette != nil ? theme.accentColor : .primary)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Circle())
                }
                .accessibilityLabel(player.isPlaying || player.isLoading ? "暂停" : "播放")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, inBottomAccessory ? 10 : 8)
            .frame(height: inBottomAccessory ? 48 : (compactSidebar ? 52 : 60))
            .highPriorityGesture(DragGesture(minimumDistance: 20).onEnded { value in
                let offset = value.translation
                if abs(offset.width) > abs(offset.height) {
                    if offset.width < -72 { player.next() }
                    if offset.width > 72 { player.previous() }
                } else if offset.height < -40 {
                    onExpand()
                }
            })

            if inBottomAccessory {
                content
            } else {
                content
                    .echoGlassCapsule()
                    .shadow(color: Color.black.opacity(0.1), radius: 10, x: 0, y: 3)
                    .padding(.horizontal, compactSidebar ? 8 : 16)
            }
        }
    }

    @ViewBuilder
    private func artworkView(url: URL?) -> some View {
        let size: CGFloat = inBottomAccessory ? 36 : 44
        let cornerRadius: CGFloat = inBottomAccessory ? 8 : 10
        SongArtworkView(url: url, size: size, cornerRadius: cornerRadius)
            .opacity(coverOpacity)
            .transaction { $0.animation = nil }
            .heroAnchor(.mini, cornerRadius: cornerRadius, active: isAnchorActive)
    }
}
