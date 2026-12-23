import SwiftUI

@main
@MainActor
struct EchoApp: App {
    @StateObject private var themeManager = ThemeManager()
    @StateObject private var libraryStore = LibraryStore()
    @StateObject private var playerManager = AudioPlayerManager()
    @StateObject private var downloadStore = DownloadStore()
    @StateObject private var localMusicStore = LocalMusicStore()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(themeManager)
                .environmentObject(libraryStore)
                .environmentObject(playerManager)
                .environmentObject(downloadStore)
                .environmentObject(localMusicStore)
                .tint(themeManager.current.accentColor)
                .onAppear {
                    playerManager.attachLibraryStore(libraryStore)
                    playerManager.attachDownloadStore(downloadStore)
                    playerManager.attachLocalMusicStore(localMusicStore)
                }
        }
    }
}

@MainActor
private struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var selectedTab: Int = 0
    @State private var showFullPlayer: Bool = false

    @EnvironmentObject private var theme: ThemeManager
    private let labels = ["首页", "搜索", "我的"]

    var body: some View {
        let colors = theme.current.palette
        ZStack {
            colors.background.ignoresSafeArea()
            DiscoverView().tabVisibility(selectedTab == 0)
            SearchView().tabVisibility(selectedTab == 1)
            MineView().tabVisibility(selectedTab == 2)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            EchoGlassContainer(spacing: 6) {
                VStack(spacing: 6) {
                    if player.currentSong != nil {
                        MiniPlayerBar { showFullPlayer = true }
                    }
                    HStack(spacing: 0) {
                        ForEach(labels.indices, id: \.self) { index in
                            let active = selectedTab == index
                            Button {
                                withAnimation(.easeOut(duration: 0.22)) { selectedTab = index }
                            } label: {
                                VStack(spacing: 4) {
                                    TabGlyph(index: index, selected: active, tint: active ? colors.onSecondaryContainer : colors.onSurfaceVariant)
                                        .frame(width: 24, height: 24)
                                        .frame(width: 64, height: 32)
                                        .background {
                                            Capsule().fill(colors.secondaryContainer.opacity(active ? 0.72 : 0))
                                                .scaleEffect(x: active ? 1 : 0.6, y: 1)
                                        }
                                    Text(labels[index]).font(.caption.weight(active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? colors.onSecondaryContainer : colors.onSurfaceVariant)
                                .frame(maxWidth: .infinity, minHeight: 72)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .echoGlass(cornerRadius: 0)
                }
            }
        }
        .onChange(of: player.currentSong?.id) { _, id in
            if id == nil { showFullPlayer = false }
        }
        .fullScreenCover(isPresented: $showFullPlayer) { FullPlayerView() }
    }
}

private extension View {
    func tabVisibility(_ active: Bool) -> some View {
        opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
    }
}

// Material Home, Search and LibraryMusic use the same 24-point viewport.
private struct TabGlyph: View {
    let index: Int
    let selected: Bool
    let tint: Color

    var body: some View {
        Canvas { context, _ in
            let ink = GraphicsContext.Shading.color(tint)
            if index == 0 {
                var home = Path()
                home.move(to: CGPoint(x: 3, y: 11))
                for point in [CGPoint(x: 12, y: 3), CGPoint(x: 21, y: 11), CGPoint(x: 19, y: 11),
                              CGPoint(x: 19, y: 20), CGPoint(x: 14, y: 20), CGPoint(x: 14, y: 14),
                              CGPoint(x: 10, y: 14), CGPoint(x: 10, y: 20), CGPoint(x: 5, y: 20),
                              CGPoint(x: 5, y: 11)] { home.addLine(to: point) }
                home.closeSubpath()
                if selected { context.fill(home, with: ink) }
                else { context.stroke(home, with: ink, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round)) }
            } else if index == 1 {
                var search = Path(ellipseIn: CGRect(x: 4, y: 4, width: 11, height: 11))
                search.move(to: CGPoint(x: 14, y: 14))
                search.addLine(to: CGPoint(x: 20, y: 20))
                context.stroke(search, with: ink, style: StrokeStyle(lineWidth: selected ? 2.5 : 2, lineCap: .round))
            } else {
                var back = Path()
                back.move(to: CGPoint(x: 3, y: 7))
                back.addLine(to: CGPoint(x: 3, y: 21))
                back.addLine(to: CGPoint(x: 17, y: 21))
                context.stroke(back, with: ink, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                let front = Path(roundedRect: CGRect(x: 7, y: 3, width: 14, height: 14), cornerRadius: 1.5)
                if selected { context.fill(front, with: ink) }
                else { context.stroke(front, with: ink, lineWidth: 2) }
                if selected { context.blendMode = .destinationOut }
                context.fill(Path(ellipseIn: CGRect(x: 10, y: 10, width: 5, height: 5)), with: ink)
                context.fill(Path(CGRect(x: 13, y: 5, width: 2, height: 8)), with: ink)
                context.fill(Path(CGRect(x: 14, y: 5, width: 4, height: 2)), with: ink)
            }
        }
    }
}
