import SwiftUI

@MainActor
struct MineView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @State private var category = "本地"
    @State private var creating = false
    @State private var name = ""
    private let categories = ["本地", "收藏", "QQ音乐", "网易云", "哔哩哔哩", "酷狗", "音乐服务器"]
    private var colors: PlatformPalette { theme.current.palette }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    NavigationLink {
                        stats
                    } label: {
                        Image(systemName: "chart.bar.fill").frame(width: 48, height: 48)
                    }.accessibilityLabel("播放统计")
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape").frame(width: 48, height: 48)
                    }.accessibilityLabel("设置")
                }
                .font(.title3).foregroundStyle(colors.onContainer)
                .padding(.trailing, 8).frame(height: 64).background(colors.header)
                ScrollView {
                    VStack(spacing: 14) {
                        if let message = library.saveError {
                            VStack(alignment: .leading) {
                                Text("音乐库读写失败").font(.headline)
                                Text(message).font(.caption)
                                Button("关闭") { library.saveError = nil }
                            }.padding(.horizontal)
                        }
                        profile
                        shortcuts
                        recent
                        EchoChips(items: categories, selection: $category)
                        playlists
                    }.padding(.vertical, 12)
                }
            }
            .background(colors.background)
            .toolbar(.hidden, for: .navigationBar)
            .alert("新建歌单", isPresented: $creating) {
                TextField("输入歌单名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("创建") { library.createPlaylist(name: name) }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var stats: some View {
        List {
            Section("概览") {
                Text("听过 \(library.playCounts.count) 首")
                Text("播放 \(library.playCounts.values.reduce(0, +)) 次")
            }
            Section("最近播放曲目的播放次数") {
                ForEach(library.recentlyPlayed.filter { library.playCounts[$0.id] != nil }) { song in
                    LabeledContent(library.displaySong(song).title, value: "\(library.playCounts[song.id] ?? 0) 次")
                }
            }
        }.navigationTitle("播放统计").navigationBarTitleDisplayMode(.inline)
    }

    private var profile: some View {
        NavigationLink {
            PendingSettings(title: "第三方平台登录")
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "music.note.list").font(.title2)
                    .frame(width: 48, height: 48).background(colors.onContainer.opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("我的音乐库").font(.headline)
                    Text(library.playCounts.isEmpty ? "登录平台账号以同步歌单" : "听过 \(library.playCounts.count) 首")
                        .font(.subheadline).foregroundStyle(colors.onContainerVariant)
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .foregroundStyle(colors.onContainer).padding(.horizontal, 16).padding(.vertical, 14)
            .background(colors.header, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain).padding(.horizontal)
    }

    private var shortcuts: some View {
        HStack(spacing: 10) {
            NavigationLink { LibrarySongs(recent: false) } label: { tile("我喜欢", "heart.fill") }
            NavigationLink { DownloadsView() } label: { tile("下载", "arrow.down.to.line") }
            NavigationLink { LocalMusicView() } label: { tile("本地", "folder.fill") }
            NavigationLink { AudioSourcesView() } label: { tile("音源", "waveform") }
        }.buttonStyle(.plain).padding(.horizontal)
    }

    private func tile(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 21)).frame(height: 22).foregroundStyle(colors.primary)
            Text(title).font(.caption).foregroundStyle(colors.onSurfaceVariant)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(colors.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 16))
    }

    private var recent: some View {
        VStack(spacing: 8) {
            HStack {
                Text("最近播放").font(.headline)
                Spacer()
                NavigationLink { LibrarySongs(recent: true) } label: {
                    HStack(spacing: 4) { Text("全部"); Image(systemName: "chevron.right") }
                        .font(.subheadline)
                }
            }.padding(.horizontal)
            if !library.recentlyPlayed.isEmpty { SongStrip(songs: library.recentlyPlayed) }
        }
    }

    private var deleted: [PlaylistSnapshot] {
        let active = Set(library.playlists.map(\.id))
        return library.history.values.compactMap { $0.first }
            .filter { !active.contains($0.playlist.id) }.sorted { $0.date > $1.date }
    }

    @ViewBuilder private var playlists: some View {
        if category == "本地" {
            VStack(spacing: 12) {
                NavigationLink { LibrarySongs(recent: false, disliked: true) } label: {
                    Label("不喜欢", systemImage: "hand.thumbsdown").frame(maxWidth: .infinity, alignment: .leading)
                }
                NavigationLink { BackupView() } label: {
                    Label("音乐库备份", systemImage: "externaldrive").frame(maxWidth: .infinity, alignment: .leading)
                }
                if !deleted.isEmpty {
                    NavigationLink {
                        List(deleted) { entry in
                            Button("恢复「\(entry.playlist.name)」") { library.rollback(entry) }
                        }.navigationTitle("已删除的歌单")
                    } label: {
                        Label("已删除的歌单", systemImage: "trash").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Button { name = ""; creating = true } label: {
                    Label("新建歌单", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(library.playlists) { list in
                    NavigationLink {
                        PlaylistDetailView(playlistId: list.id)
                    } label: {
                        HStack {
                            PlaylistArtwork(list: list)
                            Text(list.name)
                            Spacer()
                            Text("\(list.songs.count) 首").foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal)
        } else if category == "收藏" {
            NavigationLink { LibrarySongs(recent: false) } label: {
                Label("我喜欢", systemImage: "heart.fill").frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal)
        } else if category == "音乐服务器" {
            Text("敬请期待").foregroundStyle(.secondary)
        } else {
            NavigationLink("登录平台账号以同步歌单") { PendingSettings(title: "第三方平台登录") }
        }
    }
}

@MainActor
struct SongStrip: View {
    let songs: [Song]
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(songs) { song in
                    Button { player.play(song: song, in: songs) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            SongArtworkView(url: song.coverURL, size: 104, cornerRadius: 14)
                            Text(library.displaySong(song).title).font(.subheadline)
                            Text(library.displaySong(song).artist).font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1).frame(width: 104, alignment: .leading)
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal)
        }
    }
}

@MainActor
private struct LibrarySongs: View {
    let recent: Bool
    var disliked = false
    @State private var clearing = false
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        let songs = recent ? library.recentlyPlayed : (disliked ? library.dislikes : library.favorites)
        List {
            if songs.isEmpty { Text("暂无歌曲") }
            ForEach(songs) { song in
                SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                    player.play(song: song, in: songs)
                }
                .swipeActions {
                    if disliked {
                        Button("移除", role: .destructive) { library.toggleDislike(song) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(recent ? "最近播放" : (disliked ? "不喜欢" : "我喜欢"))
        .toolbar {
            if recent && !songs.isEmpty {
                Button("清空") { clearing = true }
            } else if !recent && !disliked && !songs.isEmpty {
                Button("批量下载") { downloads.enqueueBatch(songs) }
            }
        }
        .confirmationDialog("清空最近播放？", isPresented: $clearing) {
            Button("清空最近播放", role: .destructive) { library.clearRecents() }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
