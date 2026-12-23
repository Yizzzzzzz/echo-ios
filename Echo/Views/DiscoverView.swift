import SwiftUI

/// Simplified third tab mirroring Android's Home/Time ("时光") page.
@MainActor
struct DiscoverView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "早安"
        case 12..<18: return "午安"
        default: return "晚安"
        }
    }

    private var dateSubtitle: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: Date())
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heroCard

                    if !library.favorites.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("心动回放")
                                .font(.headline)

                            ForEach(library.favorites.prefix(5)) { song in
                                SongRowView(
                                    song: song,
                                    isCurrent: player.currentSong?.id == song.id
                                ) {
                                    player.play(song: song, in: library.favorites)
                                }
                            }
                        }
                    }

                    if !library.recentlyPlayed.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("继续收听")
                                .font(.headline)

                            ForEach(library.recentlyPlayed.prefix(5)) { song in
                                SongRowView(
                                    song: song,
                                    isCurrent: player.currentSong?.id == song.id
                                ) {
                                    player.play(song: song, in: library.recentlyPlayed)
                                }
                            }
                        }
                    }

                    if library.favorites.isEmpty && library.recentlyPlayed.isEmpty {
                        ContentUnavailableView(
                            "开启你的音乐时光",
                            systemImage: "sparkles",
                            description: Text("在搜索页播放或收藏歌曲后，这里会为你记录每日回响。")
                        )
                        .padding(.top, 24)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
            .navigationTitle("时光")
        }
    }

    private var heroCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(greeting)
                    .font(.title2.bold())
                Text(dateSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                if let first = library.favorites.first ?? library.recentlyPlayed.first {
                    let pool = !library.favorites.isEmpty ? library.favorites : library.recentlyPlayed
                    player.play(song: first, in: pool)
                }
            } label: {
                Label("随心听", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(theme.current.accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(library.favorites.isEmpty && library.recentlyPlayed.isEmpty)
        }
        .padding(16)
        .echoGlass(cornerRadius: 20)
    }
}
