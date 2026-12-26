import Foundation

private final class SubtitleSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

protocol BiliSubtitleAPI: Sendable {
    func resolve(_ song: Song) async throws -> BiliVideoPart
    func tracks(_ part: BiliVideoPart, cookie: String) async throws -> [BiliSubtitleTrack]
    func cues(_ track: BiliSubtitleTrack, part: BiliVideoPart, cookie: String) async throws -> [BiliSubtitleCue]
}

struct BiliSubtitleNetwork: BiliSubtitleAPI {
    // Keep account data and signed URLs out of shared cookies, caches and redirects.
    private static let client: SearchClient = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: SubtitleSessionDelegate(), delegateQueue: nil)
        return SearchClient(session: session)
    }()

    static func sessionCookie(_ raw: String?) -> String? {
        guard let raw, raw.rangeOfCharacter(from: .newlines) == nil else { return nil }
        for pair in raw.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "SESSDATA" else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return "SESSDATA=" + value }
        }
        return nil
    }

    func resolve(_ song: Song) async throws -> BiliVideoPart {
        try await Self.client.biliVideoPart(song)
    }

    func tracks(_ part: BiliVideoPart, cookie: String) async throws -> [BiliSubtitleTrack] {
        let data = try await Self.client.bili("player/wbi/v2", params: [
            "aid": String(part.aid), "cid": String(part.cid)
        ], subtitleCookie: cookie)
        let rows = data.object("subtitle")["subtitles"] as? [Any] ?? []
        return rows.compactMap { $0 as? JSONObject }.compactMap(BiliSubtitleTrack.init)
    }

    func cues(_ track: BiliSubtitleTrack, part: BiliVideoPart, cookie: String) async throws -> [BiliSubtitleCue] {
        // Track construction validates scheme, port and host before attaching the session.
        var headers = SearchClient.biliHeaders
        headers["Referer"] = part.referer
        headers["Cookie"] = cookie
        let data = try await Self.client.get(track.url.absoluteString, headers: headers, timeout: 8)
        let rows = data["body"] as? [Any] ?? []
        return BiliSubtitleCue.parse(rows.compactMap { $0 as? JSONObject })
    }
}

struct BiliLRU<Key: Hashable, Value> {
    let limit: Int
    private var entries: [Key: Value] = [:]
    private var order: [Key] = []

    init(limit: Int) { self.limit = limit }

    mutating func get(_ key: Key) -> Value? {
        guard let value = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }

    mutating func set(_ value: Value?, for key: Key) {
        order.removeAll { $0 == key }
        entries[key] = value
        if value != nil { order.append(key) }
        if order.count > limit { entries.removeValue(forKey: order.removeFirst()) }
    }
}

/// Main-actor isolation makes account changes and cache invalidation synchronous
/// with player publication. Requests and JSON parsing run outside this actor.
@MainActor
final class BiliSubtitleLoader {
    static let shared = BiliSubtitleLoader()
    static let accountChanged = Notification.Name("echo.biliSubtitleAccountChanged")
    private let api: any BiliSubtitleAPI
    private let credential: @MainActor () -> String?
    private let now: () -> Date
    private(set) var generation: UInt64 = 0

    private struct ListEntry {
        let date: Date
        let tracks: [BiliSubtitleTrack]
    }

    private struct ResultKey: Hashable {
        let part: String
        let preference: BiliSubtitlePreference
    }

    private var lists = BiliLRU<String, ListEntry>(limit: 16)
    private var results = BiliLRU<ResultKey, [LyricLine]>(limit: 24)

    init(api: any BiliSubtitleAPI = BiliSubtitleNetwork(), now: @escaping () -> Date = Date.init,
         credential: @escaping @MainActor () -> String? = {
             PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili)
         }) {
        self.api = api
        self.now = now
        self.credential = credential
    }

    var loggedIn: Bool { BiliSubtitleNetwork.sessionCookie(credential()) != nil }

    func clear() {
        generation &+= 1
        lists = BiliLRU(limit: 16)
        results = BiliLRU(limit: 24)
    }

    func credentialsChanged() {
        clear()
        NotificationCenter.default.post(name: Self.accountChanged, object: nil)
    }

    private func check(_ token: UInt64) throws {
        guard token == generation, !Task.isCancelled else { throw CancellationError() }
    }

    private func list(_ part: BiliVideoPart, cookie: String, token: UInt64) async throws -> [BiliSubtitleTrack] {
        let key = "\(part.aid):\(part.cid)"
        if let entry = lists.get(key), now().timeIntervalSince(entry.date) < 600 { return entry.tracks }
        let tracks: [BiliSubtitleTrack]
        do {
            tracks = try await api.tracks(part, cookie: cookie)
        } catch {
            try check(token)
            throw error
        }
        try check(token)
        if !tracks.isEmpty { lists.set(ListEntry(date: now(), tracks: tracks), for: key) }
        return tracks
    }

    func tracks(for song: Song) async throws -> [BiliSubtitleTrack] {
        guard song.isBiliSubtitleEligible, let cookie = BiliSubtitleNetwork.sessionCookie(credential()) else { return [] }
        let token = generation
        try check(token)
        let part = try await api.resolve(song)
        try check(token)
        return try await list(part, cookie: cookie, token: token)
    }

    private func read(_ track: BiliSubtitleTrack, part: BiliVideoPart, cookie: String,
                      token: UInt64) async throws -> [BiliSubtitleCue] {
        do {
            try check(token)
            let cues = try await api.cues(track, part: part, cookie: cookie)
            try check(token)
            return cues
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try check(token)
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            return []
        }
    }

    func lyrics(for song: Song, preference: BiliSubtitlePreference) async throws -> [LyricLine] {
        guard song.isBiliSubtitleEligible, let cookie = BiliSubtitleNetwork.sessionCookie(credential()) else { return [] }
        let token = generation
        try check(token)
        let part = try await api.resolve(song)
        try check(token)
        let key = ResultKey(part: "\(part.aid):\(part.cid)", preference: preference)
        if let cached = results.get(key) { return cached }
        let tracks = try await list(part, cookie: cookie, token: token)
        let candidates = BiliSubtitleTrack.candidates(tracks, preference)
        for (index, primary) in candidates.enumerated() {
            let original = try await read(primary, part: part, cookie: cookie, token: token)
            guard !original.isEmpty else { continue }
            let translated = primary.translation(in: tracks, allowAI: preference.allowAI)
            var translations: [BiliSubtitleCue] = []
            if let translated {
                translations = try await read(translated, part: part, cookie: cookie, token: token)
            }
            let lines = BiliSubtitleCue.lines(original, translations: translations)
            try check(token)
            let automatic = preference.language.isEmpty && preference.trackID == nil
            let preferred = automatic ? index == 0 : primary.matches(preference)
            if preferred, translated == nil || !translations.isEmpty {
                results.set(lines, for: key)
            }
            return lines
        }
        try check(token)
        lists.set(nil, for: key.part)
        return []
    }
}
