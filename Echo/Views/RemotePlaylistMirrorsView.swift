import SwiftUI

/// 030 远程歌单本地镜像列表与只读详情页
@MainActor
struct RemotePlaylistMirrorsView: View {
    private struct MirrorDeleteTarget: Equatable {
        let id: UUID
        let name: String
        let songCount: Int
    }

    @ObservedObject private var store = RemotePlaylistMirrorStore.shared
    @State private var selectedPlatform: Platform?
    @State private var deleteConfirmation = DestructiveConfirmationState<MirrorDeleteTarget>()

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
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) {
                                deleteConfirmation.request(
                                    MirrorDeleteTarget(id: mirror.id, name: mirror.name, songCount: mirror.songs.count)
                                )
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("远程歌单镜像")
        .navigationBarTitleDisplayMode(.inline)
        .echoDestructiveConfirmation($deleteConfirmation) { target in
            DestructiveConfirmationSpec(
                title: "删除远程歌单镜像「\(target.name)」？",
                message: "将永久删除该本地离线快照（共 \(target.songCount) 首歌曲），原平台歌单不受影响，但此快照无法恢复。",
                confirmTitle: "删除镜像"
            )
        } onConfirm: { target in
            store.deleteMirror(id: target.id)
        }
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
            }

            if !mirror.songs.isEmpty {
                Section {
                    PlaylistPlaybackActionBar(songs: mirror.songs)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }

            Section("歌曲列表（只读镜像）") {
                ForEach(songRows(mirror.songs)) { entry in
                    let song = entry.item
                    SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                        playSelection(player, song: song, in: mirror.songs)
                    }
                }
            }
        }
        .playingSongLocator(in: mirror.songs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .navigationTitle(mirror.name)
        .playlistActions(mirror.name, source: "\(mirror.platform.rawValue):\(mirror.sourceId)") {
            mirror.songs
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
