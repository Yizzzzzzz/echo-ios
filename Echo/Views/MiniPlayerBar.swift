import SwiftUI

@MainActor
struct MiniPlayerBar: View {
    let onExpand: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        if let song = player.currentSong {
            EchoGlassContainer {
                HStack(spacing: 12) {
                    Button(action: onExpand) {
                        HStack(spacing: 12) {
                            SongArtworkView(url: song.coverURL, size: 42, cornerRadius: 8)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(song.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if player.isLoading {
                        ProgressView().controlSize(.small)
                    }
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying || player.isLoading ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .foregroundStyle(theme.current.accentColor)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .echoGlassCapsule()
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            }
            .padding(.horizontal, 14)
        }
    }
}
