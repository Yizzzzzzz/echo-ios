import SwiftUI

@MainActor
struct DiscoverView: View {
    @EnvironmentObject private var library: LibraryStore
    @AppStorage(EchoAppStorageKeys.homeSections) private var sectionsJSON = ""
    @State private var rank = "热门榜"
    @State private var refresh = 0
    @State private var tone = ["", "～", "！"].randomElement() ?? ""

    private var visibleSections: [HomeSectionConfig] {
        HomeSectionConfig.decode(from: sectionsJSON).filter(\.isVisible)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    greetingHeader
                    if visibleSections.isEmpty {
                        ContentUnavailableView(
                            "首页模块已全部隐藏",
                            systemImage: "square.grid.2x2",
                            description: Text("可在「设置 → 首页与启动 → 首页分组」中重新开启。")
                        )
                        .padding(.top, 24)
                    } else {
                        ForEach(visibleSections) { section in
                            sectionView(for: section.id)
                        }
                    }
                }
                .padding(.vertical, 12)
                .id(refresh)
            }
            .background(Color(.systemGroupedBackground))
            .refreshable {
                refresh += 1
            }
            .navigationTitle("首页")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refresh += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新")
                }
            }
        }
    }

    private var greetingHeader: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 4) {
                Text(greetingTitle(context.date))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(dateSubtitle(context.date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func sectionView(for id: String) -> some View {
        switch id {
        case "continuePlaying":
            if !library.recentlyPlayed.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("继续播放", systemImage: "play.circle.fill")
                        .font(.headline)
                        .padding(.horizontal)
                    SongStrip(songs: library.recentlyPlayed)
                }
            }
        case "privateRadar":
            HomeSongs(title: "私人雷达", id: "3136952023")
        case "radarPlaylists":
            HomePlaylists(title: "雷达歌单", path: nil)
        case "soaring":
            HomeSongs(title: "热力飙升", id: "19723756")
        case "newSongs":
            HomeSongs(title: "推荐新歌", id: "new")
        case "hotChart":
            HomeSongs(title: "热歌榜", id: "3778678")
        case "newChart":
            HomeSongs(title: "新歌榜", id: "3779629")
        case "recommendedPlaylists":
            HomePlaylists(title: "为你推荐", path: "personalized/playlist?limit=12")
        case "highQualityPlaylists":
            HomePlaylists(title: "精品歌单", path: "playlist/highquality/list?limit=12")
        case "hotPlaylists":
            HomePlaylists(title: "热门歌单", path: "playlist/list?order=hot&limit=12")
        case "acgPlaylists":
            HomePlaylists(title: "ACG 歌单", path: "playlist/list?cat=ACG&limit=12")
        case "biliRank":
            VStack(alignment: .leading, spacing: 10) {
                EchoChips(items: ["热门榜", "原创榜"], selection: $rank)
                HomeSongs(title: "Bilibili 音乐榜", id: rank).id(rank)
            }
        case "biliHot":
            HomeSongs(title: "Bilibili 音乐热门", id: "bili")
        default:
            EmptyView()
        }
    }

    private func greetingTitle(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5...10: return "早上好" + tone
        case 11...12: return "午安" + tone
        case 13...17: return "下午好" + tone
        case 18...22: return "晚上好" + tone
        case 23: return "夜深了"
        default: return "夜深了，记得早点休息"
        }
    }

    private func dateSubtitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 EEEE"
        return formatter.string(from: date)
    }
}

@MainActor
private struct HomePlaylists: View {
    let title: String
    let path: String?
    @State private var lists: [HomePlaylist]?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "music.note.list")
                .font(.headline)
                .padding(.horizontal)
            if let lists {
                if lists.isEmpty {
                    Button("重试") { retry += 1 }
                        .buttonStyle(.bordered)
                        .padding(.horizontal)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(lists) { list in
                            NavigationLink {
                                HomeSongs(title: list.name, id: list.id, expanded: true)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    SongArtworkView(url: list.cover, size: 128, cornerRadius: 12)
                                    Text(list.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                }
                                .frame(width: 128, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            } else {
                ProgressView()
                    .padding(.horizontal)
            }
        }
        .task(id: retry) {
            if let lists, !lists.isEmpty { return }
            lists = nil
            let value = try? await HomeFeed.playlists(path)
            if !Task.isCancelled { lists = value ?? [] }
        }
    }
}

@MainActor
private struct HomeSongs: View {
    let title: String
    let id: String
    var expanded = false
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var songs: [Song]?
    @State private var retry = 0
    @State private var mirrorSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !expanded {
                NavigationLink {
                    allSongs
                } label: {
                    HStack {
                        Label(title, systemImage: "music.note")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(songs?.isEmpty != false)
            }
            if let songs {
                if songs.isEmpty {
                    Button("重试") { retry += 1 }
                        .buttonStyle(.bordered)
                } else if expanded {
                    allSongs
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(Array(stride(from: 0, to: songs.count, by: 3)), id: \.self) { start in
                                VStack(spacing: 10) {
                                    ForEach(Array(songs.dropFirst(start).prefix(3))) { song in
                                        row(song)
                                    }
                                }
                                .padding(12)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .containerRelativeFrame(.horizontal)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                }
            } else {
                ProgressView("正在加载…")
                    .font(.caption)
            }
        }
        .padding(.horizontal, expanded ? 0 : 16)
        .navigationTitle(expanded ? title : "")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            if let songs, !songs.isEmpty { return }
            songs = nil
            let value = try? await HomeFeed.songs(id)
            if !Task.isCancelled { songs = value ?? [] }
        }
    }

    private var allSongs: some View {
        List(songs ?? []) { song in
            row(song)
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let list = songs, !list.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let platform = list.first?.platform ?? .netease
                        RemotePlaylistMirrorStore.shared.saveMirror(
                            sourceId: id,
                            name: title,
                            platform: platform,
                            coverURL: list.first?.coverURL,
                            songs: list
                        )
                        mirrorSaved = true
                    } label: {
                        Label("保存为本地镜像", systemImage: "square.stack.3d.down.right")
                    }
                }
            }
        }
        .alert("已保存镜像", isPresented: $mirrorSaved) {
            Button("好", role: .cancel) {}
        } message: {
            Text("「\(title)」已保存为本地远程歌单镜像，可在「我的 → 远程歌单镜像」中查看。")
        }
    }

    private func row(_ song: Song) -> some View {
        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
            player.play(song: song, in: songs)
        }
    }
}
