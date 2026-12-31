import Foundation
import Combine
import SwiftUI
import UIKit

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
    @ObservedObject private var coverColor = CoverColorStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var didRunAutoUpdateCheck = false
    @State private var didRunStartupSourceBootstrap = false
    @State private var sourceRetryScheduled = false
    @State private var availableUpdate: UpdateReleaseInfo?

    private var currentCoverURL: URL? {
        guard let song = playerManager.currentSong else { return nil }
        return libraryStore.displaySong(song).coverURL
    }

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
            .environmentObject(playerManager.progress)
            .environmentObject(downloadStore)
            .environmentObject(localMusicStore)
            .tint(themeManager.accentColor)
            .onAppear {
                themeManager.applyColorSchemePreference()
                _ = NetworkPathObserver.shared
                safeModeManager.installHandlersAndEvaluateLaunch()
                playerManager.attachLibraryStore(libraryStore)
                playerManager.attachDownloadStore(downloadStore)
                playerManager.attachLocalMusicStore(localMusicStore)
                ListenTogetherManager.shared.attachPlayer(playerManager)
                LanListenTogetherManager.shared.attachPlayer(playerManager)
                if !safeModeManager.shouldEnterSafeMode {
                    safeModeManager.markLaunchHealthy()
                    LogStore.shared.log("Echo 启动完成", level: .info, category: "App")
                    startSourcesIfNeeded()
                    runAutoUpdateCheckIfNeeded()
                    CloudSyncAutoSync.shared.syncIfConfigured(library: libraryStore)
                }
                coverColor.update(coverURL: currentCoverURL)
                themeManager.coverPalette = coverColor.palette
                prewarmPlayerBackdrop(for: currentCoverURL)
            }
            .onChange(of: safeModeManager.shouldEnterSafeMode) { _, inSafeMode in
                if !inSafeMode { startSourcesIfNeeded() }
            }
            .onReceive(NetworkPathObserver.shared.$isConnected.removeDuplicates().dropFirst()) { connected in
                if connected { retrySourcesIfNeeded(.networkRecovered) }
            }
            .onChange(of: currentCoverURL) { _, newURL in
                coverColor.update(coverURL: newURL)
                prewarmPlayerBackdrop(for: newURL)
            }
            .onReceive(BackgroundSettingsStore.shared.$backdrop.removeDuplicates().receive(on: DispatchQueue.main)) { mode in
                if mode == .blur { prewarmPlayerBackdrop(for: currentCoverURL) }
            }
            .onChange(of: coverColor.palette) { _, newPalette in
                withAnimation(.easeInOut(duration: 0.6)) {
                    themeManager.coverPalette = newPalette
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { LanListenTogetherManager.shared.background() }
                if phase == .active {
                    ListenTogetherManager.shared.foreground()
                    LanListenTogetherManager.shared.foreground()
                    prewarmPlayerBackdrop(for: currentCoverURL)
                    themeManager.applyColorSchemePreference()
                    if !safeModeManager.shouldEnterSafeMode {
                        if NetworkPathObserver.shared.isConnected { retrySourcesIfNeeded(.foreground) }
                        CloudSyncAutoSync.shared.syncIfConfigured(library: libraryStore)
                    }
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

    private func startSourcesIfNeeded() {
        guard !didRunStartupSourceBootstrap, !safeModeManager.shouldEnterSafeMode else { return }
        didRunStartupSourceBootstrap = true
        Task(priority: .utility) { @MainActor in
            await LxScriptStore.shared.ensureDefaultSources(trigger: .startup)
            await LxProbeCoordinator.shared.probeOnStartupIfNeeded()
        }
    }

    private func retrySourcesIfNeeded(_ trigger: LxScriptStore.SeedTrigger) {
        guard didRunStartupSourceBootstrap, !safeModeManager.shouldEnterSafeMode,
              !sourceRetryScheduled else { return }
        let store = LxScriptStore.shared
        guard store.hasPendingDefaultSources, store.automaticRetryDelay != nil else { return }
        sourceRetryScheduled = true
        Task(priority: .utility) { @MainActor in
            let ready = await store.waitForAutomaticRetry()
            sourceRetryScheduled = false
            guard ready, !safeModeManager.shouldEnterSafeMode,
                  NetworkPathObserver.shared.isConnected else { return }
            await store.ensureDefaultSources(trigger: trigger)
            await LxProbeCoordinator.shared.probeOnStartupIfNeeded()
        }
    }

    /// 预热当前封面原图、调色板与模糊背景图，打开/关闭播放器时零同步重渲染。
    private func prewarmPlayerBackdrop(for url: URL?) {
        guard let url else { return }
        let bg = BackgroundSettingsStore.shared
        if bg.backdrop.blurEnabled {
            PlayerBackdropImageCache.shared.prewarm(
                url: url,
                blurAmount: bg.coverBlurAmount
            )
        } else {
            Task.detached(priority: .utility) {
                _ = await CoverImageCache.shared.image(for: url)
            }
        }
    }

    /// 158 启动时按配置自动检查更新（默认优先 Gitee Releases 主源，失败切三丰云备用源）
    private func runAutoUpdateCheckIfNeeded() {
        guard !didRunAutoUpdateCheck else { return }
        didRunAutoUpdateCheck = true
        guard UserDefaults.standard.bool(forKey: UpdateCheckService.autoCheckKey) else { return }
        let feedURL = (UserDefaults.standard.string(forKey: UpdateCheckService.feedURLKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let info = try await UpdateCheckService().checkForUpdate(customFeedURL: feedURL)
                if SemanticVersion.isUpdateAvailable(current: UpdateCheckService.currentAppVersion, latest: info.version) {
                    availableUpdate = info
                    LogStore.shared.log("启动自动检查发现新版本：v\(info.version)（来源：\(info.sourceName ?? "默认源")）", level: .info, category: "Update")
                }
            } catch {
                LogStore.shared.log("启动自动检查更新失败：\(error.localizedDescription)", level: .warning, category: "Update")
            }
        }
    }
}

struct PlayerTopToast: View {
    let message: String
    @ScaledMetric(relativeTo: .subheadline) private var inset: CGFloat = 18

    init(message: String) {
        self.message = message
    }

    static func visibleMessage(playerToast: String?, skipNotice: String?) -> String? {
        playerToast ?? skipNotice
    }

    var body: some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .padding(.horizontal, inset)
            .padding(.vertical, 10)
            .echoGlassCapsule(fallback: .regular)
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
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
    @State private var showInvitationRoom = false
    @ObservedObject private var router = AppDeepLinkRouter.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AppStorage(EchoAppStorageKeys.onboardingCompleted) private var onboardingCompleted = false
    @AppStorage(EchoAppStorageKeys.hideHomeTab) private var hideHomeTab = false
    @AppStorage(EchoAppStorageKeys.allowLandscapeRotation) private var allowLandscapeRotation = true
    @State private var selectedTab: Int = EchoStartTab.resolveInitialTab()
    @State private var lastNonSettingsTab: Int = EchoStartTab.resolveInitialTab()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var playerOverlay = PlayerOverlayCoordinator()

    private let tabs: [TabItemSpec] = [
        TabItemSpec(index: 0, title: "首页", icon: "house", activeIcon: "house.fill"),
        TabItemSpec(index: 1, title: "搜索", icon: "magnifyingglass", activeIcon: "magnifyingglass"),
        TabItemSpec(index: 2, title: "我的", icon: "person.crop.circle", activeIcon: "person.crop.circle.fill")
    ]

    private var visibleTabs: [TabItemSpec] {
        hideHomeTab ? tabs.filter { $0.index != 0 } : tabs
    }

    private var sidebarTabs: [TabItemSpec] {
        visibleTabs + [
            TabItemSpec(
                index: AdaptiveLayoutMetrics.settingsTabIndex,
                title: "设置",
                icon: "gearshape",
                activeIcon: "gearshape.fill"
            )
        ]
    }

    private var compactTabSelection: Binding<Int> {
        Binding(
            get: {
                AdaptiveLayoutMetrics.resolvedSelection(
                    selectedTab: selectedTab,
                    lastNonSettingsTab: lastNonSettingsTab,
                    hasSidebar: false,
                    hideHome: hideHomeTab
                )
            },
            set: { selectedTab = $0 }
        )
    }

    private var currentCoverURL: URL? {
        player.currentSong.flatMap { library.displaySong($0).coverURL }
    }

    var body: some View {
        let notice = PlayerTopToast.visibleMessage(playerToast: player.playerToast, skipNotice: player.skipNotice)
        ZStack {
            GeometryReader { geometry in
                let metrics = AdaptiveLayoutMetrics(geometry, accessibilitySize: dynamicTypeSize.isAccessibilitySize)
                let hasSidebar = metrics.sidebarWidth > 0
                Group {
                    if hasSidebar {
                        wideLayout(metrics)
                            .environment(\.compactSidebar, metrics.compactChrome)
                    } else {
                        compactLayout
                    }
                }
                .onChange(of: hasSidebar) { _, visible in
                    let resolved = AdaptiveLayoutMetrics.resolvedSelection(
                        selectedTab: selectedTab,
                        lastNonSettingsTab: lastNonSettingsTab,
                        hasSidebar: visible,
                        hideHome: hideHomeTab
                    )
                    if resolved != selectedTab {
                        selectedTab = resolved
                    }
                }
            }
            .allowsHitTesting(!playerOverlay.isPresented)
            .accessibilityHidden(playerOverlay.isPresented)

            if playerOverlay.isPresented {
                PlayerOverlayHostView(coordinator: playerOverlay)
                    .transition(.identity)
                    .zIndex(100)
            }
        }
        .overlay(alignment: .top) {
            // 最小钩子：在 PlayerTopToast 旁纵向排布自动偏移撤销条，避免重叠遮挡。
            VStack(spacing: 8) {
                if let notice {
                    PlayerTopToast(message: notice)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                NlaAutoOffsetUndoOverlay(nla: player.nla)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: notice)
        .environment(\.playSelection, PlaySelection(expand: expand))
        .onChange(of: selectedTab) { _, newTab in
            if hideHomeTab && newTab == 0 {
                selectedTab = 1
                return
            }
            if newTab != AdaptiveLayoutMetrics.settingsTabIndex {
                lastNonSettingsTab = newTab
                UserDefaults.standard.set(newTab, forKey: EchoStartTab.lastTabKey)
            }
        }
        .onChange(of: allowLandscapeRotation) { _, allowed in
            if !allowed && UIDevice.current.userInterfaceIdiom == .phone
                && selectedTab == AdaptiveLayoutMetrics.settingsTabIndex {
                selectedTab = AdaptiveLayoutMetrics.resolvedSelection(
                    selectedTab: selectedTab,
                    lastNonSettingsTab: lastNonSettingsTab,
                    hasSidebar: false,
                    hideHome: hideHomeTab
                )
            }
        }
        .onChange(of: player.currentSong?.id) { _, id in
            if id == nil {
                playerOverlay.resetToCollapsed()
            }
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
            selectedTab = AdaptiveLayoutMetrics.visibleSelection(selectedTab, hideHome: hideHomeTab)
            consumePendingShortcut()
        }
        .onChange(of: hideHomeTab) { _, hidden in
            selectedTab = AdaptiveLayoutMetrics.visibleSelection(selectedTab, hideHome: hidden)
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
        ) { invite in
            Button("加入房间") {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    showInvitationRoom = true
                    await ListenTogetherManager.shared.joinRoom(roomId: invite.roomId, joinSecret: invite.joinSecret,
                                                                overrideBaseUrl: invite.baseUrl)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { invite in
            Text("\(invite.inviterNickname ?? "好友") 邀请你加入房间 \(invite.roomId)\n服务器：\(invite.baseUrl ?? ListenTogetherManager.shared.effectiveBaseURL)")
        }
        .sheet(isPresented: $showInvitationRoom) {
            NavigationStack { ListenTogetherView(fromPlayer: true) }
        }
        .alert(
            "无法播放",
            isPresented: Binding(
                get: { player.playbackAlertMessage != nil },
                set: { if !$0 { player.dismissPlaybackAlert() } }
            ),
            presenting: player.playbackAlertMessage
        ) { _ in
            Button("知道了", role: .cancel) {
                player.dismissPlaybackAlert()
            }
        } message: { message in
            Text(message)
        }
    }

    private func expand() {
        playerOverlay.expand(
            coverURL: currentCoverURL,
            hasSong: player.currentSong != nil,
            reduceMotion: reduceMotion
        )
    }

    // 在 Tab 或底部附件内部接收偏好值，避免依赖跨容器传播。
    private func miniPlayer(tab: Int? = nil, accessory: Bool = false) -> some View {
        let active = tab == nil || tab == selectedTab
        return MiniPlayerCoverHostView(
            driver: playerOverlay.driver,
            isAnchorActive: active,
            inBottomAccessory: accessory,
            onExpand: expand,
            onMiniAnchorChange: { frame in
                playerOverlay.updateMiniAnchor(frame)
            }
        )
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
                    expand()
                }
            } else {
                selectedTab = 2
            }
        }
    }

    @ViewBuilder
    private var compactLayout: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            TabView(selection: compactTabSelection) {
                if !hideHomeTab {
                    Tab("首页", systemImage: "house", value: 0) {
                        compactTabPage { DiscoverView() }
                    }
                }
                Tab("搜索", systemImage: "magnifyingglass", value: 1) {
                    compactTabPage { SearchView(isActive: selectedTab == 1) }
                }
                Tab("我的", systemImage: "person.crop.circle", value: 2) {
                    compactTabPage { MineView() }
                }
            }
            .modifier(TabBarBottomAccessoryModifier(isEnabled: player.currentSong != nil) {
                miniPlayer(accessory: true)
            })
        } else {
            legacyCompactTabView
        }
        #else
        legacyCompactTabView
        #endif
    }

    private var legacyCompactTabView: some View {
        TabView(selection: compactTabSelection) {
            if !hideHomeTab {
                legacyCompactTabPage(tab: 0) { DiscoverView() }
                    .tabItem { Label("首页", systemImage: "house") }
                    .tag(0)
            }
            legacyCompactTabPage(tab: 1) { SearchView(isActive: selectedTab == 1) }
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(1)
            legacyCompactTabPage(tab: 2) { MineView() }
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(2)
        }
    }

    @ViewBuilder
    private func compactTabPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .background(EchoSurfaceTokens.level0.ignoresSafeArea())
            .contentMargins(.bottom, 16, for: .scrollContent)
    }

    @ViewBuilder
    private func legacyCompactTabPage<Content: View>(tab: Int, @ViewBuilder _ content: () -> Content) -> some View {
        compactTabPage(content)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if player.currentSong != nil {
                    miniPlayer(tab: tab)
                        .padding(.bottom, 8)
                }
            }
    }

    private func wideLayout(_ metrics: AdaptiveLayoutMetrics) -> some View {
        HStack(spacing: 0) {
            sidebar(metrics)
            Divider()
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if player.currentSong != nil {
                        miniPlayer()
                            .frame(maxWidth: 560)
                            .padding(.bottom, metrics.compactChrome ? 2 : 10)
                    }
                }
        }
        .background(EchoSurfaceTokens.level0.ignoresSafeArea())
    }

    private var tabContent: some View {
        ZStack {
            if !hideHomeTab {
                DiscoverView().tabVisibility(selectedTab == 0)
            }
            SearchView(isActive: selectedTab == 1).tabVisibility(selectedTab == 1)
            MineView().tabVisibility(selectedTab == 2)
            NavigationStack {
                SettingsView()
            }
            .tabVisibility(selectedTab == AdaptiveLayoutMetrics.settingsTabIndex)
        }
    }

    private func sidebar(_ metrics: AdaptiveLayoutMetrics) -> some View {
        let showsLabels = metrics.sidebarShowsLabels
        let compact = metrics.compactChrome
        return GeometryReader { railGeo in
            ScrollView(showsIndicators: false) {
                VStack(alignment: showsLabels ? .leading : .center, spacing: 8) {
                    ForEach(sidebarTabs, id: \.index) { item in
                        let active = selectedTab == item.index
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                selectedTab = item.index
                            }
                        } label: {
                            HStack(spacing: showsLabels ? (compact ? 8 : 12) : 0) {
                                Image(systemName: active ? item.activeIcon : item.icon)
                                    .font(.body.weight(active ? .semibold : .regular))
                                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                    .frame(width: compact ? 22 : 26)
                                if showsLabels {
                                    Text(item.title)
                                        .font((compact ? Font.subheadline : Font.body).weight(active ? .semibold : .regular))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                    Spacer(minLength: 0)
                                }
                            }
                            .foregroundStyle(active ? theme.accentColor : .primary)
                            .padding(.horizontal, showsLabels ? (compact ? 10 : 14) : 0)
                            .padding(.vertical, showsLabels ? (compact ? 8 : 10) : 0)
                            .frame(maxWidth: .infinity, minHeight: AdaptiveLayoutMetrics.minimumTarget)
                            .background {
                                if active {
                                    Capsule().fill(Color(.secondarySystemFill))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.horizontal, showsLabels ? (compact ? 8 : 12) : 8)
                .padding(.vertical, 8)
                .frame(minHeight: railGeo.size.height, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: metrics.sidebarWidth)
        .background(EchoSurfaceTokens.level1.ignoresSafeArea())
    }
}

#if compiler(>=6.2)
@available(iOS 26, *)
private struct TabBarBottomAccessoryModifier<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let accessory: () -> Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) {
                accessory()
            }
        } else if isEnabled {
            content.tabViewBottomAccessory {
                accessory()
            }
        } else {
            content
        }
    }
}
#endif

