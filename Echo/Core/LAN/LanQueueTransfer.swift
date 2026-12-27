import Foundation

// One assembler per socket. Acknowledge before decoding the final 2 MiB snapshot.
struct LanQueueAssembler {
    private var header: LanQueueChunk?
    private var parts = [Int: Data]()
    private var updated = 0.0
    private var completed: (String, Double)?
    private var expired: (String, Double)?

    mutating func expire(_ now: Double) {
        if let id = header?.transferId, now - updated >= 15_000 {
            expired = (id, now)
            reset()
        }
    }

    private mutating func reset() { header = nil; parts.removeAll() }

    mutating func accept(_ c: LanQueueChunk, now: Double, ack: (LanMessage) -> Void) throws -> LanMessage? {
        expire(now)
        guard let data = LanCodec.bytes(c) else { throw LanCodec.Failure.invalid }
        if let expired, expired.0 == c.transferId && now - expired.1 < 15_000 { throw LanCodec.Failure.timeout }
        let reply = LanMessage(type: "LAN_QUEUE_ACK", queueAck: LanQueueAck(transferId: c.transferId, index: c.index))
        if let completed, completed.0 == c.transferId && now - completed.1 < 15_000 { ack(reply); return nil }
        if header == nil { header = c }
        guard header?.transferId == c.transferId, header?.kind == c.kind, header?.byteLength == c.byteLength,
              parts[c.index] == nil || parts[c.index] == data else {
            reset()
            throw LanCodec.Failure.invalid
        }
        if parts[c.index] == nil { parts[c.index] = data; updated = now }
        ack(reply)
        guard parts.count == c.count else { return nil }
        defer { reset() }
        var payload = Data(capacity: c.byteLength)
        for i in 0..<c.count { if let part = parts[i] { payload.append(part) } }
        let message = try LanCodec.decode(payload, payload: true)
        guard message.type == "LAN_QUEUE_" + c.kind else { throw LanCodec.Failure.invalid }
        completed = (c.transferId, now)
        return message
    }
}

struct LanQueueSender {
    private var pending = [[LanMessage]]()
    private var waiting: LanQueueAck?
    private var deadline = 0.0
    private var nextAt = 0.0

    mutating func enqueue(_ frames: [LanMessage]) throws {
        if frames.first?.queueChunk?.kind == "STATE" || frames.first?.queueState != nil {
            pending = Array(pending.prefix(waiting == nil && nextAt == 0 ? 0 : 1))
        }
        guard pending.count < 32 else { throw LanCodec.Failure.limit }
        if !frames.isEmpty { pending.append(frames) }
    }

    @discardableResult
    mutating func acknowledge(_ ack: LanQueueAck, now: Double) -> Bool {
        guard ack == waiting, now < deadline else { return false }
        waiting = nil
        nextAt = now + 25
        return true
    }

    func retryAfter(now: Double) -> Double? {
        if waiting != nil { return max(0, deadline - now) }
        guard !pending.isEmpty, now < nextAt else { return nil }
        return nextAt - now
    }

    mutating func poll(_ now: Double) throws -> LanMessage? {
        if waiting != nil {
            if now >= deadline { throw LanCodec.Failure.timeout }
            return nil
        }
        guard !pending.isEmpty, now >= nextAt else { return nil }
        nextAt = 0
        let frame = pending[0].removeFirst()
        if pending[0].isEmpty { pending.removeFirst() }
        if let c = frame.queueChunk {
            waiting = LanQueueAck(transferId: c.transferId, index: c.index)
            deadline = now + 5000
        }
        return frame
    }
}
