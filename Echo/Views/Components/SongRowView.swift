import SwiftUI

@MainActor
struct SongRowView: View {
    let song: Song
    let isCurrent: Bool
    let onTap: () -> Void

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    SongArtworkView(url: song.coverURL, size: 48, cornerRadius: 8)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? theme.current.accentColor : .primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text(song.platform.displayName)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(theme.current.secondaryTint, in: Capsule())
                                .foregroundStyle(theme.current.accentColor)

                            Text(song.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }

            Menu {
                Button {
                    library.toggleFavorite(song)
                } label: {
                    Label(
                        library.isFavorite(song) ? "取消喜欢" : "我喜欢",
                        systemImage: library.isFavorite(song) ? "heart.slash" : "heart"
                    )
                }

                if !library.playlists.isEmpty {
                    Menu("添加到歌单") {
                        ForEach(library.playlists) { playlist in
                            Button(playlist.name) {
                                library.addSong(song, to: playlist.id)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }
}