private extension View {
    func tabVisibility(_ active: Bool) -> some View {
        opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
    }
}

/// 播放器覆盖层宿主：仅订阅低频 `coordinator.phase`，将高频 `driver` 透传给 GPU 变换叶视图与 HeroCoverOverlay，
/// 拖动手势期间绝不触发 MainTabView / FullPlayerView 全树重绘。
@MainActor
private struct PlayerOverlayHostView: View {
    @ObservedObject var coordinator: PlayerOverlayCoordinator
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentCoverURL: URL? {
        player.currentSong.flatMap { library.displaySong($0).coverURL }
    }

    var body: some View {
        ZStack {
            FullPlayerView(
                overlayPhase: coordinator.phase,
                transitionDriver: coordinator.driver,
                onCollapseAnchorChange: { coordinator.updateCollapseAnchor($0) },
                onInteractiveDismissChanged: { fraction in
                    coordinator.updateInteractiveCollapse(
                        fraction,
                        coverURL: currentCoverURL,
                        hasSong: player.currentSong != nil,
                        reduceMotion: reduceMotion
                    )
                },
                onInteractiveDismissEnded: { commit in
                    coordinator.finishInteractiveCollapse(
                        commit: commit,
                        coverURL: currentCoverURL,
                        reduceMotion: reduceMotion
                    )
                },
                onDismiss: {
                    coordinator.collapse(coverURL: currentCoverURL, reduceMotion: reduceMotion)
                }
            )
            .allowsHitTesting(!coordinator.isTransitioning)
            .accessibilityHidden(coordinator.isTransitioning)

            if coordinator.isTransitioning {
                Color.clear.ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            }

            PlayerHeroOverlayHost(
                driver: coordinator.driver,
                coverURL: currentCoverURL
            )
        }
        .onPreferenceChange(HeroAnchorKey.self) { anchors in
            coordinator.handlePlayerAnchors(anchors, reduceMotion: reduceMotion)
        }
        .onAppear {
            if !coordinator.driver.useHeroCover {
                coordinator.startExpansion(destination: nil, reduceMotion: reduceMotion)
            }
        }
    }
}

