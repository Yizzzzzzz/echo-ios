import SwiftUI

@MainActor
struct MineView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @State private var showCreatePlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var phase2AlertTitle: String?
    @State private var selectedCategory: String = "全部"

    private let categories = ["全部", "流行", "摇滚", "民谣", "电子", "轻音乐", "古风", "欧美"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    profileCard
                    shortcutsGrid
                    recentlyPlayedSection
                    playlistsSection
                    categoryChipsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
            .navigationTitle("我的")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .alert("新建歌单", isPresented: $showCreatePlaylistAlert) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    library.createPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
            }
            .alert(
                phase2AlertTitle ?? "",
                isPresented: Binding(
                    get: { phase2AlertTitle != nil },
                    set: { if !$0 { phase2AlertTitle = nil } }
                )
            ) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("该功能将在 Phase 2 中提供。")
            }
        }
    }

    // MARK: - Profile Card

    private var profileCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(theme.current.accentColor.opacity(0.18))
                    .frame(width: 56, height: 56)
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(theme.current.accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("我的音乐库")
                    .font(.headline)
                Text("未登录 · 本地模式，登录后可同步歌单")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(14)
        .echoGlass(cornerRadius: 18)
    }

    // MARK: - Shortcuts

    private var shortcutsGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            NavigationLink {
                FavoritesListView()
            } label: {
                shortcutCell(icon: "heart.fill", title: "我喜欢", badge: "\(library.favorites.count)", tint: .red)
            }
            .buttonStyle(.plain)

            Button {
                phase2AlertTitle = "下载管理"
            } label: {
                shortcutCell(icon: "arrow.down.circle.fill", title: "下载", badge: "Phase 2", tint: theme.current.accentColor)
            }
            .buttonStyle(.plain)

            Button {
                phase2AlertTitle = "本地音乐"
            } label: {
                shortcutCell(icon: "folder.fill", title: "本地", badge: "Phase 2", tint: .orange)
            }
            .buttonStyle(.plain)

            NavigationLink {
                AudioSourcesView()
            } label: {
                shortcutCell(icon: "antenna.radiowaves.left.and.right", title: "音源", badge: "管理", tint: theme.current.accentColor)
            }
            .buttonStyle(.plain)
        }
    }

    private func shortcutCell(icon: String, title: String, badge: String, tint: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
            Text(badge)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .echoGlass(cornerRadius: 14)
    }

    // MARK: - Recently Played

    private var recentlyPlayedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近播放")
                    .font(.headline)
                Spacer()
                if !library.recentlyPlayed.isEmpty {
                    Text("最近 \(library.recentlyPlayed.count) 首")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if library.recentlyPlayed.isEmpty {
                Text("暂无播放记录，去搜索页听首歌吧")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(library.recentlyPlayed) { song in
                            Button {
                                player.play(song: song, in: library.recentlyPlayed)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    SongArtworkView(url: song.coverURL, size: 112, cornerRadius: 12)
                                    Text(song.title)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(song.artist)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: 112, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Local Playlists

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的歌单")
                    .font(.headline)
                Spacer()
                Button {
                    newPlaylistName = ""
                    showCreatePlaylistAlert = true
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.caption.weight(.medium))
                }
                .tint(theme.current.accentColor)
            }

            if library.playlists.isEmpty {
                Text("还没有本地歌单，点击右上角新建")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 10) {
                    ForEach(library.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlistId: playlist.id)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(url: playlist.songs.first?.coverURL, size: 48, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("\(playlist.songs.count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(10)
                            .echoGlass(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Playlist Categories Chips

    private var categoryChipsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("歌单分类")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categories, id: \.self) { category in
                        let isSelected = selectedCategory == category
                        Button {
                            selectedCategory = category
                        } label: {
                            Text(category)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? theme.current.accentColor : Color.secondary.opacity(0.14),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

@MainActor
private struct FavoritesListView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        List {
            if library.favorites.isEmpty {
                ContentUnavailableView("暂无喜欢的歌曲", systemImage: "heart")
            } else {
                ForEach(library.favorites) { song in
                    SongRowView(
                        song: song,
                        isCurrent: player.currentSong?.id == song.id
                    ) {
                        player.play(song: song, in: library.favorites)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("我喜欢")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct PlaylistDetailView: View {
    let playlistId: UUID

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    private var playlist: UserPlaylist? {
        library.playlists.first(where: { $0.id == playlistId })
    }

    var body: some View {
        List {
            if let playlist {
                if playlist.songs.isEmpty {
                    ContentUnavailableView("歌单为空", systemImage: "music.note.list")
                } else {
                    ForEach(playlist.songs) { song in
                        SongRowView(
                            song: song,
                            isCurrent: player.currentSong?.id == song.id
                        ) {
                            player.play(song: song, in: playlist.songs)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            library.removeSong(playlist.songs[index], from: playlist.id)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(playlist?.name ?? "歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    library.deletePlaylist(id: playlistId)
                    dismiss()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
    }
}
