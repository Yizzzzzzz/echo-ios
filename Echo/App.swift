import Foundation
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
    @ObservedObject private var coverColor = CoverColorStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var didRunAutoUpdateCheck = false
    @State private var didRunStartupSourceBootstrap = false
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
                if !safeModeManager.shouldEnterSafeMode {
                    safeModeManager.markLaunchHealthy()
                    LogStore.shared.log("Echo 启动完成", level: .info, category: "App")
                    if !didRunStartupSourceBootstrap {
                        didRunStartupSourceBootstrap = true
                        Task(priority: .utility) {
                            await LxScriptStore.shared.ensureDefaultSources()
                            await LxProbeCoordinator.shared.probeOnStartupIfNeeded()
                        }
                    }
                    runAutoUpdateCheckIfNeeded()
                    CloudSyncAutoSync.shared.syncIfConfigured(library: libraryStore)
                }
                coverColor.update(coverURL: currentCoverURL)
                themeManager.coverPalette = coverColor.palette
                prewarmPlayerBackdrop(for: currentCoverURL)
            }
            .onChange(of: currentCoverURL) { _, newURL in
                coverColor.update(coverURL: newURL)
                prewarmPlayerBackdrop(for: newURL)
            }
            .onChange(of: coverColor.palette) { _, newPalette in
                withAnimation(.easeInOut(duration: 0.6)) {
                    themeManager.coverPalette = newPalette
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    themeManager.applyColorSchemePreference()
                    if !safeModeManager.shouldEnterSafeMode {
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

    /// 预热当前封面原图、调色板与模糊背景图，打开/关闭播放器时零同步重渲染。
    private func prewarmPlayerBackdrop(for url: URL?) {
        guard let url else { return }
        let bg = BackgroundSettingsStore.shared
        if bg.backdrop.blurEnabled {
            PlayerBackdropImageCache.shared.prewarm(
                url: url,
                blurAmount: bg.coverBlurAmount,
                darken: bg.coverBlurDarken
            )
        } else {
            Task.detached(priority: .utility) {
                _ = await CoverImageCache.shared.image(for: url)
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

    @AppStorage(EchoAppStorageKeys.onboardingCompleted) private var onboardingCompleted = false
    @AppStorage(EchoAppStorageKeys.hideHomeTab) private var hideHomeTab = false
    @State private var selectedTab: Int = EchoStartTab.resolveInitialTab()
    private enum Phase { case collapsed, expanding, expanded, draggingCollapse, collapsing, restoring }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .collapsed
    @State private var progress = 0.0
    @State private var token = 0
    @State private var miniAnchor: HeroCoverFrame?
    @State private var playerAnchors: [HeroAnchorID: HeroCoverFrame] = [:]
    @State private var collapseAnchor: HeroAnchorID? = .large
    @State private var heroFrom: HeroCoverFrame?
    @State private var heroTo: HeroCoverFrame?
    @State private var useHeroCover = false
    private var transitioning: Bool { phase == .expanding || phase == .collapsing || phase == .restoring }
    private var heroActive: Bool { phase != .collapsed && phase != .expanded }

    private let tabs: [TabItemSpec] = [
        TabItemSpec(index: 0, title: "首页", icon: "house", activeIcon: "house.fill"),
        TabItemSpec(index: 1, title: "搜索", icon: "magnifyingglass", activeIcon: "magnifyingglass"),
        TabItemSpec(index: 2, title: "我的", icon: "person.crop.circle", activeIcon: "person.crop.circle.fill")
    ]

    private var visibleTabs: [TabItemSpec] {
        hideHomeTab ? tabs.filter { $0.index != 0 } : tabs
    }

    var body: some View {
        ZStack {
            GeometryReader { geometry in
                let isWide = horizontalSizeClass == .regular || geometry.size.width > 700
                if isWide {
                    wideLayout
                } else {
                    compactLayout
                }
            }
            .allowsHitTesting(phase == .collapsed)
            .accessibilityHidden(phase != .collapsed)

            if phase != .collapsed {
                playerLayer
                    .transition(.identity)
                    .zIndex(100)
            }
        }
        .overlay(alignment: .top) {
            if let notice = player.skipNotice {
                Text(notice)
                    .font(.subheadline)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
                    .allowsHitTesting(false)
            }
        }
        .environment(\.playSelection, PlaySelection(expand: expand))
        .onChange(of: selectedTab) { _, newTab in
            if hideHomeTab && newTab == 0 {
                selectedTab = 1
                return
            }
            UserDefaults.standard.set(newTab, forKey: EchoStartTab.lastTabKey)
        }
        .onChange(of: player.currentSong?.id) { _, id in
            if id == nil {
                token += 1
                phase = .collapsed
                progress = 0
                miniAnchor = nil
                playerAnchors = [:]
                collapseAnchor = .large
                heroFrom = nil
                heroTo = nil
                useHeroCover = false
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

    private var playerLayer: some View {
        AnimatableProgressReader(progress: progress) { p in
            let currentPresentation: PlayerPresentation = heroActive
                ? PlayerPresentation(
                    progress: p,
                    reduceMotion: reduceMotion,
                    useHeroCover: useHeroCover,
                    isTransitioning: transitioning,
                    isInteractiveDismiss: phase == .draggingCollapse,
                    // 展开时保持整屏满铺（覆盖顶部安全区，无上方空缺），由背景淡入与封面 Hero 驱动连续过渡；
                    // 收起/跟手退出保留向下缩小收进迷你播放器动画。
                    suppressSurfaceTransform: phase == .expanding
                )
                : .settled
            ZStack {
                FullPlayerView(
                    presentation: currentPresentation,
                    onCollapseAnchorChange: { collapseAnchor = $0 },
                    onInteractiveDismissChanged: updateInteractiveCollapse,
                    onInteractiveDismissEnded: finishInteractiveCollapse,
                    onDismiss: collapse
                )
                .allowsHitTesting(!transitioning)
                .accessibilityHidden(transitioning)

                if transitioning {
                    Color.clear.ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
                }
                if heroActive, useHeroCover, let heroFrom, let heroTo, let song = player.currentSong {
                    HeroCoverOverlay(url: library.displaySong(song).coverURL, from: heroFrom, to: heroTo, progress: p)
                }
            }
        }
        .onPreferenceChange(HeroAnchorKey.self) { anchors in
            if phase == .expanded || phase == .expanding {
                playerAnchors = anchors
            }
            if phase == .expanding, heroTo == nil, useHeroCover, let large = anchors[.large] {
                startExpansion(destination: large)
            }
        }
        .onAppear {
            if !useHeroCover {
                startExpansion(destination: nil)
            }
        }
    }

    private func expand() {
        guard phase == .collapsed, player.currentSong != nil else { return }
        token += 1
        let request = token
        heroFrom = miniAnchor
        collapseAnchor = .large
        useHeroCover = !reduceMotion && heroFrom != nil
        heroTo = nil
        phase = .expanding

        Task { @MainActor in
            // 每次使用当前布局的首帧锚点，避免复用沉浸模式、旋转或字体变化前的坐标。
            try? await Task.sleep(for: .milliseconds(50))
            guard token == request else { return }
            startExpansion(destination: nil)
        }
    }

    private func startExpansion(destination: HeroCoverFrame?) {
        // 目标进度一经写入，后续布局回报和超时任务都不能重复启动。
        guard phase == .expanding, progress == 0 else { return }
        heroTo = destination
        useHeroCover = useHeroCover && destination != nil
        animatePlayer(expanding: true)
    }

    private func collapse() {
        guard phase == .expanded else { return }
        token += 1
        heroFrom = miniAnchor
        heroTo = collapseAnchor.flatMap { playerAnchors[$0] }
        useHeroCover = !reduceMotion && heroFrom != nil && heroTo != nil
        phase = .collapsing
        animatePlayer(expanding: false)
    }

    private func updateInteractiveCollapse(_ dismissProgress: Double) {
        let clamped = dismissProgress.isFinite ? min(1, max(0, dismissProgress)) : 0
        if phase == .expanded {
            guard player.currentSong != nil else { return }
            token += 1
            heroFrom = miniAnchor
            heroTo = collapseAnchor.flatMap { playerAnchors[$0] }
            useHeroCover = !reduceMotion && heroFrom != nil && heroTo != nil
            phase = .draggingCollapse
        }
        guard phase == .draggingCollapse else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            progress = 1 - clamped
        }
    }

    private func finishInteractiveCollapse(commit: Bool) {
        if phase == .expanded {
            if commit { collapse() }
            return
        }
        guard phase == .draggingCollapse else { return }
        token += 1
        let request = token
        let target: Double = commit ? 0 : 1
        if abs(progress - target) < 0.0005 {
            progress = target
            phase = commit ? .collapsed : .expanded
            heroFrom = nil
            heroTo = nil
            useHeroCover = false
            if commit { playerAnchors = [:] }
            return
        }
        phase = commit ? .collapsing : .restoring
        let animation = commit
            ? PlayerTransitionCurves.collapse(reduceMotion: reduceMotion)
            : PlayerTransitionCurves.restore(reduceMotion: reduceMotion)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            progress = target
        } completion: {
            guard token == request else { return }
            phase = commit ? .collapsed : .expanded
            heroFrom = nil
            heroTo = nil
            useHeroCover = false
            if commit { playerAnchors = [:] }
        }
    }

    private func animatePlayer(expanding: Bool) {
        let request = token
        let animation = expanding
            ? PlayerTransitionCurves.expand(reduceMotion: reduceMotion)
            : PlayerTransitionCurves.collapse(reduceMotion: reduceMotion)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            progress = expanding ? 1 : 0
        } completion: {
            guard token == request else { return }
            phase = expanding ? .expanded : .collapsed
            heroFrom = nil
            heroTo = nil
            useHeroCover = false
            if !expanding { playerAnchors = [:] }
        }
    }

    // 在 Tab 或底部附件内部接收偏好值，避免依赖跨容器传播。
    private func miniPlayer(tab: Int? = nil, accessory: Bool = false) -> some View {
        let active = tab == nil || tab == selectedTab
        return AnimatableProgressReader(progress: progress) { p in
            let visible = phase == .collapsed || (phase == .expanding && heroTo == nil && useHeroCover)
            MiniPlayerBar(
                coverOpacity: visible ? 1 : (useHeroCover ? 0 : 1 - p),
                isAnchorActive: active,
                inBottomAccessory: accessory,
                onExpand: expand
            )
        }
        .onPreferenceChange(HeroAnchorKey.self) { anchors in
            if tab == nil || tab == selectedTab {
                miniAnchor = anchors[.mini]
            }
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
            TabView(selection: $selectedTab) {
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
        TabView(selection: $selectedTab) {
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

    private var wideLayout: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if player.currentSong != nil {
                        miniPlayer()
                            .frame(maxWidth: 560)
                            .padding(.bottom, 10)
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
        }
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
