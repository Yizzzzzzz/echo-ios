import Foundation

/// Occurrences have their own base-36 IDs. Never use the song key as a row ID.
struct LanRoomQueue {
    private(set) var state = LanQueueState()
    private var sequence = 0
    private var restore: [String] = []
    var current: LanQueueEntry? { state.entries.first { $0.id == state.currentId } }

    struct Rejection: Error {
        let code: String
        init(_ code: String) { self.code = code }
    }
    enum Effect { case none, pause, select, play, clear }

    func next(_ placement: String, natural: Bool = false) -> LanQueueEntry? {
        guard let i = state.entries.firstIndex(where: { $0.id == state.currentId }) else { return nil }
        if natural && state.repeatMode == 1 { return state.entries[i] }
        let previous = placement == "previous"
        let index = i + (previous ? -1 : 1)
        if state.entries.indices.contains(index) { return state.entries[index] }
        guard state.repeatMode != 0 || placement == "next_force" else { return nil }
        return previous ? state.entries.last : state.entries.first
    }

    mutating func edit(_ edit: LanQueueEdit, host: Bool, allowed: Bool) throws -> Effect {
        guard host || (allowed && edit.type != "INITIAL") else { throw Rejection("DENIED") }
        guard edit.baseRevision >= 0, edit.baseRevision <= state.revision,
              !["INITIAL","REPLACE","REORDER"].contains(edit.type) || edit.baseRevision == state.revision else { throw Rejection("STALE") }
        guard (0...2).contains(edit.repeatMode ?? 0) else { throw Rejection("INVALID") }
        guard edit.tracks.count <= 2000, edit.ids.count <= 2000 else { throw Rejection("QUEUE_LIMIT") }
        let keys = Set(state.entries.map { $0.track.stableKey })
        for track in edit.tracks {
            guard track.lanValid, host || !["local","subsonic"].contains(track.channelId) || keys.contains(track.stableKey)
            else { throw Rejection("SOURCE") }
        }
        var copy = self
        let effect = try copy.mutate(edit)
        copy.state.revision += 1
        guard (try? LanCodec.encode(LanMessage(type: "LAN_QUEUE_STATE", queueState: copy.state), payload: true)) != nil
        else { throw Rejection("QUEUE_LIMIT") }
        self = copy
        return effect
    }

    private mutating func entry(_ track: LTWTrack) -> LanQueueEntry {
        sequence += 1
        return LanQueueEntry(id: String(sequence, radix: 36), track: track)
    }

    private mutating func shuffle() {
        restore = state.entries.map(\.id)
        let id = state.currentId
        state.entries = state.entries.filter { $0.id == id } + state.entries.filter { $0.id != id }.shuffled()
    }

    private mutating func mutate(_ e: LanQueueEdit) throws -> Effect {
        let tracks = e.tracks.map(\.lanClean)
        let before = state
        let old = before.entries
        let currentIndex = old.firstIndex { $0.id == before.currentId } ?? 0
        var play = false
        switch e.type {
        case "INITIAL", "REPLACE":
            guard e.type != "INITIAL" || before.revision == 0 else { throw Rejection("INVALID") }
            let index = e.currentIndex ?? (tracks.isEmpty ? -1 : 0)
            guard tracks.isEmpty ? index == -1 : tracks.indices.contains(index) else { throw Rejection("INVALID") }
            var available = Dictionary(grouping: old.reversed(), by: { $0.track.stableKey })
            var entries: [LanQueueEntry] = []
            for track in tracks {
                if var retained = available[track.stableKey]?.popLast() {
                    retained.track = track
                    entries.append(retained)
                } else { entries.append(entry(track)) }
            }
            state.entries = entries
            state.currentId = entries.isEmpty ? nil : entries[index].id
            state.repeatMode = e.repeatMode ?? before.repeatMode
            state.shuffleEnabled = e.shuffleEnabled ?? before.shuffleEnabled
            restore = []
            if e.type == "INITIAL" { return .none }
            if state.shuffleEnabled { shuffle() }
            play = true
        case "SELECT":
            guard let row = old.first(where: { $0.id == e.targetId }) else { throw Rejection("STALE") }
            state.currentId = row.id
            play = true
        case "STEP":
            guard let p = e.placement, ["next","previous","next_force"].contains(p) else { throw Rejection("INVALID") }
            guard let row = next(p) else { return .pause }
            state.currentId = row.id
            play = true
        case "INSERT", "REPLACE_CURRENT":
            guard tracks.count == 1, let track = tracks.first else { throw Rejection("INVALID") }
            let match = old.first { $0.track.stableKey == track.stableKey }
            var row = match ?? entry(track)
            row.track = track
            state.entries.removeAll { $0.id == row.id }
            if e.type == "INSERT" {
                guard e.placement == "next" || e.placement == "end" else { throw Rejection("INVALID") }
                if e.placement == "next", row.id == state.currentId { state = before; return .none }
                let index = state.entries.firstIndex { $0.id == before.currentId }
                if e.placement == "next", let index { state.entries.insert(row, at: index + 1) }
                else { state.entries.append(row) }
                if old.isEmpty { state.currentId = row.id; play = true }
            } else {
                if let index = state.entries.firstIndex(where: { $0.id == before.currentId }) { state.entries[index] = row }
                else { state.entries.insert(row, at: min(currentIndex, state.entries.count)) }
                state.currentId = row.id
                play = true
            }
        case "MOVE":
            guard let row = old.first(where: { $0.id == e.targetId }) else { throw Rejection("STALE") }
            state.entries.removeAll { $0.id == row.id }
            switch e.placement {
            case "end": state.entries.append(row)
            case "prepend": state.entries.insert(row, at: 0)
            case "before", "after":
                if row.id == e.anchorId { state = before; return .none }
                guard let i = state.entries.firstIndex(where: { $0.id == e.anchorId }) else { throw Rejection("STALE") }
                state.entries.insert(row, at: i + (e.placement == "after" ? 1 : 0))
            default: throw Rejection("STALE")
            }
        case "REMOVE":
            let ids = Set(e.ids)
            state.entries = old.filter { !ids.contains($0.id) }
            if let id = state.currentId, ids.contains(id) {
                let slot = old.prefix(currentIndex).filter { !ids.contains($0.id) }.count
                state.currentId = state.entries.isEmpty ? nil : state.entries[min(slot, state.entries.count - 1)].id
            }
        case "MODE", "REORDER":
            let rows = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            if e.type == "REORDER" {
                guard e.ids.count == old.count, Set(e.ids) == Set(rows.keys) else { throw Rejection("STALE") }
                state.entries = e.ids.compactMap { rows[$0] }
            } else {
                state.repeatMode = e.repeatMode ?? before.repeatMode
                if let enabled = e.shuffleEnabled, enabled != before.shuffleEnabled {
                    state.shuffleEnabled = enabled
                    if enabled { shuffle() }
                    else {
                        let ids = Set(restore)
                        state.entries = restore.compactMap { rows[$0] } + old.filter { !ids.contains($0.id) }
                        restore = []
                    }
                }
            }
        default: throw Rejection("INVALID")
        }
        if state.entries.isEmpty { return .clear }
        if play { return .play }
        return before.currentId == state.currentId ? .none : .select
    }
}
