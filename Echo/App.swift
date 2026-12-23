import SwiftUI

@main
@MainActor
struct EchoApp: App {
    @StateObject private var themeManager = ThemeManager()
    @StateObject private var libraryStore = LibraryStore()
    @StateObject private var playerManager = AudioPlayerManager()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(themeManager)
                .environmentObject(libraryStore)
                .environmentObject(playerManager)
                .tint(themeManager.current.accentColor)
                .preferredColorScheme(themeManager.current.preferredColorScheme)
                .onAppear {
                    playerManager.attachLibraryStore(libraryStore)
                }
        }
    }
}

@MainActor
private struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var selectedTab: Int = 0
    @State private var showFullPlayer: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                MineView()
                    .tabItem {
                        Label("我的", systemImage: "person.crop.circle")
                    }
                    .tag(0)

                SearchView()
                    .tabItem {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                    .tag(1)

                DiscoverView()
                    .tabItem {
                        Label("时光", systemImage: "clock")
                    }
                    .tag(2)
            }

            if player.currentSong != nil {
                MiniPlayerBar {
                    showFullPlayer = true
                }
                .padding(.bottom, 58)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: player.currentSong?.id) { _, id in
            if id == nil { showFullPlayer = false }
        }
        .fullScreenCover(isPresented: $showFullPlayer) {
            FullPlayerView()
        }
    }
}
