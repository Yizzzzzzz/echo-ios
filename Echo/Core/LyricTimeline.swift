import Foundation

enum LyricTimeline {
    // Positive offsets delay both the visual boundary and its seek target.
    static let timescale: Int32 = 1_000_000

    static func boundary(_ time: Double, offset: Double) -> Double {
        // Match CMTime precision so e.g. 0.1 + 0.2 activates at 0.3, even when paused.
        ((time + offset) * Double(timescale)).rounded() / Double(timescale)
    }

    static func lyricTime(at playbackTime: Double, offset: Double) -> Double {
        playbackTime - offset
    }

    static func boundaries(_ lines: [LyricLine], offset: Double) -> [Double] {
        var times = Set<Double>()
        for line in lines {
            times.insert(boundary(line.time, offset: offset))
            if line.isSubtitle == true, let end = line.endTime {
                times.insert(boundary(end, offset: offset))
            }
        }
        return times.filter { $0 > 0 && $0 * Double(timescale) < Double(Int64.max) }.sorted()
    }

    // Upper bound selects the last of simultaneous starts. Subtitle cues may
    // have distinct end times and gaps, unlike ordinary LRC lines.
    static func index(in lines: [LyricLine], at time: Double, offset: Double) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            if boundary(lines[mid].time, offset: offset) <= time { low = mid + 1 }
            else { high = mid }
        }
        guard low > 0 else { return nil }
        let index = low - 1
        guard lines[index].isSubtitle == true else { return index }
        var current = index
        while current >= 0, lines[current].time == lines[index].time {
            if let end = lines[current].endTime, time < boundary(end, offset: offset) { return current }
            current -= 1
        }
        return nil
    }
}

struct LyricScrollPolicy {
    private var lastChange: TimeInterval?
    private var lastHaptic: TimeInterval?

    static func shouldVibrate(after previous: TimeInterval?, now: TimeInterval) -> Bool {
        previous.map { now - $0 >= 0.1 } ?? true
    }

    static func shouldFollow(index: Int?, scrolling: Bool, hold: Int?) -> Bool {
        !scrolling && hold != (index ?? -1)
    }

    mutating func transition(from old: Int?, to new: Int?, now: TimeInterval) -> (duration: Double, haptic: Bool) {
        guard let new, old != new else { return (0, false) }
        let rapid = lastChange.map { now - $0 < 0.28 } ?? false
        lastChange = now
        guard let old, abs(old - new) == 1 else { return (0, false) }
        let haptic = Self.shouldVibrate(after: lastHaptic, now: now)
        if haptic { lastHaptic = now }
        return (rapid ? 0.10 : 0.20, haptic)
    }
}
