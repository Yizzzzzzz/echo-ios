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
                ListenTogetherManager.shared.attachPlayer(playerManager)
                if !safeModeManager.shouldEnterSafeMode {
                    safeModeManager.markLaunchHealthy()
                    LogStore.shared.log("Echo 启动完成", level: .info, category: "App")
                }
            }
            .onOpenURL { url in
                AppDeepLinkRouter.shared.handleOpenURL(url)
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
    @State private var selectedTab: Int = EchoStartTab.resolveInitialTab()
    @State private var showFullPlayer: Bool = false

    private let tabs: [TabItemSpec] = [
        TabItemSpec(index: 0, title: "首页", icon: "house", activeIcon: "house.fill"),
        TabItemSpec(index: 1, title: "搜索", icon: "magnifyingglass", activeIcon: "magnifyingglass"),
        TabItemSpec(index: 2, title: "我的", icon: "person.crop.circle", activeIcon: "person.crop.circle.fill")
    ]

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
            consumePendingShortcut()
        }
        .onChange(of: router.pendingShortcut) { _, _ in
            consumePendingShortcut()
        }
        .alert(
            "加入一起听房间？",
            isPresented: Binding(
                get: { router.pendingInvite != nil },
                set: { if !$0 { router.pendingInvite = nil } }
            ),
            presenting: router.pendingInvite
        ) { invite in
            Button("取消", role: .cancel) {
                router.pendingInvite = nil
            }
            Button("加入房间") {
                router.pendingInvite = nil
                Task {
                    await ListenTogetherManager.shared.joinRoom(
                        roomId: invite.roomId,
                        joinSecret: invite.joinSecret,
                        overrideBaseUrl: invite.baseUrl
                    )
                }
            }
        } message: { invite in
            let inviterText = invite.inviterNickname.map { "邀请人：\($0)\n" } ?? ""
            let serverText = invite.baseUrl.map { "服务器：\($0)" } ?? "服务器：使用当前默认配置"
            Text("\(inviterText)房间号：\(invite.roomId)\n\(serverText)")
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
                EchoGlassContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        if player.currentSong != nil {
                            MiniPlayerBar { showFullPlayer = true }
                        }
                        floatingCapsuleBar
                    }
                    .padding(.bottom, 6)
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
            FloatingLyricsOverlay()
        }
    }

    private var floatingCapsuleBar: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.index) { item in
                let active = selectedTab == item.index
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        selectedTab = item.index
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: active ? item.activeIcon : item.icon)
                            .font(.system(size: 18, weight: active ? .semibold : .regular))
                        Text(item.title)
                            .font(.caption2.weight(active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? theme.accentColor : .secondary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 7)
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
        }
        .padding(5)
        .echoGlassCapsule()
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
        .padding(.horizontal, 24)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Echo")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 8)

            ForEach(tabs, id: \.index) { item in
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
