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
            .environmentObject(downloadStore)
            .environmentObject(localMusicStore)
            .tint(themeManager.accentColor)
            .preferredColorScheme(themeManager.colorSchemePreference.preferredColorScheme)
            .onAppear {
                _ = NetworkPathObserver.shared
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
                coverColor.update(coverURL: currentCoverURL)
                themeManager.coverPalette = coverColor.palette
            }
            .onChange(of: currentCoverURL) { _, newURL in
                coverColor.update(coverURL: newURL)
            }
            .onChange(of: coverColor.palette) { _, newPalette in
                withAnimation(.easeInOut(duration: 0.6)) {
                    themeManager.coverPalette = newPalette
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
    @Namespace private var playerCoverNamespace
    @Namespace private var tabGlassNamespace
    @State private var dragPosition: Double?
    @State private var previewVisibleIndex: Int?
    @State private var isPressingTabBar: Bool = false
    @State private var tabBarContentSize: CGSize = .zero
    @State private var tabHapticTrigger: Int = 0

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

            if showFullPlayer {
                FullPlayerView(
                    coverNamespace: playerCoverNamespace,
                    onDismiss: {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showFullPlayer = false
                        }
                    }
                )
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.96)),
                    removal: .opacity.combined(with: .scale(scale: 0.96))
                ))
                .zIndex(100)
            }
        }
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
                        MiniPlayerBar(coverNamespace: playerCoverNamespace, isExpanded: showFullPlayer) {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                showFullPlayer = true
                            }
                        }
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
                        MiniPlayerBar(coverNamespace: playerCoverNamespace, isExpanded: showFullPlayer) {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                showFullPlayer = true
                            }
                        }
                        .frame(maxWidth: 560)
                        .padding(.bottom, 10)
                    }
                }
        }
        .background((theme.coverPalette != nil ? Color.clear : Color(.systemGroupedBackground)).ignoresSafeArea())
    }

    private var tabContent: some View {
        ZStack {
            AppBackgroundLayer()
            DiscoverView().tabVisibility(selectedTab == 0)
            SearchView(isActive: selectedTab == 1).tabVisibility(selectedTab == 1)
            MineView().tabVisibility(selectedTab == 2)
        }
    }

    private var selectedVisiblePosition: Int {
        visibleTabs.firstIndex(where: { $0.index == selectedTab }) ?? 0
    }

    private func rubberBand(_ value: Double, min minVal: Double, max maxVal: Double, limit: Double = 0.22) -> Double {
        if value < minVal {
            let over = minVal - value
            return minVal - limit * (1 - exp(-over / limit))
        } else if value > maxVal {
            let over = value - maxVal
            return maxVal + limit * (1 - exp(-over / limit))
        }
        return value
    }

    private func selectTab(_ index: Int) {
        guard selectedTab != index else { return }
        tabHapticTrigger += 1
        withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
            selectedTab = index
        }
    }

    private var floatingCapsuleBar: some View {
        let selectedTint: Color = {
            if let cover = theme.coverPalette {
                return cover.primary.opacity(colorScheme == .dark ? 0.18 : 0.14)
            }
            return colorScheme == .dark ? Color.white.opacity(0.16) : Color.primary.opacity(0.10)
        }()
        let tabsList = visibleTabs
        let tabCount = max(tabsList.count, 1)
        let maxVisibleIndex = Double(max(tabCount - 1, 0))
        let activeVisibleIndex = previewVisibleIndex ?? selectedVisiblePosition
        let continuousPos = dragPosition ?? Double(selectedVisiblePosition)
        let segmentWidth = tabBarContentSize.width / CGFloat(tabCount)
        let pillHeight = tabBarContentSize.height
        let innerPadding: CGFloat = 5

        let dragGesture = DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard segmentWidth > 0, !tabsList.isEmpty else { return }
                let innerX = value.location.x - innerPadding
                let rawPos = Double(innerX / segmentWidth) - 0.5
                let damped = rubberBand(rawPos, min: 0, max: maxVisibleIndex)
                let nearest = min(max(Int(round(damped)), 0), tabCount - 1)

                if !isPressingTabBar {
                    if nearest != selectedVisiblePosition {
                        tabHapticTrigger += 1
                    }
                    previewVisibleIndex = nearest
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                        isPressingTabBar = true
                        dragPosition = damped
                    }
                } else if abs(value.translation.width) > 4 {
                    dragPosition = damped
                    if nearest != previewVisibleIndex {
                        previewVisibleIndex = nearest
                        tabHapticTrigger += 1
                    }
                }
            }
            .onEnded { value in
                guard segmentWidth > 0, !tabsList.isEmpty else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                        isPressingTabBar = false
                        dragPosition = nil
                        previewVisibleIndex = nil
                    }
                    return
                }
                let innerX = value.location.x - innerPadding
                let finalVisibleIndex: Int
                if abs(value.translation.width) <= 4 {
                    finalVisibleIndex = min(max(Int(floor(innerX / segmentWidth)), 0), tabCount - 1)
                } else {
                    let rawPos = Double(innerX / segmentWidth) - 0.5
                    let damped = rubberBand(rawPos, min: 0, max: maxVisibleIndex)
                    finalVisibleIndex = min(max(Int(round(damped)), 0), tabCount - 1)
                }

                let targetTab = tabsList[finalVisibleIndex].index
                if finalVisibleIndex != previewVisibleIndex && targetTab != selectedTab {
                    tabHapticTrigger += 1
                }

                withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                    selectedTab = targetTab
                    isPressingTabBar = false
                    dragPosition = nil
                    previewVisibleIndex = nil
                }
            }

        return EchoGlassContainer(spacing: 8) {
            ZStack(alignment: .leading) {
                if segmentWidth > 0 && pillHeight > 0 {
                    Color.clear
                        .frame(width: segmentWidth, height: pillHeight)
                        .echoTabHighlightGlass(
                            tint: selectedTint,
                            id: "tabHighlight",
                            namespace: tabGlassNamespace
                        )
                        .scaleEffect(isPressingTabBar ? 1.08 : 1.0)
                        .offset(x: CGFloat(continuousPos) * segmentWidth)
                        .animation(.spring(response: 0.35, dampingFraction: 0.78), value: selectedVisiblePosition)
                        .allowsHitTesting(false)
                }

                HStack(spacing: 0) {
                    ForEach(Array(tabsList.enumerated()), id: \.element.index) { visibleIdx, item in
                        let active = activeVisibleIndex == visibleIdx
                        VStack(spacing: 2) {
                            Image(systemName: active ? item.activeIcon : item.icon)
                                .font(.system(size: 18, weight: active ? .semibold : .regular))
                            Text(item.title)
                                .font(.caption2.weight(active ? .semibold : .medium))
                        }
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
                        .accessibilityAction {
                            selectTab(item.index)
                        }
                    }
                }
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { tabBarContentSize = proxy.size }
                            .onChange(of: proxy.size) { _, newSize in
                                tabBarContentSize = newSize
                            }
                    }
                )
            }
            .padding(innerPadding)
            .echoInteractiveGlassCapsule()
        }
        .contentShape(Capsule())
        .gesture(dragGesture)
        .scaleEffect(isPressingTabBar ? 1.015 : 1.0)
        .shadow(
            color: Color.black.opacity(isPressingTabBar ? 0.18 : 0.12),
            radius: isPressingTabBar ? 16 : 12,
            x: 0,
            y: isPressingTabBar ? 6 : 4
        )
        .animation(.spring(response: 0.35, dampingFraction: 0.78), value: isPressingTabBar)
        .sensoryFeedback(.selection, trigger: tabHapticTrigger)
        .onDisappear {
            isPressingTabBar = false
            dragPosition = nil
            previewVisibleIndex = nil
        }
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
