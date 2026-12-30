import SwiftUI
import PhotosUI
import UIKit

@MainActor
struct PlaylistArtwork: View {
    let list: UserPlaylist
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 10
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if let id = list.photoID {
            SongArtworkView(url: library.photoURL(id), size: size, cornerRadius: cornerRadius)
        } else {
            SongArtworkView(url: list.coverURL ?? list.songs.first?.coverURL, size: size, cornerRadius: cornerRadius)
        }
    }
}

@MainActor
private struct FavoritesPlaylistArtwork: View {
    let firstSong: Song?
    var size: CGFloat = 200
    var cornerRadius: CGFloat = 16
    @EnvironmentObject private var library: LibraryStore

    private var coverURL: URL? {
        firstSong.flatMap { library.displaySong($0).coverURL }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let coverURL {
                SongArtworkView(url: coverURL, size: size, cornerRadius: cornerRadius)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color.pink.opacity(0.85), Color.red.opacity(0.68)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "heart.fill")
                        .font(.system(size: size * 0.34, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }

            if coverURL != nil {
                Image(systemName: "heart.fill")
                    .font(.system(size: max(14, size * 0.11), weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(max(7, size * 0.045))
                    .background(Color.pink.opacity(0.92), in: Circle())
                    .padding(max(8, size * 0.055))
            }
        }
    }
}

struct VisibleSongSelection {
    let ids: Set<String>
    let selected: Set<String>
    var all: Bool { !ids.isEmpty && ids == selected }

    init(songs: [Song], selection: Set<String>) {
        let visible = Set(songs.map(\.id))
        ids = visible
        selected = selection.intersection(visible)
    }

    func toggle(_ selection: inout Set<String>) {
        if all { selection.subtract(ids) }
        else { selection.formUnion(ids) }
    }
}

@MainActor
struct PlaylistDetailView: View {
    private enum Source {
        case playlist(UUID)
        case favorites
    }

    private let source: Source
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var query = ""
    @State private var sort = PlaylistSort.manual
    @State private var mode = EditMode.inactive
    @State private var selected = Set<String>()
    private enum DestructiveTarget: Equatable {
        case deletePlaylist(name: String, songCount: Int)
        case removeSongs(ids: Set<String>, sampleTitle: String?, isFavorites: Bool)
    }

    @State private var name = ""
    @State private var renaming = false
    @State private var destructiveConfirmation = DestructiveConfirmationState<DestructiveTarget>()
    @State private var history = false
    @State private var cover = false
    @State private var ximalayaAlbumSeed: Song?

    init(playlistId: UUID) {
        self.source = .playlist(playlistId)
    }

    private init(source: Source) {
        self.source = source
    }

    static func favorites() -> PlaylistDetailView {
        PlaylistDetailView(source: .favorites)
    }

    private var playlistId: UUID? {
        if case .playlist(let id) = source { return id }
        return nil
    }

    private var isFavorites: Bool {
        if case .favorites = source { return true }
        return false
    }

    private var playlist: UserPlaylist? {
        guard let playlistId else { return nil }
        return library.playlists.first { $0.id == playlistId }
    }

    private var allSongs: [Song] {
        switch source {
        case .playlist:
            return playlist?.songs ?? []
        case .favorites:
            return library.favorites
        }
    }

    private var visibleSongs: [Song] {
        switch source {
        case .playlist:
            return playlist?.visibleSongs(sort: sort, query: query, overrides: library.overrides) ?? []
        case .favorites:
            return UserPlaylist.visibleSongs(
                from: library.favorites,
                sort: sort,
                query: query,
                overrides: library.overrides
            )
        }
    }

    private var availableSorts: [PlaylistSort] {
        isFavorites ? [.manual, .title, .artist] : PlaylistSort.allCases
    }

    private var titleText: String {
        switch source {
        case .playlist:
            return playlist?.name ?? "歌单"
        case .favorites:
            return "我喜欢的音乐"
        }
    }

    private var navTitleText: String {
        switch source {
        case .playlist:
            return playlist?.name ?? "歌单"
        case .favorites:
            return "我喜欢"
        }
    }

    private var hasBackingCollection: Bool {
        isFavorites || playlist != nil
    }

    private var canMove: Bool { sort == .manual && query.isEmpty }

    var body: some View {
        let songs = visibleSongs
        GeometryReader { geometry in
            let isWide = horizontalSizeClass == .regular || geometry.size.width > 700
            if isWide && hasBackingCollection {
                HStack(spacing: 0) {
                    ScrollView {
                        headerView(songs: songs)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                    }
                    .frame(width: min(340, max(260, geometry.size.width * 0.36)))
                    .background(EchoSurfaceTokens.level0)

                    Divider()

                    songsList(songs: songs, includeHeader: false)
                }
            } else {
                songsList(songs: songs, includeHeader: true)
            }
        }
        .environment(\.editMode, $mode)
        .searchable(text: $query, prompt: "搜索歌曲、歌手或专辑")
        .onChange(of: query) { _, _ in selected.removeAll() }
        .navigationTitle(navTitleText)
        .playlistActions(navTitleText, localID: playlistId, isLiked: isFavorites, visible: !mode.isEditing) {
            allSongs
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if mode.isEditing {
                    let visible = VisibleSongSelection(songs: songs, selection: selected)
                    Button(visible.all ? "取消全选" : "全选") {
                        visible.toggle(&selected)
                    }.disabled(visible.ids.isEmpty)
                    Button("完成") { finish() }
                } else {
                    actions
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if mode.isEditing { batch(songs) }
        }
        .alert("重命名歌单", isPresented: $renaming) {
            TextField("歌单名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let playlistId { library.rename(playlistId, to: name) }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .echoDestructiveConfirmation($destructiveConfirmation) { target in
            switch target {
            case .deletePlaylist(let playlistName, let songCount):
                return DestructiveConfirmationSpec(
                    title: "删除歌单「\(playlistName)」？",
                    message: "将删除该歌单及其内的 \(songCount) 首歌曲编排，删除后可在「我的 → 已删除歌单」中尝试恢复。",
                    confirmTitle: "删除歌单"
                )
            case .removeSongs(let ids, let sampleTitle, let favorites):
                let containerName = favorites ? "「我喜欢的音乐」" : "歌单「\(titleText)」"
                if ids.count == 1, let sampleTitle {
                    return DestructiveConfirmationSpec(
                        title: favorites ? "从我喜欢移除「\(sampleTitle)」？" : "从歌单移除「\(sampleTitle)」？",
                        message: "将从\(containerName)中移除这首歌曲，不会删除本地音频文件。",
                        confirmTitle: "移除歌曲"
                    )
                }
                return DestructiveConfirmationSpec(
                    title: favorites ? "从我喜欢移除 \(ids.count) 首歌曲？" : "从歌单移除 \(ids.count) 首歌曲？",
                    message: "将从\(containerName)中批量移除选中的 \(ids.count) 首歌曲，不会删除本地音频文件。",
                    confirmTitle: "移除 \(ids.count) 首歌曲"
                )
            }
        } onConfirm: { target in
            switch target {
            case .deletePlaylist:
                if let playlistId {
                    library.deletePlaylist(id: playlistId)
                }
                dismiss()
            case .removeSongs(let ids, _, let favorites):
                if favorites {
                    library.removeFavorites(ids)
                } else if let playlistId {
                    library.removeSongs(ids, from: playlistId)
                }
                selected.subtract(ids)
                if mode.isEditing {
                    finish()
                }
            }
        }
        .sheet(isPresented: $history) {
            if let playlistId { historySheet(for: playlistId) }
        }
        .sheet(isPresented: $cover) {
            if let playlist { CoverPicker(list: playlist) }
        }
        .sheet(item: $ximalayaAlbumSeed) { seed in
            XimalayaAlbumView(seed: seed, isPresentedAsSheet: true)
        }
    }

    private func songsList(songs: [Song], includeHeader: Bool) -> some View {
        List(selection: mode.isEditing ? $selected : nil) {
            if includeHeader && hasBackingCollection {
                Section {
                    headerView(songs: songs)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .selectionDisabled(true)
                }
            }
            Section {
                if songs.isEmpty {
                    Text(query.isEmpty ? (isFavorites ? "暂无喜欢的歌曲" : "歌单内暂无歌曲") : "没有匹配的歌曲")
                        .foregroundStyle(.secondary)
                }
                ForEach(songRows(songs)) { entry in
                    let song = entry.item
                    row(song, songs: songs)
                        .id(entry.id)
                        .tag(song.id)
                        .moveDisabled(!canMove)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !mode.isEditing {
                                Button("移除", role: .destructive) {
                                    let displayTitle = library.displaySong(song).title
                                    destructiveConfirmation.request(
                                        .removeSongs(ids: [song.id], sampleTitle: displayTitle, isFavorites: isFavorites)
                                    )
                                }
                            }
                        }
                }
                .onMove { offsets, target in
                    // 编辑期间同步可能插入新歌，旧行号不能直接作用于新列表。
                    guard canMove, songs.map(\.id) == allSongs.map(\.id) else { return }
                    switch source {
                    case .playlist(let id):
                        library.reorder(id, from: offsets, to: target)
                    case .favorites:
                        library.reorderFavorites(from: offsets, to: target)
                    }
                }
            }
        }
        .playingSongLocator(in: songs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
    }

    private func headerView(songs: [Song]) -> some View {
        VStack(spacing: 14) {
            Group {
                if let playlist {
                    PlaylistArtwork(list: playlist, size: 200, cornerRadius: 16)
                } else {
                    FavoritesPlaylistArtwork(firstSong: allSongs.first, size: 200, cornerRadius: 16)
                }
            }
            .shadow(color: .black.opacity(0.16), radius: 14, y: 6)

            VStack(spacing: 4) {
                Text(titleText)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("\(allSongs.count) 首歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            PlaylistPlaybackActionBar(songs: songs)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func row(_ song: Song, songs: [Song]) -> some View {
        if mode.isEditing {
            let item = library.displaySong(song)
            VStack(alignment: .leading) {
                Text(item.title)
                Text(item.artist).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
        } else {
            let rowActions: SongRowActions = {
                var actions = SongRowActions.playback(song, player: player, selection: playSelection)
                if song.platform == .ximalaya {
                    actions.onViewAlbum = { ximalayaAlbumSeed = song }
                }
                return actions
            }()
            SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: rowActions) {
                playSelection(player, song: song, in: songs)
            }
        }
    }

    private var actions: some View {
        Menu {
            Button("选择") { mode = .active }
                .disabled(allSongs.isEmpty)
            Picker("排序", selection: $sort) {
                ForEach(availableSorts, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            if !isFavorites {
                Button("重命名") { name = playlist?.name ?? ""; renaming = true }
                Button("更换封面") { cover = true }
                Button("历史记录") { history = true }
                Button("删除歌单", role: .destructive) {
                    destructiveConfirmation.request(
                        .deletePlaylist(name: playlist?.name ?? "歌单", songCount: allSongs.count)
                    )
                }
            }
        } label: {
            Label("歌单操作", systemImage: "ellipsis.circle")
        }
    }

    private func finish() {
        selected.removeAll()
        mode = .inactive
    }

    private func batch(_ songs: [Song]) -> some View {
        let selected = VisibleSongSelection(songs: songs, selection: self.selected).selected
        let targets = library.playlists.filter { $0.id != playlistId }
        return HStack {
            Text("已选 \(selected.count)")
            Spacer()
            Menu(isFavorites ? "加入歌单" : "移到") {
                ForEach(targets) { list in
                    Button(list.name) {
                        switch source {
                        case .playlist(let id):
                            library.moveSongs(selected, from: id, to: list.id)
                        case .favorites:
                            library.copyFavorites(selected, to: list.id)
                        }
                        finish()
                    }
                }
            }.disabled(targets.isEmpty || selected.isEmpty)
            Spacer()
            Button("加入队列") {
                for song in songs where selected.contains(song.id) { player.enqueue(song, next: false) }
                finish()
            }.disabled(selected.isEmpty)
            Spacer()
            Button("移除", role: .destructive) {
                let sampleTitle = songs.first(where: { selected.contains($0.id) }).map { library.displaySong($0).title }
                destructiveConfirmation.request(
                    .removeSongs(ids: selected, sampleTitle: sampleTitle, isFavorites: isFavorites)
                )
            }.disabled(selected.isEmpty)
        }.padding().background(.bar)
    }

    private func historySheet(for id: UUID) -> some View {
        let entries = library.history[id] ?? []
        return NavigationStack {
            List {
                if entries.isEmpty {
                    Text("暂无历史记录")
                        .foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(entries) { entry in
                            Button {
                                library.rollback(entry)
                                history = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("回滚到「\(entry.summary)」之前")
                                            .foregroundStyle(.primary)
                                        Text("\(entry.date.formatted(date: .abbreviated, time: .standard)) · \(entry.playlist.songs.count) 首")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("回滚")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    } footer: {
                        Text("点击任一快照可一键回滚，回滚前会自动保存当前版本快照。")
                    }
                }
            }
            .navigationTitle("历史记录")
            .toolbar { Button("关闭") { history = false } }
        }
    }
}

@MainActor
private struct CoverPicker: View {
    let list: UserPlaylist
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var errorMessage = ""

    var body: some View {
        NavigationStack {
            List {
                if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
                PhotosPicker("从照片选择", selection: $photo, matching: .images)
                Button("使用默认封面") { save() }
                Section("使用歌曲封面") {
                    ForEach(list.songs.filter { $0.coverURL != nil }) { song in
                        Button { save(url: song.coverURL) } label: {
                            HStack {
                                SongArtworkView(url: song.coverURL, size: 48)
                                Text(library.displaySong(song).title)
                            }
                        }
                    }
                }
            }
            .navigationTitle("更换封面")
            .toolbar { Button("取消") { dismiss() } }
            .task(id: photo) {
                guard let photo else { return }
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self),
                          let image = UIImage(data: data),
                          let thumb = await image.byPreparingThumbnail(ofSize: CGSize(width: 800, height: 800)),
                          let jpeg = thumb.jpegData(compressionQuality: 0.85) else {
                        throw LibraryArchive.ImportError.invalid
                    }
                    if !Task.isCancelled { save(photo: jpeg) }
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }

    private func save(url: URL? = nil, photo: Data? = nil) {
        do {
            try library.setCover(list.id, url: url, photo: photo)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}
