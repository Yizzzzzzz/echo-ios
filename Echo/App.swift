import SwiftUI

@main
@MainActor
struct EchoApp: App {
    @UIApplicationDelegateAdaptor(EchoAppDelegate.self) private var appDelegate
    @StateObject private var themeManager = ThemeManager()
    @StateObject private var libraryStore = LibraryStore()
    @StateObject private var playerManager = AudioPlayerManager()
    @StateObject private var downloadStore = DownloadStore()
    @StateObject private var localMusicStore = LocalMusicStore()
    @ObservedObject private var safeModeManager = CrashAndSafeModeManager.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var didRunAutoUpdateCheck = false
    @State private var availableUpdate: UpdateReleaseInfo?

    var body: some Scene {
        WindowGroup {
            Group {
                if safeModeManager.shouldEnterSafeMode {
                    SafeModeView()
                } else {
                    MainTabView()
                }
            }
            .environmentObject(themeManager)
            .environmentObject(libraryStore)
            .environmentObject(playerManager)
            .environmentObject(downloadStore)
            .environmentObject(localMusicStore)
            .tint(themeManager.accentColor)
            .preferredColorScheme(themeManager.colorSchemePreference.preferredColorScheme)
            .onAppear {
                safeModeManager.installHandlersAndEvaluateLaunch()
                playerManager.attachLibraryStore(libraryStore)
                playerManager.attachDownloadStore(downloadStore)
                playerManager.attachLocalMusicStore(localMusicStore)
                if !safeModeManager.shouldEnterSafeMode {
                    safeModeManager.markLaunchHealthy()
                    LogStore.shared.log("Echo 启动完成", level: .info, category: "App")
                    runAutoUpdateCheckIfNeeded()
                    CloudSyncAutoSync.shared.syncIfConfigured(library: libraryStore)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && !safeModeManager.shouldEnterSafeMode {
                    CloudSyncAutoSync.shared.syncIfConfigured(library: libraryStore)
                }
            }
            .onOpenURL { url in
                if url.isFileURL {
                    Task {
                        let report = await localMusicStore.importFiles([url])
                        if report.imported > 0, let first = localMusicStore.tracks.first {
                            LogStore.shared.log("已导入外部音频：\(first.song.title)", level: .info, category: "LocalMusic")
                            playerManager.play(song: first.song, in: localMusicStore.songs)
                        } else if report.duplicates > 0 {
                            LogStore.shared.log("外部音频已存在，跳过重复导入：\(url.lastPathComponent)", level: .info, category: "LocalMusic")
                        } else {
                            LogStore.shared.log("导入外部音频失败：\(url.lastPathComponent)", level: .error, category: "LocalMusic")
                        }
                    }
                } else {
                    AppDeepLinkRouter.shared.handleOpenURL(url)
                }
            }
            .alert(
                "发现新版本",
                isPresented: Binding(
                    get: { availableUpdate != nil },
                    set: { if !$0 { availableUpdate = nil } }
                ),
                presenting: availableUpdate
            ) { info in
                if let urlStr = info.url, let url = URL(string: urlStr) {
                    Button("前往下载") {
                        openURL(url)
                        availableUpdate = nil
                    }
                }
                Button("稍后", role: .cancel) {
                    availableUpdate = nil
                }
            } message: { info in
                Text("v\(info.version)\n\(info.notes)")
            }
        }
    }

    /// 158 启动时按配置自动检查更新（仅在开启开关且已配置更新源 URL 时执行）
    private func runAutoUpdateCheckIfNeeded() {
        guard !didRunAutoUpdateCheck else { return }
        didRunAutoUpdateCheck = true
        guard UserDefaults.standard.bool(forKey: UpdateCheckService.autoCheckKey) else { return }
        let feedURL = (UserDefaults.standard.string(forKey: UpdateCheckService.feedURLKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedURL.isEmpty else { return }
        Task {
            do {
                let info = try await UpdateCheckService().fetchRelease(from: feedURL)
                if SemanticVersion.isUpdateAvailable(current: UpdateCheckService.currentAppVersion, latest: info.version) {
                    availableUpdate = info
                    LogStore.shared.log("启动自动检查发现新版本：v\(info.version)", level: .info, category: "Update")
                }
            } catch {
                LogStore.shared.log("启动自动检查更新失败：\(error.localizedDescription)", level: .warning, category: "Update")
            }
        }
    }
}

private struct TabItemSpec {
    let index: Int
    let title: String
    let icon: String
    let activeIcon: String
}

@MainActor
private struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var router = AppDeepLinkRouter.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(EchoAppStorageKeys.onboardingCompleted) private var onboardingCompleted = false
    @AppStorage(EchoAppStorageKeys.hideHomeTab) private var hideHomeTab = false
    @State private var selectedTab: Int = EchoStartTab.resolveInitialTab()
    @State private var showFullPlayer: Bool = false

    private let tabs: [TabItemSpec] = [
        TabItemSpec(index: 0, title: "首页", icon: "house", activeIcon: "house.fill"),
        TabItemSpec(index: 1, title: "搜索", icon: "magnifyingglass", activeIcon: "magnifyingglass"),
        TabItemSpec(index: 2, title: "我的", icon: "person.crop.circle", activeIcon: "person.crop.circle.fill")
    ]

    private var visibleTabs: [TabItemSpec] {
        hideHomeTab ? tabs.filter { $0.index != 0 } : tabs
    }

    var body: some View {
        GeometryReader { geometry in
            let isWide = horizontalSizeClass == .regular || geometry.size.width > 700
            if isWide {
                wideLayout
            } else {
                compactLayout
            }
        }
        .fullScreenCover(isPresented: $showFullPlayer) { FullPlayerView() }
        .onChange(of: selectedTab) { _, newTab in
            UserDefaults.standard.set(newTab, forKey: EchoStartTab.lastTabKey)
        }
        .onChange(of: player.currentSong?.id) { _, id in
            if id == nil { showFullPlayer = false }
        }
        .fullScreenCover(isPresented: Binding(
            get: { !onboardingCompleted },
            set: { if !$0 { onboardingCompleted = true } }
        )) {
            OnboardingView {
                onboardingCompleted = true
            }
        }
        .onAppear {
            if hideHomeTab && selectedTab == 0 {
                selectedTab = 1
            }
            consumePendingShortcut()
        }
        .onChange(of: hideHomeTab) { _, hidden in
            if hidden && selectedTab == 0 {
                selectedTab = 1
            }
        }
        .onChange(of: router.pendingShortcut) { _, _ in
            consumePendingShortcut()
        }
        .alert(
            "一起听",
            isPresented: Binding(
                get: { router.pendingInvite != nil },
                set: { if !$0 { router.pendingInvite = nil } }
            ),
            presenting: router.pendingInvite
        ) { _ in
            Button("知道了", role: .cancel) {
                router.pendingInvite = nil
            }
        } message: { _ in
            Text("一起听功能以后再做，当前版本先保留入口。安卓端可正常使用一起听，iOS 端实现后将支持加入房间。")
        }
    }

    private func consumePendingShortcut() {
        guard let shortcut = router.pendingShortcut else { return }
        router.pendingShortcut = nil
        switch shortcut {
        case .continuePlaying:
            if player.currentSong != nil {
                player.resume()
            } else if let first = library.recentlyPlayed.first {
                player.play(song: first, in: library.recentlyPlayed)
            }
        case .search:
            selectedTab = 1
        case .mine:
            selectedTab = 2
        case .shuffleFavorites:
            if !library.favorites.isEmpty {
                player.playMode = .shuffle
                if let pick = library.favorites.randomElement() {
                    player.play(song: pick, in: library.favorites)
                }
            } else {
                selectedTab = 2
            }
        }
    }

    private var compactLayout: some View {
        tabContent
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if player.currentSong != nil {
                        MiniPlayerBar { showFullPlayer = true }
                    }
                    floatingCapsuleBar
                }
                .padding(.bottom, 6)
            }
    }

