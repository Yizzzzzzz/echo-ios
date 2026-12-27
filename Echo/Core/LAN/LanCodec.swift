import Foundation

enum LanCodec {
    enum Failure: Error { case invalid, limit, timeout }
    static let version = 9
    static let frameLimit = 65_536
    static let queueLimit = 2_097_152
    static let chunkSize = 32_768

    static func digest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func encode(_ message: LanMessage, payload: Bool = false) throws -> Data {
        guard valid(message, payload: payload) else { throw Failure.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(message)
        guard data.count <= (payload ? queueLimit : frameLimit) else { throw Failure.limit }
        return data
    }

    static func decode(_ data: Data, payload: Bool = false) throws -> LanMessage {
        guard data.count <= (payload ? queueLimit : frameLimit) else { throw Failure.limit }
        let message = try JSONDecoder().decode(LanMessage.self, from: data)
        guard valid(message, payload: payload) else { throw Failure.invalid }
        return message
    }

    private static func valid(_ m: LanMessage, payload: Bool) -> Bool {
        if payload && (!["LAN_QUEUE_STATE", "LAN_QUEUE_EDIT"].contains(m.type) || m.queueChunk != nil || m.queueAck != nil) { return false }
        if let ack = m.queueAck, !transferID(ack.transferId) || !(0..<64).contains(ack.index) { return false }
        if let chunk = m.queueChunk, bytes(chunk) == nil { return false }
        if let state = m.queueState {
            let ids = state.entries.map(\.id)
            guard state.revision >= 0, (0...2).contains(state.repeatMode), ids.count <= 2000,
                  ids.allSatisfy(entryID), Set(ids).count == ids.count,
                  ids.isEmpty ? state.currentId == nil : ids.contains(state.currentId ?? "") else { return false }
        }
        if let edit = m.queueEdit {
            guard edit.baseRevision >= 0, (1...32).contains(edit.type.utf16.count),
                  edit.tracks.count <= 2000, edit.ids.count <= 2000,
                  (edit.ids + [edit.targetId, edit.anchorId].compactMap { $0 }).allSatisfy(entryID),
                  edit.requestId.map(requestID) != false else { return false }
        }
        if let result = m.queueEditResult {
            guard requestID(result.requestId), result.revision >= 0, (1...64).contains(result.code?.utf16.count ?? 1) else { return false }
        } else if m.type == "LAN_QUEUE_EDIT_RESULT" { return false }
        return true // JSONDecoder rejects non-finite floating point values.
    }

    private static func entryID(_ s: String) -> Bool {
        (1...13).contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
    }
    private static func requestID(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
    private static func transferID(_ s: String) -> Bool { requestID(s) && !s.contains("_") }

    static func bytes(_ c: LanQueueChunk) -> Data? {
        guard transferID(c.transferId), ["EDIT","STATE"].contains(c.kind),
              (1...queueLimit).contains(c.byteLength), c.count == (c.byteLength + chunkSize - 1) / chunkSize,
              (0..<c.count).contains(c.index), c.data.utf8.count <= 43_692,
              let bytes = Data(base64Encoded: c.data),
              bytes.count == min(chunkSize, c.byteLength - c.index * chunkSize) else { return nil }
        return bytes
    }

    static func frames(_ message: LanMessage) throws -> [LanMessage] {
        let payload = try encode(message, payload: true)
        if payload.count <= frameLimit { return [message] }
        let id = UUID().uuidString.lowercased()
        let count = (payload.count + chunkSize - 1) / chunkSize
        return (0..<count).map { index in
            let part = payload[(index * chunkSize)..<min(payload.count, (index + 1) * chunkSize)]
            let chunk = LanQueueChunk(transferId: id, kind: message.type == "LAN_QUEUE_STATE" ? "STATE" : "EDIT",
                                      index: index, count: count, byteLength: payload.count, data: part.base64EncodedString())
            return LanMessage(type: "LAN_QUEUE_CHUNK", queueChunk: chunk)
        }
    }
}

extension LanMessage {
    enum Admission { case apply, wait, stale }
    var referencesQueue: Bool {
        ["LAN_HOST_PLAY","LAN_ARM_PLAYBACK","SCHEDULED_ACTION","LAN_PAUSED_STATE"].contains(type)
            || (type == "ROOM_EVENT" && event?.type == "LOAD_AUDIO_SOURCE")
    }
    func admission(_ state: LanQueueState?) -> Admission {
        guard referencesQueue, let queueRevision else { return .apply }
        if let state, state.currentId == queueCurrentId, state.entries.contains(where: { $0.id == queueCurrentId }) { return .apply }
        return (state?.revision ?? -1) < queueRevision ? .wait : .stale
    }
}
