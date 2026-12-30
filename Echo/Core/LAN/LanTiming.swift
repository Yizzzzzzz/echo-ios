import Foundation

/// All timestamps are monotonic host clock milliseconds. Media positions are seconds.
struct LanNtpEstimator {
    private struct Probe {
        let group: Int
        let sent, arrived, rtt, offset: Double
    }
    private var samples: [Probe] = []
    private var first: Probe?
    private(set) var offset = 0.0
    private(set) var rtt = 0.0
    var synced: Bool { samples.count == 16 }

    @discardableResult
    mutating func response(_ m: LanMessage, received: Double) -> Bool {
        guard let group = m.probeGroupId, let t0 = m.t0, let t1 = m.t1, let t2 = m.t2, t2 >= t1 else { return false }
        let probe = Probe(group: group, sent: t0, arrived: t1, rtt: (received - t0) - (t2 - t1),
                          offset: ((t1 - t0) + (t2 - received)) / 2)
        guard probe.rtt.isFinite, probe.offset.isFinite else { return false }
        if m.probeGroupIndex == 0 { first = probe; return false }
        guard m.probeGroupIndex == 1, let a = first, a.group == group else { return false }
        first = nil
        guard abs((t1 - a.arrived) - (t0 - a.sent)) <= 5 else { return false }
        let best = a.rtt <= probe.rtt ? a : probe
        guard best.rtt >= 0 else { return false }
        if synced { samples.removeFirst() }
        samples.append(best)
        offset = samples.min { $0.rtt < $1.rtt }?.offset ?? 0
        rtt = samples.enumerated().reduce(0.0) { $0 + ($1.element.rtt - $0) / Double($1.offset + 1) }
        return true
    }
}

enum LanSchedule {
    static func executionDelay(rtt: Double, compensation: Double, committed: Bool) -> Double {
        let delay = max(min(3000, max(400, rtt * 1.5 + 200)), compensation + 200)
        return committed ? max(delay, 1000, compensation + 600) : delay
    }

    static func position(_ plan: LanPlayback, now: Double) -> Double {
        plan.positionSeconds + (plan.playing ? max(0, now - plan.executeAtMs) / 1000 : 0)
    }

    static func play(now: Double, offset: Double, nudge: Int, lead: Double, target: Double,
                     position: Double) -> (hostTime: Double, position: Double) {
        let raw = target - (now + offset)
        let wait = max(0, raw - Double(nudge) - lead)
        if wait >= 50 { return (now + wait, position) }
        if raw >= 50 { return (now, position) }
        let retry = 250 - max(0, raw)
        return (now + retry, max(0, position + (retry - raw) / 1000))
    }
}

struct LanPeerLiveness {
    enum Status { case healthy, probe, expired }
    let silence: Double
    private var probeAt: Double?
    private var checkedAt = -Double.infinity
    init(silence: Double) { self.silence = silence }

    mutating func check(now: Double, last: Double) -> Status {
        defer { checkedAt = now }
        if now - last <= silence { probeAt = nil; return .healthy }
        guard let sent = probeAt, now - checkedAt <= 5000 else { probeAt = now; return .probe }
        return now - sent >= 5000 ? .expired : .healthy
    }
}