    private var wideLayout: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if player.currentSong != nil {
                        MiniPlayerBar { showFullPlayer = true }
                            .frame(maxWidth: 560)
                            .padding(.bottom, 10)
                    }
                }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var tabContent: some View {
        ZStack {
            AppBackgroundLayer()
            DiscoverView().tabVisibility(selectedTab == 0)
            SearchView(isActive: selectedTab == 1).tabVisibility(selectedTab == 1)
            MineView().tabVisibility(selectedTab == 2)
        }
    }

    private var floatingCapsuleBar: some View {
        let selectedFill = colorScheme == .dark ? Color.white.opacity(0.9) : Color.black.opacity(0.85)
        let selectedForeground: Color = colorScheme == .dark ? .black : .white

        return HStack(spacing: 4) {
            ForEach(visibleTabs, id: \.index) { item in
                let active = selectedTab == item.index
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        selectedTab = item.index
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: active ? item.activeIcon : item.icon)
                            .font(.system(size: 18, weight: active ? .semibold : .regular))
                        Text(item.title)
                            .font(.caption2.weight(active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? selectedForeground : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if active {
                            Capsule()
                                .fill(selectedFill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(5)
        .echoGlassCapsule()
        .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 4)
        .padding(.horizontal, 16)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Echo")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 8)

            ForEach(visibleTabs, id: \.index) { item in
                let active = selectedTab == item.index
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        selectedTab = item.index
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: active ? item.activeIcon : item.icon)
                            .font(.body.weight(active ? .semibold : .regular))
                            .frame(width: 24)
                        Text(item.title)
                            .font(.body.weight(active ? .semibold : .regular))
                        Spacer()
                    }
                    .foregroundStyle(active ? theme.accentColor : .primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        if active {
                            Capsule()
                                .fill(Color(.secondarySystemFill))
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(width: 220)
        .background(Color(.secondarySystemGroupedBackground).ignoresSafeArea())
    }
}

private extension View {
    func tabVisibility(_ active: Bool) -> some View {
        opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
    }
}
