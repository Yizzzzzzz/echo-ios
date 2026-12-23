import SwiftUI

@MainActor
struct LocalMusicView: View {
    private enum ViewMode: String, CaseIterable, Identifiable {
        case songs = "歌曲"
        case artists = "歌手"
        var id: String { rawValue }
    }

    @EnvironmentObject private var localMusic: LocalMusicStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var importing = false
    @State private var statusMessage = ""
    @State private var viewMode: ViewMode = .songs

    private var artistGroups: [ArtistGroup] {
        ArtistGroup.group(localMusic.songs, display: library.displaySong)
    }

    var body: some View {
        List {
            Section {
                Button {
                    importing = true
                } label: {
                    Label("导入本地音频文件", systemImage: "folder.badge.plus")
                }
                LabeledContent("本地歌曲", value: "\(localMusic.tracks.count) 首")
                LabeledContent("歌手数量", value: "\(artistGroups.count) 位")
                LabeledContent("占用空间", value: ByteCountFormatter.string(fromByteCount: localMusic.totalSize, countStyle: .file))
                if !statusMessage.isEmpty {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("支持 MP3、M4A、FLAC、WAV、AAC，自动按文件内容与歌曲信息去重，并读取内嵌封面与歌词。")
            }

            if !localMusic.tracks.isEmpty {
                Section {
                    Picker("浏览方式", selection: $viewMode) {
                        ForEach(ViewMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }

            if viewMode == .songs {
                Section("歌曲列表") {
                    if localMusic.tracks.isEmpty {
                        ContentUnavailableView(
                            "暂无本地歌曲",
                            systemImage: "music.note",
                            description: Text("点按上方「导入本地音频文件」添加音乐")
                        )
                    } else {
                        let songs = localMusic.songs
                        ForEach(localMusic.tracks) { track in
                            SongRowView(song: track.song, isCurrent: player.currentSong?.id == track.song.id) {
                                player.play(song: track.song, in: songs)
                            }
                            .swipeActions {
                                Button("删除", role: .destructive) {
                                    localMusic.delete(trackId: track.id)
                                }
                            }
                        }
                    }
                }
            } else {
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
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: LocalMusicStore.supportedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    let report = await localMusic.importFiles(urls)
                    statusMessage = "已导入 \(report.imported) 首，跳过重复 \(report.duplicates) 首" + (report.failed > 0 ? "，失败 \(report.failed) 首" : "")
                }
            case .failure(let error):
                statusMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}
