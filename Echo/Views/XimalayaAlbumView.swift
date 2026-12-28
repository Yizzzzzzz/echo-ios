import SwiftUI

/// 喜马拉雅专辑曲目页：以搜索到的声音为种子拉取同专辑曲目，
/// 并展示该声音详情简介。接口暂无续页参数，hasMore 时仅展示首批并明示。
@MainActor
struct XimalayaAlbumView: View {
    let seed: Song

    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.playSelection) private var playSelection
    @Environment(\.dismiss) private var dismiss

    @State private var tracks: [Song] = []
    @State private var hasMore = false
    @State private var intro: String?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if let intro, !intro.isEmpty {
                    Section("声音简介") {
                        Text(intro)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载专辑曲目…")
                                .foregroundStyle(.secondary)
                        }
                    } else if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    } else if tracks.isEmpty {
                        Text("暂无专辑曲目")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(tracks) { song in
                            SongRowView(
                                song: song,
                                isCurrent: player.currentSong?.id == song.id,
                                actions: SongRowActions.playback(song, player: player, selection: playSelection)
                            ) {
                                playSelection(player, song: song, in: tracks)
                            }
                        }
                        if hasMore {
                            Text("接口暂不支持续页，仅显示首批曲目")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(seed.album.map { "专辑「\($0)」曲目" } ?? "专辑曲目")
                }
            }
            .navigationTitle("喜马拉雅专辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        let client = XimalayaClient()
        do {
            async let pageTask = client.albumTracks(seedTrackId: seed.platformId, cookie: cookie)
            async let infoTask = client.trackInfo(trackId: seed.platformId, cookie: cookie)
            let page = try await pageTask
            var seen = Set<String>()
            tracks = page.tracks.filter { seen.insert($0.id).inserted }
            hasMore = page.hasMore
            if let info = try? await infoTask {
                intro = info.richIntro ?? info.albumDescription
            }
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
        isLoading = false
    }
}
