import SwiftUI

/// 播放模式切换动画策略与文案映射（纯值类型，便于单元测试）
struct PlayModeAnimationPolicy: Equatable, Sendable {
    static let toastDurationNanoseconds: UInt64 = 1_400_000_000

    let reduceMotion: Bool

    var usesSpring: Bool { !reduceMotion }
    var usesSymbolReplace: Bool { !reduceMotion }
    var usesToastMotionOffset: Bool { !reduceMotion }
    var usesMatchedGeometrySelection: Bool { !reduceMotion }

    var iconAnimation: Animation? {
        usesSpring ? .spring(response: 0.34, dampingFraction: 0.62) : nil
    }

    var selectionCapsuleAnimation: Animation? {
        usesSpring ? .spring(response: 0.32, dampingFraction: 0.72) : nil
    }

    var toastAppearAnimation: Animation? {
        usesSpring ? .spring(response: 0.34, dampingFraction: 0.76) : nil
    }

    var toastDismissAnimation: Animation? {
        usesSpring ? .easeOut(duration: 0.2) : nil
    }

    var popupOpenAnimation: Animation? {
        usesSpring ? .spring(response: 0.28, dampingFraction: 0.80) : nil
    }

    var popupCloseAnimation: Animation? {
        usesSpring ? .easeOut(duration: 0.14) : nil
    }

    static func modeTitle(for mode: PlayMode) -> String {
        mode.label
    }

    static func modeSymbol(for mode: PlayMode) -> String {
        mode.iconName
    }
}

/// 播放模式切换胶囊提示状态机：仅在 playMode 实际生效变更时触发，带 generation 防旧定时器误关闭。
struct PlayModeToastTracker: Equatable, Sendable {
    private(set) var activeMode: PlayMode? = nil
    private(set) var generation: UInt64 = 0
    private(set) var triggerCount: Int = 0

    /// 仅当新旧模式不同（即未被一起听权限拦截回滚）时返回本次展示的 generation。
    mutating func didCommitModeChange(from oldValue: PlayMode, to newValue: PlayMode) -> UInt64? {
        guard oldValue != newValue else { return nil }
        activeMode = newValue
        generation &+= 1
        triggerCount += 1
        return generation
    }

    @discardableResult
    mutating func autoDismiss(for expectedGeneration: UInt64) -> Bool {
        guard activeMode != nil, generation == expectedGeneration else { return false }
        activeMode = nil
        generation &+= 1
        return true
    }

    mutating func clear() {
        activeMode = nil
        generation &+= 1
    }
}

/// 统一播放模式切换按钮（竖屏/横屏/弹层共用）：支持 symbolEffect replace + spring 轻弹，尊重 reduceMotion。
@MainActor
struct PlayModeControlButton: View {
    let mode: PlayMode
    let isCompact: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseScale: CGFloat = 1.0
    @State private var pulseTask: Task<Void, Never>?

    var body: some View {
        let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
        Button(action: action) {
            Group {
                if policy.usesSymbolReplace {
                    Image(systemName: PlayModeAnimationPolicy.modeSymbol(for: mode))
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(systemName: PlayModeAnimationPolicy.modeSymbol(for: mode))
                        .contentTransition(.identity)
                }
            }
            .font(.system(size: isCompact ? 18 : 20, weight: .medium))
            .foregroundStyle(mode == .sequence ? Color.white.opacity(0.88) : Color.white)
            .scaleEffect(policy.usesSpring ? pulseScale : 1.0)
            .animation(policy.iconAnimation, value: mode)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PlayModeAnimationPolicy.modeTitle(for: mode))
        .onChange(of: mode, initial: false) { oldValue, newValue in
            guard oldValue != newValue else { return }
            guard PlayModeAnimationPolicy(reduceMotion: reduceMotion).usesSpring else {
                pulseTask?.cancel()
                pulseTask = nil
                pulseScale = 1.0
                return
            }
            pulseTask?.cancel()
            withAnimation(.spring(response: 0.22, dampingFraction: 0.52)) {
                pulseScale = 1.18
            }
            pulseTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.30, dampingFraction: 0.68)) {
                    pulseScale = 1.0
                }
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
            pulseScale = 1.0
        }
    }
}

/// 播放模式切换短暂飘字胶囊提示，尊重 reduceMotion（开启时静态切换无位移动画）。
@MainActor
struct PlayModeToastCapsule: View {
    let mode: PlayMode

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let policy = PlayModeAnimationPolicy(reduceMotion: reduceMotion)
        HStack(spacing: 8) {
            Group {
                if policy.usesSymbolReplace {
                    Image(systemName: PlayModeAnimationPolicy.modeSymbol(for: mode))
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(systemName: PlayModeAnimationPolicy.modeSymbol(for: mode))
                        .contentTransition(.identity)
                }
            }
            .font(.system(size: 14, weight: .semibold))

            Text(PlayModeAnimationPolicy.modeTitle(for: mode))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .playerDarkLiquidGlassCapsule(interactive: false)
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        .allowsHitTesting(false)
        .accessibilityLabel("播放模式：\(PlayModeAnimationPolicy.modeTitle(for: mode))")
    }
}
