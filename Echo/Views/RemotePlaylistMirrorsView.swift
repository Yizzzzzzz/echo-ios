import SwiftUI

/// 030 远程歌单本地镜像列表与只读详情页
@MainActor
struct RemotePlaylistMirrorsView: View {
    @ObservedObject private var store = RemotePlaylistMirrorStore.shared
    @State private var selectedPlatform: Platform?

    private var availablePlatforms: [Platform] {
        let present = Set(store.mirrors.map(\.platform))
        return Platform.allCases.filter { present.contains($0) }
    }

    private var filteredMirrors: [RemotePlaylistMirror] {
        store.mirrors(for: selectedPlatform)
    }

    var body: some View {
        List {
            if !availablePlatforms.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterChip(title: "全部", active: selectedPlatform == nil) {
                                selectedPlatform = nil
                            }
                            ForEach(availablePlatforms) { platform in
                                filterChip(title: platform.displayName, active: selectedPlatform == platform) {
                                    selectedPlatform = platform
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            if filteredMirrors.isEmpty {
                ContentUnavailableView(
                    "暂无远程歌单镜像",
                    systemImage: "square.stack.3d.down.right",
                    description: Text("可在首页推荐歌单或榜单详情页点击「保存为本地镜像」，将当前歌曲列表离线快照保存到本地。")
                )
            } else {
                Section("本地镜像 (\(filteredMirrors.count))") {
                    ForEach(filteredMirrors) { mirror in
                        NavigationLink {
                            RemotePlaylistMirrorDetailView(mirror: mirror)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(url: mirror.coverURL, size: 48, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mirror.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(mirror.platform.displayName) · \(mirror.songs.count) 首 · \(mirror.snapshotAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                store.deleteMirror(id: mirror.id)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("远程歌单镜像")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(active ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                .foregroundStyle(active ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

@MainActor
struct RemotePlaylistMirrorDetailView: View {
    let mirror: RemotePlaylistMirror
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    SongArtworkView(url: mirror.coverURL, size: 68, cornerRadius: 12)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(mirror.name)
                            .font(.headline)
                        Text("来源：\(mirror.platform.displayName) · \(mirror.songs.count) 首歌曲")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("快照时间：\(mirror.snapshotAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 4)

                if let first = mirror.songs.first {
                    Button {
                        playSelection(player, song: first, in: mirror.songs)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                    }
                }
            }

            Section("歌曲列表（只读镜像）") {
                ForEach(mirror.songs) { song in
                    SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                        playSelection(player, song: song, in: mirror.songs)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(mirror.name)
        .playlistActions(mirror.name, source: "\(mirror.platform.rawValue):\(mirror.sourceId)") {
            mirror.songs
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !mirror.songs.isEmpty {
                Button("批量下载") {
                    downloads.enqueueBatch(mirror.songs)
                }
            }
        }
    }
}
