import Foundation

/// 单曲级律动 Tap 熔断状态机：每首曲目最多降级一次，避免重复重建音频链或循环重试。
struct AudioTapCircuitState: Equatable, Sendable {
    private(set) var songID: String?
    private(set) var downgradeCount: Int = 0
    private(set) var isDisabledForSong: Bool = false

    mutating func reset(for songID: String?) {
        // 切音质、同曲重试和单曲循环均可能重建播放项。
        guard self.songID != songID else { return }
        self.songID = songID
        self.downgradeCount = 0
        self.isDisabledForSong = false
    }

    /// 触发单曲熔断：首次调用返回 true 并锁定本曲不再挂载 tap；后续调用返回 false。
    @discardableResult
    mutating func tripOnce() -> Bool {
        guard !isDisabledForSong, downgradeCount == 0 else { return false }
        downgradeCount = 1
        isDisabledForSong = true
        return true
    }
}

/// 律动 Tap 生命周期与采样门控纯策略（便于单测覆盖，确保播放页显隐绝不触碰 audioMix）。
enum AudioTapLifecyclePolicy {
    static func shouldPreattachTap(
        reactiveSettingEnabled: Bool,
        isDisabledForSong: Bool,
        isCasting: Bool,
        isPlaylistURL: Bool
    ) -> Bool {
        reactiveSettingEnabled && !isDisabledForSong && !isCasting && !isPlaylistURL
    }

    static func shouldEnableSampling(
        reactiveSettingEnabled: Bool,
        uiSamplingWanted: Bool,
        isPlaying: Bool,
        isDisabledForSong: Bool,
        isCasting: Bool
    ) -> Bool {
        reactiveSettingEnabled && uiSamplingWanted && isPlaying && !isDisabledForSong && !isCasting
    }
}

/// The player clock and the tap can stall independently. Poll from a wall-clock
/// task, since neither periodic AVPlayer callbacks nor UI frames are guaranteed.
struct AudioTapWatchdog {
    enum Action: Equatable { case keep, detach, retryWithoutTap }

    private var position: TimeInterval
    private var lastProgress: TimeInterval
    private var lastSamples: TimeInterval
    private var samples: UInt64 = 0
    private var wasSampling = true

    init(position: TimeInterval, now: TimeInterval) {
        self.position = position
        lastProgress = now
        lastSamples = now
    }

    mutating func resetClock(position: TimeInterval, samples: UInt64, now: TimeInterval) {
        if position.isFinite { self.position = position }
        self.samples = samples
        lastProgress = now
        lastSamples = now
    }

    mutating func check(
        position: TimeInterval,
        samples: UInt64,
        failed: Bool,
        samplingActive: Bool = true,
        playing: Bool = true,
        now: TimeInterval
    ) -> Action {
        if !playing {
            // 预挂后可能在首次进入 playing 之前就报错。正常网络缓冲不计入超时。
            resetClock(position: position, samples: samples, now: now)
            wasSampling = false
            return failed ? .retryWithoutTap : .keep
        }
        if position.isFinite, !self.position.isFinite || abs(position - self.position) > 0.01 {
            self.position = position
            lastProgress = now
        }
        // 从首次观察到恢复采样开始计时，后台挂起和静默期均不占用三秒窗口。
        if !samplingActive || !wasSampling || samples != self.samples {
            self.samples = samples
            lastSamples = now
        }
        wasSampling = samplingActive
        if now - lastProgress >= 2 { return .retryWithoutTap }
        if failed { return .detach }
        if samplingActive && now - lastSamples >= 3 { return .detach }
        return .keep
    }
}
