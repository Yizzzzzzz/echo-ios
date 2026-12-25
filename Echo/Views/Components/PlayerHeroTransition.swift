import SwiftUI

enum HeroAnchorID: Hashable {
    case mini, large, lyricsSmall
}

struct HeroCoverFrame: Equatable {
    let rect: CGRect
    let cornerRadius: CGFloat
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    func lerp(to end: Self, progress: Double) -> Self {
        let p = min(1, max(0, progress))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            a + (b - a) * CGFloat(p)
        }
        return Self(
            rect: CGRect(
                x: mix(rect.minX, end.rect.minX), y: mix(rect.minY, end.rect.minY),
                width: mix(rect.width, end.rect.width), height: mix(rect.height, end.rect.height)
            ),
            cornerRadius: mix(cornerRadius, end.cornerRadius),
            shadowOpacity: shadowOpacity + (end.shadowOpacity - shadowOpacity) * p,
            shadowRadius: mix(shadowRadius, end.shadowRadius),
            shadowY: mix(shadowY, end.shadowY)
        )
    }
}

struct HeroAnchorKey: PreferenceKey {
    static let defaultValue: [HeroAnchorID: HeroCoverFrame] = [:]

    static func reduce(value: inout [HeroAnchorID: HeroCoverFrame], nextValue: () -> [HeroAnchorID: HeroCoverFrame]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func heroAnchor(
        _ id: HeroAnchorID, cornerRadius: CGFloat, shadowOpacity: Double = 0,
        shadowRadius: CGFloat = 0, shadowY: CGFloat = 0, active: Bool = true
    ) -> some View {
        background {
            if active {
                GeometryReader { proxy in
                    let rect = proxy.frame(in: .global)
                    if !rect.isEmpty && !rect.isInfinite {
                        Color.clear.preference(key: HeroAnchorKey.self, value: [
                            id: HeroCoverFrame(
                                rect: rect, cornerRadius: cornerRadius, shadowOpacity: shadowOpacity,
                                shadowRadius: shadowRadius, shadowY: shadowY
                            )
                        ])
                    }
                }
            }
        }
    }
}

struct HeroCoverOverlay: View {
    let url: URL?
    let from: HeroCoverFrame
    let to: HeroCoverFrame
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let frame = from.lerp(to: to, progress: progress)
            SongArtworkView(url: url, cornerRadius: frame.cornerRadius)
                .frame(width: frame.rect.width, height: frame.rect.height)
                .shadow(color: .black.opacity(frame.shadowOpacity), radius: frame.shadowRadius, y: frame.shadowY)
                .position(x: frame.rect.midX - origin.x, y: frame.rect.midY - origin.y)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.identity)
        .transaction { $0.animation = nil }
    }
}

// 只对进度做插值，分段透明度需要在每一帧重新计算。
struct AnimatableProgressReader<Content: View>: View, Animatable {
    var progress: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        content(min(1, max(0, progress)))
    }
}

struct PlayerPresentation {
    let backgroundOpacity: Double
    let chromeOpacity: Double
    let chromeOffsetY: CGFloat
    let coverOpacity: Double
    let isTransitioning: Bool

    static let settled = PlayerPresentation(progress: 1, reduceMotion: false, isTransitioning: false)

    init(progress: Double, reduceMotion: Bool, isTransitioning: Bool = true) {
        let p = min(1, max(0, progress))
        self.isTransitioning = isTransitioning
        // 背景先到位，控件后半程才淡入上移；收起时顺序自动反转。
        backgroundOpacity = reduceMotion ? p : min(1, p / 0.45)
        chromeOpacity = reduceMotion ? p : max(0, (p - 0.5) / 0.5)
        chromeOffsetY = reduceMotion ? 0 : 14 * CGFloat(1 - chromeOpacity)
        coverOpacity = reduceMotion || !isTransitioning ? p : 0
    }
}

// 只供用户点播使用。播放队列同步更新后，沿用 MiniPlayer 的展开状态机。
struct PlaySelection {
    let expand: @MainActor () -> Void

    @MainActor
    func callAsFunction(_ player: AudioPlayerManager, song: Song, in songs: [Song]? = nil) {
        player.play(song: song, in: songs)
        expand()
    }
}

private enum PlaySelectionKey: EnvironmentKey {
    static let defaultValue = PlaySelection(expand: {})
}

extension EnvironmentValues {
    var playSelection: PlaySelection {
        get { self[PlaySelectionKey.self] }
        set { self[PlaySelectionKey.self] = newValue }
    }
}

extension View {
    func dismissOnSelection(_ dismiss: @escaping @MainActor () -> Void) -> some View {
        transformEnvironment(\.playSelection) { selection in
            let expand = selection.expand
            selection = PlaySelection {
                dismiss()
                expand()
            }
        }
    }
}
