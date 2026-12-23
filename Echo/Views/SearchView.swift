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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                platformTabs
                Divider()
                contentBody
            }
            .navigationTitle("搜索")
            .searchable(text: $keyword, prompt: "搜索歌曲、歌手、专辑")
            .onSubmit(of: .search) {
                triggerSearch(reset: true)
            }
            .onChange(of: selectedPlatform) { _, _ in
                if !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    triggerSearch(reset: true)
                }
            }
            .onChange(of: keyword) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != submittedQuery {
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

    private var platformTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Platform.searchOrder) { platform in
                    let isSelected = selectedPlatform == platform
                    Button {
                        selectedPlatform = platform
                    } label: {
                        Text(platform.displayName)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? theme.current.accentColor : Color.secondary.opacity(0.12),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty || submittedQuery.isEmpty {
            historySection
        } else if isSearching && results.isEmpty {
            VStack {
                Spacer()
                ProgressView("正在搜索 \(selectedPlatform.displayName)…")
                Spacer()
            }
        } else if let errorMessage, results.isEmpty {
            ContentUnavailableView(
                "搜索失败",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
        } else if results.isEmpty {
            ContentUnavailableView(
                "未找到结果",
                systemImage: "magnifyingglass",
                description: Text("尝试切换平台或更换关键词")
            )
        } else {
            List {
                ForEach(results) { song in
                    SongRowView(
                        song: song,
                        isCurrent: player.currentSong?.id == song.id
                    ) {
                        player.play(song: song, in: results)
                    }
                }

                if hasMore {
                    HStack {
                        Spacer()
                        if isSearching {
                            ProgressView()
                        } else {
                            Button("加载更多") {
                                triggerSearch(reset: false)
                            }
                            .tint(theme.current.accentColor)
                        }
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 76)
            }
        }
    }

    private var historySection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("搜索历史")
                        .font(.headline)
                    Spacer()
                    if !library.searchHistory.isEmpty {
                        Button("清空") {
                            library.clearSearchHistory()
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }

                if library.searchHistory.isEmpty {
                    Text("暂无搜索记录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(library.searchHistory, id: \.self) { item in
                            HStack {
                                Button {
                                    keyword = item
                                    triggerSearch(reset: true)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(item)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    library.removeSearchQuery(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func triggerSearch(reset: Bool) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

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
