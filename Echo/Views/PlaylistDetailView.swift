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
struct PlaylistDetailView: View {
    let playlistId: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @State private var query = ""
    @State private var sort = PlaylistSort.manual
    @State private var mode = EditMode.inactive
    @State private var selected = Set<String>()
    @State private var name = ""
    @State private var renaming = false
    @State private var deleting = false
    @State private var history = false
    @State private var cover = false

    private var playlist: UserPlaylist? { library.playlists.first { $0.id == playlistId } }
    private var canMove: Bool { sort == .manual && query.isEmpty }

    var body: some View {
        let songs = playlist?.visibleSongs(sort: sort, query: query, overrides: library.overrides) ?? []
        GeometryReader { geometry in
            let isWide = horizontalSizeClass == .regular || geometry.size.width > 700
            if isWide, let playlist {
                HStack(spacing: 0) {
                    ScrollView {
                        headerView(playlist: playlist, songs: songs)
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
        .navigationTitle(playlist?.name ?? "歌单")
        .playlistActions(playlist?.name ?? "歌单", localID: playlistId, visible: !mode.isEditing) {
            playlist?.songs ?? []
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if mode.isEditing {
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
            Button("保存") { library.rename(playlistId, to: name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("删除歌单？", isPresented: $deleting) {
            Button("删除歌单", role: .destructive) {
                library.deletePlaylist(id: playlistId)
                dismiss()
            }
        }
        .sheet(isPresented: $history) { historySheet }
        .sheet(isPresented: $cover) {
            if let playlist { CoverPicker(list: playlist) }
        }
    }

    private func songsList(songs: [Song], includeHeader: Bool) -> some View {
        List(selection: mode.isEditing ? $selected : nil) {
            if includeHeader, let playlist {
                Section {
                    headerView(playlist: playlist, songs: songs)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .selectionDisabled(true)
                }
            }
            Section {
                if songs.isEmpty { Text(query.isEmpty ? "歌单内暂无歌曲" : "没有匹配的歌曲") }
                ForEach(songs) { song in
                    row(song, songs: songs)
                        .tag(song.id)
                        .moveDisabled(!canMove)
                }
                .onMove { offsets, target in
                    if canMove { library.reorder(playlistId, from: offsets, to: target) }
                }
                .onDelete { offsets in
                    library.removeSongs(Set(offsets.map { songs[$0].id }), from: playlistId)
                    selected.subtract(offsets.map { songs[$0].id })
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func headerView(playlist: UserPlaylist, songs: [Song]) -> some View {
        VStack(spacing: 14) {
            PlaylistArtwork(list: playlist, size: 200, cornerRadius: 16)
                .shadow(color: .black.opacity(0.16), radius: 14, y: 6)

            VStack(spacing: 4) {
                Text(playlist.name)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("\(playlist.songs.count) 首歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    if let first = songs.first {
                        playSelection(player, song: first, in: songs)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(songs.isEmpty)

                Button {
                    player.playMode = .shuffle
                    if let pick = songs.randomElement() {
                        playSelection(player, song: pick, in: songs)
                    }
                } label: {
                    Label("随机播放", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.echoBorderlessCapsule)
                .controlSize(.large)
                .disabled(songs.isEmpty)
            }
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
            SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                playSelection(player, song: song, in: songs)
            }
        }
    }

    private var actions: some View {
        Menu {
            Button(canMove ? "选择或调整顺序" : "选择歌曲") { mode = .active }
            Picker("排序", selection: $sort) {
                ForEach(PlaylistSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            Button("重命名") { name = playlist?.name ?? ""; renaming = true }
            Button("更换封面") { cover = true }
            Button("批量下载歌单") {
                if let songs = playlist?.songs, !songs.isEmpty {
                    downloads.enqueueBatch(songs)
                }
            }.disabled(playlist?.songs.isEmpty ?? true)
            Button("历史记录") { history = true }
            Button("删除歌单", role: .destructive) { deleting = true }
        } label: {
            Label("歌单操作", systemImage: "ellipsis.circle")
        }
    }

    private func finish() {
        selected.removeAll()
        mode = .inactive
    }

    private func batch(_ songs: [Song]) -> some View {
        let targets = library.playlists.filter { $0.id != playlistId }
        return HStack {
            Text("已选 \(selected.count)")
            Spacer()
            Menu("移到") {
                ForEach(targets) { list in
                    Button(list.name) {
                        library.moveSongs(selected, from: playlistId, to: list.id)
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
                library.removeSongs(selected, from: playlistId)
                finish()
            }.disabled(selected.isEmpty)
        }.padding().background(.bar)
    }

    private var historySheet: some View {
        let entries = library.history[playlistId] ?? []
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
