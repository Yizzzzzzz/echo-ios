import Foundation

/// The player clock and the tap can stall independently. Poll from a wall-clock
/// task, since neither periodic AVPlayer callbacks nor UI frames are guaranteed.
struct AudioTapWatchdog {
    enum Action { case keep, detach, retryWithoutTap }

    private var position: TimeInterval
    private var lastProgress: TimeInterval
    private var lastSamples: TimeInterval
    private var samples: UInt64 = 0

    init(position: TimeInterval, now: TimeInterval) {
        self.position = position
        lastProgress = now
        lastSamples = now
    }

    mutating func check(position: TimeInterval, samples: UInt64, failed: Bool, now: TimeInterval) -> Action {
        if position.isFinite, abs(position - self.position) > 0.01 {
            self.position = position
            lastProgress = now
        }
        if samples != self.samples {
            self.samples = samples
            lastSamples = now
        }
        if now - lastProgress >= 2 { return .retryWithoutTap }
        if failed || now - lastSamples >= 3 { return .detach }
        return .keep
    }
}