@MainActor
private struct PlayerHeroOverlayHost: View {
    @ObservedObject var driver: PlayerTransitionDriver
    let coverURL: URL?

    var body: some View {
        if driver.phase.heroActive, driver.useHeroCover,
           let from = driver.heroFrom, let to = driver.heroTo {
            AnimatableProgressReader(progress: driver.progress) { p in
                HeroCoverOverlay(
                    url: coverURL,
                    cachedImage: driver.heroCoverImage,
                    from: from,
                    to: to,
                    progress: p
                )
            }
        }
    }
}

@MainActor
private struct MiniPlayerCoverHostView: View {
    @ObservedObject var driver: PlayerTransitionDriver
    let isAnchorActive: Bool
    let inBottomAccessory: Bool
    let onExpand: () -> Void
    let onMiniAnchorChange: (HeroCoverFrame?) -> Void

    var body: some View {
        AnimatableProgressReader(progress: driver.progress) { p in
            let visible = driver.phase == .collapsed
                || (driver.phase == .expanding && driver.heroTo == nil && driver.useHeroCover)
            MiniPlayerBar(
                coverOpacity: visible ? 1 : (driver.useHeroCover ? 0 : 1 - p),
                isAnchorActive: isAnchorActive,
                inBottomAccessory: inBottomAccessory,
                onExpand: onExpand
            )
        }
        .onPreferenceChange(HeroAnchorKey.self) { anchors in
            if isAnchorActive {
                onMiniAnchorChange(anchors[.mini])
            }
        }
    }
}
