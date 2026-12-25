import QuartzCore
import SwiftUI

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

enum PlayAllButtonStyle {
    case icon
    case bar
}

/// 统一的“播放全部”组件：支持卡片外置播放按钮与列表顶部播放栏，
/// 内置空列表/加载中禁用以及防连点去抖。
@MainActor
struct PlayAllButton: View {
    let songs: [Song]
    var style: PlayAllButtonStyle = .bar
    var title: String = "播放全部"
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var accessibilityLabelText: String = "播放全部"

    @Environment(\.playSelection) private var playSelection
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @State private var tapGuard = PlayAllTapGuard()
    @State private var isCoolingDown = false
    @State private var cooldownTask: Task<Void, Never>?

    private var effectivelyDisabled: Bool {
        songs.isEmpty || isLoading || isDisabled || isCoolingDown
    }

    var body: some View {
        Button {
            triggerPlayAll()
        } label: {
            switch style {
            case .icon:
                iconLabel
            case .bar:
                barLabel
            }
        }
        .buttonStyle(.plain)
        .disabled(effectivelyDisabled)
        .accessibilityLabel(accessibilityLabelText)
        .onDisappear {
            cooldownTask?.cancel()
            cooldownTask = nil
            isCoolingDown = false
        }
    }

    private var iconLabel: some View {
        ZStack {
            Circle()
                .fill(theme.accentColor.opacity(effectivelyDisabled ? 0.08 : 0.16))
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .tint(theme.accentColor)
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(effectivelyDisabled ? Color.secondary.opacity(0.55) : theme.accentColor)
                    .offset(x: 1)
            }
        }
        .frame(width: 34, height: 34)
        .contentShape(Circle())
    }

    private var barLabel: some View {
        HStack(spacing: 10) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(effectivelyDisabled ? Color.secondary.opacity(0.5) : theme.accentColor)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(effectivelyDisabled ? .secondary : .primary)
            Spacer(minLength: 8)
            Text(isLoading ? "加载中…" : "\(songs.count) 首")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func triggerPlayAll() {
        let now = CACurrentMediaTime()
        guard tapGuard.shouldTrigger(now: now, isEmpty: songs.isEmpty, isLoading: isLoading || isDisabled),
              let first = songs.first else {
            return
        }
        isCoolingDown = true
        cooldownTask?.cancel()
        cooldownTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            isCoolingDown = false
        }
        EchoHaptics.impact(.light)
        playSelection(player, song: first, in: songs)
    }
}
