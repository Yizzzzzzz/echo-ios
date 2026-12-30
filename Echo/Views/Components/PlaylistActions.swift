import SwiftUI

extension View {
    @MainActor
    func playlistActions(
        _ title: String, source: String? = nil, localID: UUID? = nil,
        isLiked: Bool = false, visible: Bool = true,
        load: @escaping @MainActor () async throws -> [Song]
    ) -> some View {
        modifier(PlaylistActions(title: title, source: source, localID: localID,
                                 isLiked: isLiked, visible: visible, load: load))
    }
}

struct IncompletePlaylist: LocalizedError {
    var errorDescription: String? { "操作失败，请检查歌单是否完整加载或稍后重试" }
}

@MainActor
private struct PlaylistActions: ViewModifier {
    let title: String
    let source: String?
    let localID: UUID?
    let isLiked: Bool
    let visible: Bool
    let load: @MainActor () async throws -> [Song]

    private enum Action: Equatable { case like, collect, choose }
    @EnvironmentObject private var library: LibraryStore
    @State private var action: Action?
    @State private var pending: [Song] = []
    @State private var choosing = false
    @State private var name = ""
    @State private var message = ""

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if visible {
                        if action != nil {
                            ProgressView()
                        } else {
                            menu
                        }
                    }
                }
            }
            .task(id: action) {
                if let action { await run(action) }
            }
            .sheet(isPresented: $choosing, onDismiss: { pending = [] }) { picker }
            .overlay(alignment: .bottom) {
                if !message.isEmpty {
                    Text(message)
                        .font(.subheadline)
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding()
                        .allowsHitTesting(false)
                        .task(id: message) {
                            try? await Task.sleep(for: .seconds(3))
                            if !Task.isCancelled { message = "" }
                        }
                }
            }
    }

    private var menu: some View {
        Menu {
            if !isLiked {
                Button("添加到我喜欢", systemImage: "heart") { action = .like }
            }
            if source != nil {
                Button("收藏歌单", systemImage: "bookmark") { action = .collect }
            }
            Button("添加到本地歌单", systemImage: "text.badge.plus") { action = .choose }
        } label: {
            Label("歌单批量操作", systemImage: "music.note.list")
        }
    }

    private func run(_ request: Action) async {
        defer { action = nil }
        message = ""
        if request == .collect, let source, library.playlists.contains(where: { $0.favoriteSource == source }) {
            message = "已收藏该歌单"
            return
        }
        do {
            let songs = try await load()
            try Task.checkCancellation()
            var seen = Set<String>()
            let tracks = songs.filter { seen.insert($0.id).inserted }
            guard !tracks.isEmpty else {
                message = "歌单内暂无可添加的歌曲"
                return
            }
            switch request {
            case .like:
                try add(tracks, to: .liked, name: "我喜欢")
            case .collect:
                let count = try library.addSongs(tracks, to: .create(name: title, source: source))
                message = count == 0 ? "已收藏该歌单" : "已收藏歌单"
            case .choose:
                pending = tracks
                name = title
                choosing = true
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private var picker: some View {
        NavigationStack {
            List {
                Section("新建歌单") {
                    TextField("歌单名称", text: $name)
                    Button("创建并添加") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        choose(.create(name: trimmed, source: nil), name: trimmed)
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section("已有歌单") {
                    if !isLiked {
                        Button("我喜欢") { choose(.liked, name: "我喜欢") }
                    }
                    ForEach(library.playlists) { list in
                        if list.id != localID {
                            Button(list.name) { choose(.playlist(list.id), name: list.name) }
                        }
                    }
                }
            }
            .navigationTitle("添加 \(pending.count) 首歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { choosing = false }
                }
            }
        }
    }

    private func choose(_ target: LibraryStore.BatchTarget, name: String) {
        choosing = false
        do {
            try add(pending, to: target, name: name)
        } catch {
            message = error.localizedDescription
        }
    }

    private func add(_ songs: [Song], to target: LibraryStore.BatchTarget, name: String) throws {
        let count = try library.addSongs(songs, to: target)
        if case .create = target {
            message = "已创建「\(name)」，添加 \(count) 首歌曲"
        } else {
            message = count == 0 ? "歌曲已全部存在" : "已添加 \(count) 首歌曲到「\(name)」"
        }
    }
}
