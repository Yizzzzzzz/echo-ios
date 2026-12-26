import Foundation

/// Owned by the player on the main thread. Sampling never publishes a frame
/// to the player UI. Only the active sweep reads between samples.
final class LyricPlaybackClock {
    private var position = 0.0
    private var sampledAt = 0.0
    private var rate = 0.0
    private var horizon = 0.0
    private var removals: [() -> Void] = []
    private(set) var generation = 0

    func anchor(_ time: Double, rate: Double, horizon: Double = 0.25, now: Double = ProcessInfo.processInfo.systemUptime) {
        guard time.isFinite else { return }
        position = max(0, time)
        sampledAt = now
        self.horizon = horizon
        self.rate = rate.isFinite ? max(0, rate) : 0
    }

    // A lost renderer poll must not make lyrics run indefinitely. Normal
    // position reports arrive about once a second, at a fixed 1x rate.
    func rendererPosition(_ sample: Double?, stateChanged: Bool,
                          now: Double = ProcessInfo.processInfo.systemUptime) -> Double? {
        if let sample, sample.isFinite { return max(0, sample) }
        return stateChanged ? time(now: now) : nil
    }

    func anchorRenderer(_ time: Double, playing: Bool, now: Double = ProcessInfo.processInfo.systemUptime) {
        anchor(time, rate: playing ? 1 : 0, horizon: 2, now: now)
    }

    func time(now: Double = ProcessInfo.processInfo.systemUptime) -> Double {
        position + min(horizon, max(0, now - sampledAt)) * rate
    }

    func onReset(_ remove: @escaping () -> Void) { removals.append(remove) }

    func reset() {
        generation &+= 1
        for remove in removals { remove() }
        removals.removeAll()
    }

    deinit { reset() }
}
