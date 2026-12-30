import Foundation

/// Listener-side admission for asynchronous AVPlayer callbacks. A HOLD invalidates
/// an outstanding seek/preroll even if the next LOAD uses the same media URL.
struct LanPlaybackBarrier {
    enum Stage { case idle, loading, ready, arming, armed, committed, paused, failed }
    private(set) var stage = Stage.idle
    private(set) var revision: Int64 = -1
    private(set) var mediaId: String?
    private(set) var key: String?
    private(set) var position = 0.0

    mutating func hold(_ m: LanMessage) -> Bool {
        guard let rev = m.revision, rev >= revision else { return false }
        revision = rev
        stage = .idle
        // Late cover/lyric updates still belong to the paused item. A track
        // change can carry the previous media ID, so compare both identities.
        if m.mediaId != mediaId || m.track?.stableKey != key {
            mediaId = nil
            key = nil
        }
        return true
    }

    mutating func load(_ m: LanMessage) -> Bool {
        let paused = m.type == "LAN_PAUSED_STATE"
        guard let rev = m.revision, rev >= revision, paused || m.loadGeneration == rev,
              let resource = m.streamResource, resource.valid, let track = m.track,
              track.lanValid, (0...86_400).contains(m.trackTimeSeconds ?? 0) else { return false }
        revision = rev
        mediaId = resource.mediaId
        key = track.stableKey
        position = m.trackTimeSeconds ?? 0
        stage = paused ? .paused : .loading
        return true
    }

    mutating func ready(_ rev: Int64, synced: Bool) -> LanMessage? {
        guard stage == .loading, revision == rev, synced else { return nil }
        stage = .ready
        return LanMessage(type: "AUDIO_SOURCE_READY", mediaId: mediaId, loadGeneration: revision)
    }

    mutating func arm(_ m: LanMessage) -> Bool {
        guard stage == .ready, matches(m), m.loadGeneration == revision, m.mediaId == mediaId,
              m.scheduledAction?.type == "PLAY" else { return false }
        stage = .arming
        return true
    }

    mutating func outputReady(_ rev: Int64, latency: Double, nudge: Int) -> LanMessage? {
        guard stage == .arming, revision == rev else { return nil }
        stage = .armed
        return LanMessage(type: "LAN_OUTPUT_READY", mediaId: mediaId, revision: rev, loadGeneration: rev,
                          clientCompensationMs: max(0, latency + Double(nudge)), clientNudgeMs: Double(nudge))
    }

    private func matches(_ m: LanMessage) -> Bool {
        m.revision == revision && m.streamResource?.mediaId == mediaId && mediaId != nil &&
        m.scheduledAction?.audioSource == key && m.scheduledAction?.track?.stableKey == key &&
        m.scheduledAction?.trackTimeSeconds == position
    }

    mutating func schedule(_ m: LanMessage, synced: Bool) -> Bool {
        guard stage != .idle, let rev = m.revision, rev >= revision, let action = m.scheduledAction, m.serverTimeToExecute != nil,
              action.audioSource == key, m.streamResource?.mediaId == mediaId, mediaId != nil else { return false }
        // At the end of a non-repeating queue Android schedules a new PAUSE
        // revision at zero without another LOAD/READY exchange.
        if action.type == "PAUSE", synced, rev > revision, stage == .committed,
           action.track?.stableKey == key, action.trackTimeSeconds == 0 {
            revision = rev
            position = 0
            stage = .paused
            return true
        }
        if m.intent == "FALLBACK" && action.type == "PLAY" {
            guard (0...86_400).contains(action.trackTimeSeconds) else { return false }
            revision = rev
            position = action.trackTimeSeconds
        } else {
            guard synced && matches(m) else { return false }
            if action.type == "PAUSE" { stage = .paused; return true }
            guard action.type == "PLAY", stage == .armed, m.loadGeneration == rev else { return false }
        }
        stage = .committed
        return true
    }

    mutating func failed(_ code: String, reason: String? = nil) -> LanMessage? {
        guard mediaId != nil, stage != .idle, stage != .failed else { return nil }
        stage = .failed
        return LanMessage(type: "LAN_LOAD_FAILED", mediaId: mediaId, revision: revision, intent: reason,
                          loadGeneration: revision, code: code)
    }
}
