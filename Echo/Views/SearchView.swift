import SwiftUI

@MainActor
struct SearchView: View {
    var isActive: Bool = true
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @AppStorage(EchoAppStorageKeys.recordSearchHistory) private var recordHistory = true
    @AppStorage(EchoAppStorageKeys.searchAutoFocus) private var autoFocus = true

    @State private var keyword: String = ""
    @State private var selectedPlatform: Platform = Platform.searchOrder.first ?? .kugou
    @State private var results: [Song] = []
    @State private var submittedQuery = ""
    @State private var currentPage = 0
    @State private var isSearching: Bool = false
    @State private var hasMore: Bool = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var confirmingClearHistory = false

    private let searchClient = SearchClient()

    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索歌曲、歌手或专辑", text: $keyword)
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { triggerSearch(reset: true) }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .echoGlassCapsule()
                .padding(.horizontal)
                .padding(.top, 4)
                .padding(.bottom, 10)

                ScrollView {
                    LazyVStack(spacing: 14) {
                        EchoChips(items: Platform.searchOrder.map(\.displayName), selection: Binding(
                            get: { selectedPlatform.displayName },
                            set: { label in
                                if let platform = Platform.searchOrder.first(where: { $0.displayName == label }) {
                                    selectedPlatform = platform
                                }
                            }
                        ), platforms: true)

                        if recordHistory && !library.searchHistory.isEmpty && (focused || submittedQuery.isEmpty) {
                            historySection
                        }

                        if submittedQuery.isEmpty {
                            ContentUnavailableView(
                                "搜索音乐",
                                systemImage: "magnifyingglass",
                                description: Text(selectedPlatform == .bilibili
                                                  ? "在哔哩哔哩搜索歌曲、视频或创作者"
                                                  : "在 \(selectedPlatform.displayName) 搜索歌曲")
                            )
                            .padding(.top, 24)
                        } else {
                            resultsView
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                if isActive && autoFocus && submittedQuery.isEmpty {
                    focused = true
                }
            }
            .onChange(of: isActive) { _, active in
                if active && autoFocus && submittedQuery.isEmpty {
                    focused = true
                } else if !active {
                    focused = false
                }
            }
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
            .confirmationDialog("清空全部搜索历史？", isPresented: $confirmingClearHistory, titleVisibility: .visible) {
                Button("清空", role: .destructive) { library.clearSearchHistory() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var resultsView: some View {
        let types = selectedPlatform == .bilibili ? ["歌曲", "视频", "创作者"] : ["歌曲", "歌单"]
        return LazyVStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(types, id: \.self) { type in
                    Label(type, systemImage: type == "歌曲" ? "music.note" : type == "视频" ? "video" : type == "创作者" ? "person" : "music.note.list")
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .foregroundStyle(type == "歌曲" ? theme.current.accentColor : .secondary)
                        .background(Color(.secondarySystemFill), in: Capsule())
                }
                Spacer()
            }
            .font(.subheadline)
            .padding(.vertical, 6)

            if !results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, song in
                        SongRowView(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(song: song, in: results)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        if index + 1 < results.count {
                            Divider().padding(.leading, 74)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if isSearching {
                ProgressView().padding()
            } else if errorMessage != nil {
                VStack(spacing: 8) {
                    Text("处理搜索结果时出错")
                        .foregroundStyle(.secondary)
                    Button("重试") { triggerSearch(reset: results.isEmpty) }
                        .buttonStyle(.bordered)
                }
                .padding()
            } else if results.isEmpty {
                ContentUnavailableView.search(text: submittedQuery)
                    .padding(.top, 20)
            } else if hasMore {
                Button("加载更多") { triggerSearch(reset: false) }
                    .buttonStyle(.bordered)
                    .padding()
            }
        }
        .padding(.horizontal)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("搜索历史")
                    .font(.headline)
                Spacer()
                Button("清空") {
                    confirmingClearHistory = true
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(library.searchHistory, id: \.self) { item in
                        HStack(spacing: 6) {
                            Button(item) {
                                keyword = item
                                triggerSearch(reset: true)
                            }
                            .lineLimit(1)
                            Button {
                                library.removeSearchQuery(item)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("删除「\(item)」")
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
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
            if recordHistory {
                library.addSearchQuery(trimmed)
            }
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
