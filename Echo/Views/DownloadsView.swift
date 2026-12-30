import SwiftUI

@MainActor
struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    private enum DeleteTarget: Equatable {
        case single(id: String, title: String)
        case batch(ids: Set<String>)
        case allCompleted(ids: Set<String>)
    }

    @State private var query = ""
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []
    @State private var deleteConfirmation = DestructiveConfirmationState<DeleteTarget>()

    private var filteredDownloaded: [DownloadItem] {
        let all = downloads.downloadedItems
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { item in
            let display = library.displaySong(item.song)
            return display.title.localizedCaseInsensitiveContains(q)
                || display.artist.localizedCaseInsensitiveContains(q)
                || (display.album?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var visibleSelectedIds: Set<String> {
        selectedIds.intersection(filteredDownloaded.map(\.id))
    }

    private var canPauseAll: Bool {
        downloads.activeItems.contains { $0.status == .downloading || $0.status == .resolving || $0.status == .queued }
    }

    var body: some View {
        List {
            Section {
                PlaylistPlaybackActionBar(
                    songs: filteredDownloaded.map(\.song),
                    isDisabled: isSelecting,
                    accessibilityLabelText: "播放全部已下载歌曲"
                )
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section {
                LabeledContent("已下载歌曲", value: "\(downloads.downloadedItems.count) 首")
                LabeledContent("占用空间", value: ByteCountFormatter.string(fromByteCount: downloads.totalDownloadedSize, countStyle: .file))
                NavigationLink("下载音质") { QualitySettingsView() }
                NavigationLink("下载命名与歌词") { DownloadSettingsView() }
            }

            if !downloads.activeItems.isEmpty {
                Section("下载队列 (\(downloads.activeItems.count))") {
                    ForEach(downloads.activeItems) { item in
                        activeRow(item)
                    }
                }
            }

            Section("已下载") {
                if filteredDownloaded.isEmpty {
                    Text(query.isEmpty ? "暂无已下载歌曲" : "没有匹配的已下载歌曲")
                        .foregroundStyle(.secondary)
                }
                let songs = filteredDownloaded.map(\.song)
                ForEach(songRows(filteredDownloaded, id: \.song.id)) { entry in
                    let item = entry.item
                    if isSelecting {
                        Button {
                            toggleSelection(item.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selectedIds.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedIds.contains(item.id) ? theme.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(library.displaySong(item.song).title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(library.displaySong(item.song).artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        SongRowView(song: item.song, isCurrent: player.currentSong?.id == item.song.id, actions: SongRowActions.playback(item.song, player: player, selection: playSelection)) {
                            playSelection(player, song: item.song, in: songs)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) {
                                let title = library.displaySong(item.song).title
                                deleteConfirmation.request(.single(id: item.id, title: title))
                            }
                        }
                    }
                }
            }
        }
        .playingSongLocator(in: filteredDownloaded.map(\.song), currentID: player.currentSong?.id)
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索已下载的歌曲")
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        isSelecting = false
                        selectedIds.removeAll()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let allVisibleIds = Set(filteredDownloaded.map(\.id))
                    let allSelected = !allVisibleIds.isEmpty && allVisibleIds.isSubset(of: selectedIds)
                    Button(allSelected ? "取消全选" : "全选") {
                        if allSelected {
                            selectedIds.subtract(allVisibleIds)
                        } else {
                            selectedIds.formUnion(allVisibleIds)
                        }
                    }
                    Button("删除(\(visibleSelectedIds.count))", role: .destructive) {
                        deleteConfirmation.request(.batch(ids: visibleSelectedIds))
                    }
                    .disabled(visibleSelectedIds.isEmpty)
                }
            } else if canPauseAll || !downloads.downloadedItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if canPauseAll {
                            Button {
                                pauseAllActive()
                            } label: {
                                Label("全部暂停", systemImage: "pause.circle")
                            }
                        }
                        if !downloads.downloadedItems.isEmpty {
                            Button {
                                selectedIds.removeAll()
                                isSelecting = true
                            } label: {
                                Label("多选删除", systemImage: "checkmark.circle")
                            }
                            Button(role: .destructive) {
                                deleteConfirmation.request(.allCompleted(ids: Set(downloads.downloadedItems.map(\.id))))
                            } label: {
                                Label("删除已完成", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("批量操作")
                }
            }
        }
        .echoDestructiveConfirmation($deleteConfirmation) { target in
            switch target {
            case .single(_, let title):
                return DestructiveConfirmationSpec(
                    title: "删除已下载歌曲「\(title)」？",
                    message: "将删除本地已下载的音频文件，删除后需重新下载才能离线播放。",
                    confirmTitle: "删除已下载文件"
                )
            case .batch(let ids):
                return DestructiveConfirmationSpec(
                    title: "删除选中的 \(ids.count) 首已下载歌曲？",
                    message: "将删除所选歌曲的本地音频文件，删除后无法离线播放。",
                    confirmTitle: "删除选中"
                )
            case .allCompleted(let ids):
                return DestructiveConfirmationSpec(
                    title: "删除全部已完成下载？",
                    message: "将删除全部 \(ids.count) 首已下载的本地音频文件，删除后无法离线播放。",
                    confirmTitle: "删除全部已完成"
                )
            }
        } onConfirm: { target in
            switch target {
            case .single(let id, _):
                downloads.deleteDownloaded(songId: id)
            case .batch(let ids):
                for id in ids {
                    downloads.deleteDownloaded(songId: id)
                }
                selectedIds.removeAll()
                isSelecting = false
            case .allCompleted(let ids):
                downloads.clearDownloaded(ids: ids)
            }
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func pauseAllActive() {
        let queued = downloads.activeItems.filter { $0.status == .queued }
        let running = downloads.activeItems.filter { $0.status == .downloading || $0.status == .resolving }
        for item in queued + running {
            downloads.pause(songId: item.id)
        }
    }

    private func activeRow(_ item: DownloadItem) -> some View {
        let display = library.displaySong(item.song)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(display.title).font(.body.weight(.medium)).lineLimit(1)
                    Text(statusText(item)).font(.caption).foregroundStyle(item.status == .failed ? .red : .secondary)
                }
                Spacer()
                HStack(spacing: 12) {
                    switch item.status {
                    case .downloading, .resolving, .queued:
                        Button { downloads.pause(songId: item.id) } label: {
                            Image(systemName: "pause.circle")
                        }
                    case .paused, .failed, .completed:
                        EmptyView()
                    }
                    Button(role: .destructive) { downloads.cancel(songId: item.id) } label: {
                        Image(systemName: "xmark.circle")
                    }
                }
                .buttonStyle(.borderless)
                .font(.title3)
            }
            if item.status == .downloading || item.status == .paused {
                ProgressView(value: item.progress)
            }
        }
        .padding(.vertical, 4)
    }

    private func statusText(_ item: DownloadItem) -> String {
        switch item.status {
        case .queued: return "等待下载 · \(item.quality)"
        case .resolving: return "解析链接中…"
        case .downloading: return "下载中 \(Int(item.progress * 100))% · \(item.quality)"
        case .paused: return "已暂停 \(Int(item.progress * 100))%"
        case .failed: return "失败：\(item.errorMessage ?? "未知错误")"
        case .completed: return "已完成"
        }
    }
}
