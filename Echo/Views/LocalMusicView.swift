import SwiftUI
import UniformTypeIdentifiers

private struct LocalAlbumGroup: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let artist: String
    let songs: [Song]
    let coverURL: URL?

    static func group(_ songs: [Song], display: (Song) -> Song) -> [LocalAlbumGroup] {
        var buckets: [String: [Song]] = [:]
        for song in songs {
            guard let raw = display(song).album?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            buckets[raw, default: []].append(song)
        }
        return buckets.map { name, list in
            let artists = Set(list.map { display($0).artist.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            let artistLabel = artists.count == 1 ? (artists.first ?? "未知歌手") : "多位歌手"
            return LocalAlbumGroup(
                name: name,
                artist: artistLabel,
                songs: list,
                coverURL: list.compactMap(\.coverURL).first
            )
        }
        .sorted { lhs, rhs in
            if lhs.songs.count != rhs.songs.count {
                return lhs.songs.count > rhs.songs.count
            }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }
}

@MainActor
struct LocalMusicView: View {
    private enum ViewMode: String, CaseIterable, Identifiable {
        case songs = "歌曲"
        case artists = "歌手"
        case albums = "专辑"
        var id: String { rawValue }
    }

    @EnvironmentObject private var localMusic: LocalMusicStore
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var importingFiles = false
    @State private var importingFolder = false
    @State private var isImporting = false
    @State private var statusMessage = ""
    @State private var viewMode: ViewMode = .songs
    @State private var deleteConfirmation = DestructiveConfirmationState<LocalTrack>()

    private var artistGroups: [ArtistGroup] {
        ArtistGroup.group(localMusic.songs, display: library.displaySong)
    }

    private var albumGroups: [LocalAlbumGroup] {
        LocalAlbumGroup.group(localMusic.songs, display: library.displaySong)
    }

    private var availableModes: [ViewMode] {
        albumGroups.isEmpty ? [.songs, .artists] : ViewMode.allCases
    }

    var body: some View {
        List {
            Section {
                PlaylistPlaybackActionBar(
                    songs: localMusic.songs,
                    isLoading: isImporting,
                    isDisabled: isImporting,
                    accessibilityLabelText: "播放全部本地歌曲"
                )
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section {
                Button {
                    importingFiles = true
                } label: {
                    Label("导入本地音频文件", systemImage: "doc.badge.plus")
                }
                Button {
                    importingFolder = true
                } label: {
                    Label("导入本地文件夹", systemImage: "folder.badge.plus")
                }
                LabeledContent("本地歌曲", value: "\(localMusic.tracks.count) 首")
                LabeledContent("歌手数量", value: "\(artistGroups.count) 位")
                if !albumGroups.isEmpty {
                    LabeledContent("专辑数量", value: "\(albumGroups.count) 张")
                }
                LabeledContent("占用空间", value: ByteCountFormatter.string(fromByteCount: localMusic.totalSize, countStyle: .file))
                if !statusMessage.isEmpty {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("支持 MP3、M4A、FLAC、WAV、AAC，支持单文件或文件夹递归导入，自动按文件内容与歌曲信息去重，并读取内嵌或同名 .lrc 歌词与封面图片。")
            }

            if !localMusic.tracks.isEmpty {
                Section {
                    Picker("浏览方式", selection: $viewMode) {
                        ForEach(availableModes) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }

            switch viewMode {
            case .songs:
                Section("歌曲列表") {
                    if localMusic.tracks.isEmpty {
                        ContentUnavailableView(
                            "暂无本地歌曲",
                            systemImage: "music.note",
                            description: Text("点按上方「导入本地音频文件」或「导入本地文件夹」添加音乐")
                        )
                    } else {
                        let songs = localMusic.songs
                        ForEach(songRows(localMusic.tracks, id: \.song.id)) { entry in
                            let track = entry.item
                            SongRowView(song: track.song, isCurrent: player.currentSong?.id == track.song.id, actions: SongRowActions.playback(track.song, player: player, selection: playSelection)) {
                                playSelection(player, song: track.song, in: songs)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("删除", role: .destructive) {
                                    deleteConfirmation.request(track)
                                }
                            }
                        }
                    }
                }
            case .artists:
                Section("按歌手 (\(artistGroups.count))") {
                    ForEach(artistGroups) { group in
                        NavigationLink {
                            ArtistDetailView(group: group)
                        } label: {
                            HStack(spacing: 12) {
                                ArtistAvatarView(name: group.name, size: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(group.songs.count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            case .albums:
                Section("按专辑 (\(albumGroups.count))") {
                    ForEach(albumGroups) { group in
                        NavigationLink {
                            LocalAlbumDetailView(group: group)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(url: group.coverURL, size: 42, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(group.artist) · \(group.songs.count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
        .playingSongLocator(in: viewMode == .songs ? localMusic.songs : [], currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .navigationTitle("本地音乐")
        .playlistActions("本地音乐") { localMusic.songs }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: albumGroups.isEmpty) { _, isEmpty in
            if isEmpty && viewMode == .albums {
                viewMode = .songs
            }
        }
        .echoDestructiveConfirmation($deleteConfirmation) { track in
            let display = library.displaySong(track.song)
            let sizeText = ByteCountFormatter.string(fromByteCount: track.fileSize, countStyle: .file)
            return DestructiveConfirmationSpec(
                title: "删除本地歌曲「\(display.title)」？",
                message: "将永久删除本地导入的音频文件（\(sizeText)）及相关封面缓存，无法恢复。",
                confirmTitle: "永久删除文件"
            )
        } onConfirm: { track in
            localMusic.delete(trackId: track.id)
        }
        .fileImporter(
            isPresented: $importingFiles,
            allowedContentTypes: LocalMusicStore.supportedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    isImporting = true
                    defer { isImporting = false }
                    let report = await localMusic.importFiles(urls)
                    statusMessage = "已导入 \(report.imported) 首，跳过重复 \(report.duplicates) 首" + (report.failed > 0 ? "，失败 \(report.failed) 首" : "")
                }
            case .failure(let error):
                statusMessage = "导入失败：\(error.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $importingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let folderURL = urls.first else { return }
                Task {
                    await importFolder(folderURL)
                }
            case .failure(let error):
                statusMessage = "文件夹导入失败：\(error.localizedDescription)"
            }
        }
    }

    private func importFolder(_ folderURL: URL) async {
        isImporting = true
        defer { isImporting = false }
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }

        let audioURLs = Self.enumerateAudioFiles(in: folderURL)
        guard !audioURLs.isEmpty else {
            statusMessage = "所选文件夹中未找到可导入的音频文件"
            return
        }

        let report = await localMusic.importFiles(audioURLs)
        statusMessage = "文件夹导入完成：已导入 \(report.imported) 首，跳过重复 \(report.duplicates) 首" + (report.failed > 0 ? "，失败 \(report.failed) 首" : "")
    }

    private static func enumerateAudioFiles(in folderURL: URL) -> [URL] {
        let fm = FileManager.default
        let supportedTypes = LocalMusicStore.supportedContentTypes
        let supportedExtensions: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "aiff", "aif", "caf", "ogg", "opus"]
        guard let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            if supportedExtensions.contains(ext) {
                results.append(fileURL)
                continue
            }
            if !ext.isEmpty,
               let type = UTType(filenameExtension: ext),
               supportedTypes.contains(where: { type.conforms(to: $0) }) {
                results.append(fileURL)
            }
        }
        return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

@MainActor
private struct LocalAlbumDetailView: View {
    let group: LocalAlbumGroup
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        List {
            if !group.songs.isEmpty {
                Section {
                    PlaylistPlaybackActionBar(songs: group.songs)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }
            Section {
                ForEach(songRows(group.songs)) { entry in
                    let song = entry.item
                    SongRowView(song: song, isCurrent: player.currentSong?.id == song.id, actions: SongRowActions.playback(song, player: player, selection: playSelection)) {
                        playSelection(player, song: song, in: group.songs)
                    }
                }
            } header: {
                Text("\(group.artist) · \(group.songs.count) 首")
            }
        }
        .playingSongLocator(in: group.songs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .navigationTitle(group.name)
        .playlistActions(group.name) { group.songs }
        .navigationBarTitleDisplayMode(.inline)
    }
}
