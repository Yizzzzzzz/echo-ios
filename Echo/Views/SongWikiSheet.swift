import SwiftUI

/// 017 歌曲百科 Sheet（网易云歌曲详情 / 相似歌曲 / 相关歌单；非网易或失败时诚实提示）
@MainActor
struct SongWikiSheet: View {
    let song: Song
    @Environment(\.dismiss) private var dismiss
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var detail: SongWikiDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            Group {
                if song.platform != .netease {
                    ContentUnavailableView {
                        Label {
                            Text("该来源暂无百科")
                        } icon: {
                            Image(systemName: "book.closed")
                                .foregroundStyle(Color.primary.opacity(0.82))
                        }
                    } description: {
                        Text("当前歌曲来自\(song.platform.displayName)，暂仅支持网易云音乐歌曲百科。")
                    }
                } else if isLoading {
                    ProgressView("正在加载歌曲百科…")
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label {
                            Text("该来源暂无百科")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(Color.primary.opacity(0.82))
                        }
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { retry += 1 }
                            .buttonStyle(.echoBorderlessCapsule)
                    }
                } else if let detail {
                    wikiContent(detail)
                } else {
                    ContentUnavailableView {
                        Label {
                            Text("该来源暂无百科")
                        } icon: {
                            Image(systemName: "book.closed")
                                .foregroundStyle(Color.primary.opacity(0.82))
                        }
                    }
                }
            }
            .navigationTitle("歌曲百科")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .echoPresentedSemanticReset()
        .presentationDetents([.medium, .large])
        .task(id: retry) {
            await loadWiki()
        }
    }

    private func wikiContent(_ detail: SongWikiDetail) -> some View {
        let display = library.displaySong(song)
        return List {
            Section("歌曲简介") {
                HStack(spacing: 12) {
                    SongArtworkView(url: song.coverURL, size: 56, cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(display.title)
                            .font(.headline)
                        Text(display.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let album = detail.albumName ?? display.album, !album.isEmpty {
                            Text("专辑：\(album)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let year = detail.publishYear {
                            Text(year)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let desc = detail.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !detail.similarSongs.isEmpty {
                Section("相似歌曲") {
                    ForEach(songRows(detail.similarSongs)) { entry in
                        let item = entry.item
                        SongRowView(song: item, isCurrent: player.currentSong?.id == item.id, actions: SongRowActions.playback(item, player: player, selection: playSelection)) {
                            playSelection(player, song: item, in: detail.similarSongs)
                        }
                    }
                }
            }

            if !detail.relatedPlaylists.isEmpty {
                Section("相关歌单") {
                    ForEach(detail.relatedPlaylists) { list in
                        NavigationLink {
                            RemotePlaylistSongsView(title: list.name, playlistId: list.id)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(url: list.coverURL, size: 44, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(list.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text([list.creatorName.isEmpty ? nil : "by \(list.creatorName)", list.trackCount > 0 ? "\(list.trackCount) 首" : nil].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if detail.similarSongs.isEmpty && detail.relatedPlaylists.isEmpty && detail.description == nil {
                Section {
                    Text("暂未获取到更多相似歌曲或相关歌单")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .playingSongLocator(in: detail.similarSongs, currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
    }

    private func loadWiki() async {
        guard song.platform == .netease else { return }
        isLoading = true
        errorMessage = nil
        do {
            let fetched = try await SearchClient().fetchNeteaseSongWiki(id: song.platformId)
            if !Task.isCancelled {
                detail = fetched
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = "获取百科失败：\(error.localizedDescription)"
            }
        }
        isLoading = false
    }
}
