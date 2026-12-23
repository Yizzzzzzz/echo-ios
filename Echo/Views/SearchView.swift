import SwiftUI

@MainActor
struct SearchView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @State private var keyword: String = ""
    @State private var selectedPlatform: Platform = Platform.searchOrder.first ?? .kugou
    @State private var results: [Song] = []
    @State private var submittedQuery = ""
    @State private var currentPage = 0
    @State private var isSearching: Bool = false
    @State private var hasMore: Bool = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    private let searchClient = SearchClient()

    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("搜索").font(.title2).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .padding(.horizontal).foregroundStyle(theme.current.palette.onContainer)
                    .background(theme.current.palette.header)
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                    TextField("搜索关键词", text: $keyword)
                        .focused($focused).submitLabel(.search)
                        .onSubmit { triggerSearch(reset: true) }
                    if !keyword.isEmpty {
                        Button { keyword = "" } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("清空")
                    }
                }
                .padding(.horizontal, 18).frame(height: 52).echoGlassCapsule()
                .padding(.horizontal).padding(.top, 8).padding(.bottom, 10)
                ScrollView {
                    LazyVStack(spacing: 12) {
                        EchoChips(items: Platform.searchOrder.map(\.displayName), selection: Binding(
                            get: { selectedPlatform.displayName },
                            set: { label in
                                if let platform = Platform.searchOrder.first(where: { $0.displayName == label }) {
                                    selectedPlatform = platform
                                }
                            }
                        ), platforms: true)
                        if !library.searchHistory.isEmpty && (focused || submittedQuery.isEmpty) { history }
                        if submittedQuery.isEmpty {
                            Text(selectedPlatform == .bilibili ? "在哔哩哔哩搜索歌曲、视频或创作者" :
                                    "在 \(selectedPlatform.displayName) 搜索歌曲")
                                .font(.subheadline).foregroundStyle(.secondary).padding(.top, 36)
                        } else {
                            resultsView
                        }
                    }
                }.scrollDismissesKeyboard(.immediately)
            }
            .background(theme.current.palette.background)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: selectedPlatform) { _, _ in triggerSearch(reset: true) }
            .onChange(of: keyword) { _, value in
                if value.trimmingCharacters(in: .whitespacesAndNewlines) != submittedQuery {
                    submittedQuery = ""
                    isSearching = false
                    searchTask?.cancel()
                    results = []
                    errorMessage = nil
                    hasMore = false
                }
            }
        }
    }

    private var resultsView: some View {
        let types = selectedPlatform == .bilibili ? ["歌曲", "视频", "创作者"] : ["歌曲", "歌单"]
        return LazyVStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(types, id: \.self) { type in
                    Label(type, systemImage: type == "歌曲" ? "music.note" : type == "视频" ? "video" : type == "创作者" ? "person" : "music.note.list")
                        .padding(.horizontal, 12).frame(height: 32)
                        .foregroundStyle(type == "歌曲" ? theme.current.accentColor : Color.secondary.opacity(0.6))
                        .background(theme.current.palette.surfaceContainerLow, in: Capsule())
                }
                Spacer()
            }.font(.subheadline).padding(.vertical, 8)
            ForEach(results) { song in
                SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                    player.play(song: song, in: results)
                }.padding(.vertical, 12)
            }
            if isSearching {
                ProgressView().padding()
            } else if errorMessage != nil {
                Text("处理搜索结果时出错")
                Button("重试") { triggerSearch(reset: results.isEmpty) }.padding()
            } else if results.isEmpty {
                Text("无搜索结果").padding()
            } else if hasMore {
                Button("加载更多") { triggerSearch(reset: false) }.padding()
            }
        }.padding(.horizontal)
    }

    private var history: some View {
        VStack(spacing: 8) {
            HStack {
                Text("搜索历史").font(.headline)
                Spacer()
                Button("清空") { library.clearSearchHistory() }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Array(library.searchHistory.prefix(15)), id: \.self) { item in
                        HStack {
                            Button(item) { keyword = item; triggerSearch(reset: true) }
                            Button { library.removeSearchQuery(item) } label: { Image(systemName: "xmark") }
                        }
                        .font(.subheadline).padding(.horizontal, 12).frame(height: 34)
                        .background(theme.current.palette.surfaceContainerLow, in: Capsule())
                    }
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal)
    }

    private func triggerSearch(reset: Bool) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        focused = false

        searchTask?.cancel()
        if reset {
            submittedQuery = trimmed
            currentPage = 0
            results = []
            errorMessage = nil
            library.addSearchQuery(trimmed)
        }

        let pageToLoad = currentPage + 1
        let platform = selectedPlatform
        isSearching = true

        searchTask = Task { @MainActor in
            do {
                let fetched = try await searchClient.search(platform: platform, keyword: trimmed, page: pageToLoad)
                if Task.isCancelled { return }
                var ids = Set(results.map(\.id))
                let additions = fetched.filter { ids.insert($0.id).inserted }
                results.append(contentsOf: additions)
                currentPage = pageToLoad
                hasMore = !additions.isEmpty
                errorMessage = nil
            } catch {
                if Task.isCancelled { return }
                errorMessage = error.localizedDescription
            }
            isSearching = false
        }
    }
}
