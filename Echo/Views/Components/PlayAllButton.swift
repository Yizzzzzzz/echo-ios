import QuartzCore
import SwiftUI
import UIKit

enum PlayAllTitleFormatter {
    static func title(loadedCount: Int, totalCount: Int? = nil, isComplete: Bool = true) -> String {
        let loaded = max(0, loadedCount)
        if !isComplete, let total = totalCount, total > loaded {
            return "播放全部（\(loaded)/\(total) 首）"
        }
        return "播放全部（\(loaded) 首）"
    }
}

struct PlayAllTapGuard: Equatable, Sendable {
    static let defaultCooldown: TimeInterval = 0.45

    private(set) var lastTriggeredAt: TimeInterval?

    mutating func shouldTrigger(
        now: TimeInterval,
        isEmpty: Bool,
        isLoading: Bool,
        cooldown: TimeInterval = defaultCooldown
    ) -> Bool {
        guard !isEmpty, !isLoading else { return false }
        if let last = lastTriggeredAt, now - last < cooldown {
            return false
        }
        lastTriggeredAt = now
        return true
    }
}

enum EchoPlaylistButtonTokens {
    /// 随机播放显式浅底深字配色，脱离 tint/.borderedProminent，在浅色/深色/各主题/封面取色下均高对比可读。
    static let shuffleBackground = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.85, green: 0.87, blue: 0.90, alpha: 1)
        }
        return UIColor(red: 0.90, green: 0.91, blue: 0.94, alpha: 1)
    })

    static let shuffleForeground = Color(red: 0.09, green: 0.10, blue: 0.13)
}

/// 歌单主按钮样式：显式深底 + 白图标白字，脱离系统 `.tint`/`.borderedProminent` 近白底问题。
struct EchoPlayAllPrimaryButtonStyle: ButtonStyle {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let bg = ThemeColorHelper.darkPlayAllBackground(accent: theme.accentColor)
        configuration.label
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(bg, in: Capsule(style: .continuous))
            .overlay {
                if colorScheme == .dark {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                }
            }
            .echoAccessibilityStroke(in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.82 : 1.0))
    }
}

/// 歌单次按钮样式（随机播放）：显式浅底深字，全外观/主题可读。
struct EchoShuffleSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(EchoPlaylistButtonTokens.shuffleForeground)
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .background(EchoPlaylistButtonTokens.shuffleBackground, in: Capsule(style: .continuous))
            .echoAccessibilityStroke(in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.82 : 1.0))
    }
}

extension ButtonStyle where Self == EchoPlayAllPrimaryButtonStyle {
    static var echoPlayAllPrimary: EchoPlayAllPrimaryButtonStyle {
        EchoPlayAllPrimaryButtonStyle()
    }
}

extension ButtonStyle where Self == EchoShuffleSecondaryButtonStyle {
    static var echoShuffleSecondary: EchoShuffleSecondaryButtonStyle {
        EchoShuffleSecondaryButtonStyle()
    }
}

/// 统一的歌单顶部「播放全部（N 首）+ 随机播放」操作栏：
/// 播放全部显式深底白图标白字，随机播放显式浅底深字，支持远程未全加载时显示「已加载/总数」。
@MainActor
struct PlaylistPlaybackActionBar: View {
    let songs: [Song]
    var totalCount: Int? = nil
    var isComplete: Bool = true
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var accessibilityLabelText: String? = nil

    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager

    @State private var tapGuard = PlayAllTapGuard()
    @State private var isCoolingDown = false
    @State private var cooldownTask: Task<Void, Never>?

    private var playAllTitle: String {
        PlayAllTitleFormatter.title(
            loadedCount: songs.count,
            totalCount: totalCount,
            isComplete: isComplete
        )
    }

    private var effectivelyDisabled: Bool {
        songs.isEmpty || isDisabled || isCoolingDown
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                playButton
                shuffleButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(spacing: 8) {
                playButton
                shuffleButton
            }
        }
        .onDisappear {
            cooldownTask?.cancel()
            cooldownTask = nil
            isCoolingDown = false
        }
    }

    private var playButton: some View {
        Button {
            triggerPlayAll()
        } label: {
            HStack(spacing: 6) {
                if isLoading && songs.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.semibold))
                }
                Text(playAllTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.echoPlayAllPrimary)
        .disabled(effectivelyDisabled)
        .accessibilityLabel(accessibilityLabelText ?? playAllTitle)
    }

    private var shuffleButton: some View {
        Button {
            triggerShuffle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "shuffle")
                    .font(.subheadline.weight(.semibold))
                Text("随机播放")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.echoShuffleSecondary)
        .disabled(effectivelyDisabled)
        .accessibilityLabel("随机播放")
    }

    private func triggerPlayAll() {
        let now = CACurrentMediaTime()
        guard tapGuard.shouldTrigger(now: now, isEmpty: songs.isEmpty, isLoading: isDisabled),
              let first = songs.first else {
            return
        }
        beginCooldown()
        EchoHaptics.impact(.light)
        playSelection(player, song: first, in: songs)
    }

    private func triggerShuffle() {
        let now = CACurrentMediaTime()
        guard tapGuard.shouldTrigger(now: now, isEmpty: songs.isEmpty, isLoading: isDisabled),
              let pick = songs.randomElement() else {
            return
        }
        beginCooldown()
        EchoHaptics.impact(.light)
        player.playMode = .shuffle
        playSelection(player, song: pick, in: songs)
    }

    private func beginCooldown() {
        isCoolingDown = true
        cooldownTask?.cancel()
        cooldownTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            isCoolingDown = false
        }
    }
}
