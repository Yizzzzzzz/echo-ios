import SwiftUI

@MainActor
struct DiscoverView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @State private var rank = "热门榜"
    @State private var refresh = 0
    @State private var tone = ["", "～", "！"].randomElement() ?? ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TimelineView(.everyMinute) { context in
                        Text(greeting(context.date)).font(.headline).minimumScaleFactor(0.8)
                    }
                    Spacer()
                    Button { refresh += 1 } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }.accessibilityLabel("刷新")
                }
                .foregroundStyle(theme.current.palette.onContainer)
                .padding(.horizontal).frame(height: 64).background(theme.current.palette.header)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if !library.recentlyPlayed.isEmpty {
                            Label("继续播放", systemImage: "play.circle").font(.headline).padding(.horizontal)
                            SongStrip(songs: library.recentlyPlayed)
                        }
                        HomeSongs(title: "私人雷达", id: "3136952023")
                        HomePlaylists(title: "雷达歌单", path: nil)
                        HomeSongs(title: "热力飙升", id: "19723756")
                        HomeSongs(title: "推荐新歌", id: "new")
                        HomeSongs(title: "热歌榜", id: "3778678")
                        HomeSongs(title: "新歌榜", id: "3779629")
                        HomePlaylists(title: "为你推荐", path: "personalized/playlist?limit=12")
                        HomePlaylists(title: "精品歌单", path: "playlist/highquality/list?limit=12")
                        HomePlaylists(title: "热门歌单", path: "playlist/list?order=hot&limit=12")
                        HomePlaylists(title: "ACG 歌单", path: "playlist/list?cat=ACG&limit=12")
                        EchoChips(items: ["热门榜", "原创榜"], selection: $rank)
                        HomeSongs(title: "Bilibili 音乐榜", id: rank).id(rank)
                        HomeSongs(title: "Bilibili 音乐热门", id: "bili")
                    }.padding(.vertical).id(refresh)
                }
            }.background(theme.current.palette.background).toolbar(.hidden, for: .navigationBar)
        }
    }

    private func greeting(_ date: Date) -> String {
        let text: String
        switch Calendar.current.component(.hour, from: date) {
        case 5...10: text = "早上好" + tone
        case 11...12: text = "午安" + tone
        case 13...17: text = "下午好" + tone
        case 18...22: text = "晚上好" + tone
        case 23: text = "夜深了"
        default: text = "夜深了，记得早点休息"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 EEEE"
        return text + " · " + formatter.string(from: date)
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
            Label(title, systemImage: "music.note.list").font(.headline).padding(.horizontal)
            if let lists {
                if lists.isEmpty { Button("重试") { retry += 1 }.padding(.horizontal) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(lists) { list in
                            NavigationLink {
                                HomeSongs(title: list.name, id: list.id, expanded: true)
                            } label: {
                                VStack(alignment: .leading) {
                                    SongArtworkView(url: list.cover, size: 128, cornerRadius: 14)
                                    Text(list.name).font(.subheadline).lineLimit(2)
                                }.frame(width: 128)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal)
                }
            } else { ProgressView().padding(.horizontal) }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !expanded {
                NavigationLink {
                    allSongs
                } label: {
                    HStack {
                        Label(title, systemImage: "music.note").font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                }.buttonStyle(.plain).disabled(songs?.isEmpty != false)
            }
            if let songs {
                if songs.isEmpty {
                    Button("重试") { retry += 1 }
                } else if expanded {
                    allSongs
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(Array(stride(from: 0, to: songs.count, by: 3)), id: \.self) { start in
                                VStack(spacing: 12) {
                                    ForEach(Array(songs.dropFirst(start).prefix(3))) { song in row(song) }
                                }.containerRelativeFrame(.horizontal)
                            }
                        }.scrollTargetLayout()
                    }.scrollTargetBehavior(.viewAligned)
                }
            } else { ProgressView("正在为你加载首页推荐…") }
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
        List(songs ?? []) { song in row(song) }.listStyle(.plain)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ song: Song) -> some View {
        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
            player.play(song: song, in: songs)
        }
    }
}
