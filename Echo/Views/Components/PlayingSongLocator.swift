import SwiftUI

/// 行号区分重复曲目，歌曲 ID 防止筛选或换序后定位到旧行。
struct SongListRowID: Hashable {
    let index: Int
    let songID: String

    static func target(in songs: [Song], currentID: String?, currentIndex: Int? = nil) -> Self? {
        guard let currentID,
              let index = currentIndex ?? songs.firstIndex(where: { $0.id == currentID }),
              songs.indices.contains(index), songs[index].id == currentID else { return nil }
        return Self(index: index, songID: currentID)
    }
}

struct IndexedSongRow<Item>: Identifiable {
    let id: SongListRowID
    let item: Item
}

func songRows<Item>(_ items: [Item], id: KeyPath<Item, String>) -> [IndexedSongRow<Item>] {
    items.enumerated().map { index, item in
        IndexedSongRow(id: SongListRowID(index: index, songID: item[keyPath: id]), item: item)
    }
}

func songRows(_ songs: [Song]) -> [IndexedSongRow<Song>] {
    songRows(songs, id: \.id)
}

extension View {
    func playingSongLocator(in songs: [Song], currentID: String?, currentIndex: Int? = nil) -> some View {
        playingSongLocator(target: SongListRowID.target(in: songs, currentID: currentID, currentIndex: currentIndex))
    }

    func playingSongLocator(target: SongListRowID?) -> some View {
        ScrollViewReader { proxy in
            self.overlay(alignment: .bottomTrailing) {
                PlayingSongLocator(target: target, proxy: proxy)
            }
        }
    }
}

struct PlayingSongLocator: View {
    let target: SongListRowID?
    let proxy: ScrollViewProxy

    var body: some View {
        if let target {
            Button {
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            } label: {
                Image(systemName: "scope")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 46, height: 46)
                    .background(.regularMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("定位到正在播放的歌曲")
            // 根视图用 safeAreaInset / 底部附件预留迷你播放器高度。
            .padding(.trailing, 16)
            .padding(.bottom, 20)
        }
    }
}
