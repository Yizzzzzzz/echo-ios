import Foundation

struct LanAddress: Equatable, Sendable {
    let host: String
    let port: Int

    init?(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: text.contains("://") ? text : "ws://" + text),
              ["ws", "http"].contains(c.scheme?.lowercased() ?? ""), c.user == nil, c.password == nil,
              let rawHost = c.host, !rawHost.isEmpty, let number = c.port, (1...65535).contains(number) else { return nil }
        let name = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-:%_".contains($0)) }) else { return nil }
        host = name
        port = number
    }
    var authority: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }
    var socket: URL? { URL(string: "ws://\(authority)/ws") }
    func media(_ id: String, port: Int) -> URL? {
        guard UUID(uuidString: id) != nil, var c = URLComponents(string: "http://\(authority)") else { return nil }
        c.port = port
        c.path = "/media/" + id
        return c.url
    }
}

struct LanDiscoveredRoom: Identifiable, Equatable, Sendable {
    let id, name: String
    let address: LanAddress

    init?(txt: [String: String], service: String, address: LanAddress) {
        guard txt["version"] == "9", let room = txt["room"], !room.isEmpty, room.utf16.count <= 64 else { return nil }
        id = room
        name = String((txt["name"] ?? service).prefix(24))
        self.address = address
    }
}

enum LanSessionPolicy {
    static let maxNudgeMs = 5_000
    static let maxNudgeDeltaMs = 10_000
    static let maxEngineCompensationMs = 5_500.0

    static func clampedNudge(_ value: Int) -> Int {
        min(maxNudgeMs, max(-maxNudgeMs, value))
    }

    static func appliedNudge(current: Int, delta: Int) -> Int {
        let boundedDelta = min(maxNudgeDeltaMs, max(-maxNudgeDeltaMs, delta))
        return clampedNudge(current + boundedDelta)
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf16.count <= 24
    }

    static func retryDelay(closeCode: Int, attempt: Int, jitter: Double) -> Double? {
        if closeCode == 4000 { return nil }
        return min(10, pow(1.1, Double(min(31, max(0, attempt))))) * (1 + jitter * 0.15)
    }

    static func mayAdjust(_ member: LanMember, selfID: String?, host: Bool, permissions: LanPermissions) -> Bool {
        host || member.id == selfID || (member.isAdmin && permissions.volume && selfID != nil)
    }
}

enum ListeningRoute: Equatable { case cloud, lan, dlna }
enum ListeningAdmission: Equatable {
    case allowed
    case blocked(ListeningRoute)
    static func check(_ target: ListeningRoute, cloud: Bool, lan: Bool, dlna: Bool) -> Self {
        if target != .cloud && cloud { return .blocked(.cloud) }
        if target != .lan && lan { return .blocked(.lan) }
        if target != .dlna && dlna { return .blocked(.dlna) }
        return .allowed
    }
}
