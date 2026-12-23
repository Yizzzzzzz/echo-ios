import SwiftUI

struct ArtistGroup: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let songs: [Song]
    let coverURL: URL?

    static func group(_ songs: [Song], display: (Song) -> Song) -> [ArtistGroup] {
        var buckets: [String: [Song]] = [:]
        for song in songs {
            let raw = display(song).artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = raw.isEmpty ? "未知歌手" : raw
            buckets[key, default: []].append(song)
        }
        return buckets.map { name, list in
            ArtistGroup(name: name, songs: list, coverURL: list.compactMap(\.coverURL).first)
        }
        .sorted { lhs, rhs in
            if lhs.songs.count != rhs.songs.count {
                return lhs.songs.count > rhs.songs.count
            }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }
}

struct ArtistAvatarView: View {
    let name: String
    let size: CGFloat
    @EnvironmentObject private var theme: ThemeManager

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(theme.current.accentColor.opacity(0.16))
            Text(initial)
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(theme.current.accentColor)
        }
        .frame(width: size, height: size)
    }
}

@MainActor
struct ArtistListView: View {
    let title: String
    let songs: [Song]
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""

    private var groups: [ArtistGroup] {
        let all = ArtistGroup.group(songs, display: library.displaySong)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if groups.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "暂无歌手" : "未找到匹配歌手",
                    systemImage: "music.mic",
                    description: Text(query.isEmpty ? "添加歌曲后将自动按歌手聚合" : "尝试其他关键词")
                )
            } else {
                ForEach(groups) { group in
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
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索歌手")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
struct ArtistDetailView: View {
    let group: ArtistGroup
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    ArtistAvatarView(name: group.name, size: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.name)
                            .font(.headline)
                        Text("\(group.songs.count) 首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let first = group.songs.first {
                        Button {
                            player.play(song: first, in: group.songs)
                        } label: {
                            Label("播放全部", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("歌曲") {
                ForEach(group.songs) { song in
                    SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                        player.play(song: song, in: group.songs)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
