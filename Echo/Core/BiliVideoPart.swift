import Foundation

/// Explicit first pages share the legacy BV-only key. Other parts prefer a
/// stable CID over a page number, which can change when pages are reordered.
extension Song {
    var isBiliSubtitleEligible: Bool {
        platform == .bilibili && raw["localFile"] == nil && !platformId.hasPrefix("local-")
            && raw["lanTemporary"] != "true" && !platformId.hasPrefix("lan-")
    }

    var biliPage: Int? {
        [raw["p"], raw["page"]].compactMap { $0.flatMap(Int.init) }.first { $0 > 0 }
    }

    var biliCID: Int64? {
        let albumCID = album?.split(separator: "|").dropFirst().first.map(String.init)
        return [raw["subAudioId"], raw["cid"], albumCID].compactMap(BiliVideoPart.positiveID).first
    }

    var biliBV: String? {
        [raw["audioId"], raw["bvid"], platformId, album?.split(separator: "|").last.map(String.init)]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.uppercased().hasPrefix("BV") && $0.allSatisfy { $0.isLetter || $0.isNumber } }
    }

    var biliPartKey: String {
        let page = biliPage
        if page == 1 { return platformId }
        if let cid = biliCID { return "\(platformId):cid:\(cid)" }
        if let page, page > 1 { return "\(platformId):p:\(page)" }
        return platformId
    }
}

struct BiliVideoPart: Hashable, Sendable {
    let aid: Int64
    let cid: Int64
    let bvid: String?
    let page: Int
    let title: String
    let duration: Double?

    var referer: String {
        "https://www.bilibili.com/video/" + (bvid ?? "av\(aid)") + (page > 1 ? "?p=\(page)" : "")
    }

    static func positiveID(_ value: String?) -> Int64? {
        guard let value, let id = Int64(value.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
        return id
    }

    static func select(_ data: JSONObject, cid: Int64?, page: Int?, title: String,
                       legacyID: Int64? = nil, fallbackBV: String? = nil) throws -> Self {
        guard let aid = positiveID(data.string("aid")) else { throw URLError(.cannotParseResponse) }
        var page = page
        if page == nil, let legacyID, legacyID / 10_000 == aid, legacyID % 10_000 > 0 {
            page = Int(legacyID % 10_000)
        }
        let pages = data.rows("pages")
        let row: JSONObject?
        if pages.isEmpty {
            row = (page ?? 1) == 1 || cid != nil ? data : nil
        } else if let cid {
            row = pages.first { positiveID($0.string("cid")) == cid }
        } else if let page {
            row = pages.first { Int($0.string("page")) == page }
        } else {
            row = pages.first { !title.isEmpty && $0.string("part") == title } ?? pages.first
        }
        guard let row, let resolved = positiveID(row.string("cid")), cid == nil || cid == resolved else {
            throw URLError(.resourceUnavailable)
        }
        let bv = data.string("bvid")
        return Self(aid: aid, cid: resolved, bvid: bv.isEmpty ? fallbackBV : bv,
                    page: Int(row.string("page")) ?? 1, title: row.string("part"),
                    duration: Double(row.string("duration")))
    }
}

/// Playback and lyrics can start concurrently. Share the public view lookup
/// and keep the last resolved part available when the track picker opens.
actor BiliPartResolver {
    static let shared = BiliPartResolver()
    private var pending: [Song: Task<BiliVideoPart, Error>] = [:]
    private var last: (song: Song, part: BiliVideoPart, expires: Date)?

    func resolve(_ song: Song, client: SearchClient) async throws -> BiliVideoPart {
        try Task.checkCancellation()
        if let last, last.song == song, last.expires > Date() { return last.part }
        if let task = pending[song] {
            let part = try await task.value
            try Task.checkCancellation()
            return part
        }
        let task = Task { try await client.fetchBiliPart(song) }
        pending[song] = task
        defer { pending[song] = nil }
        let part = try await task.value
        try Task.checkCancellation()
        last = (song, part, Date().addingTimeInterval(600))
        return part
    }
}

extension SearchClient {
    func biliView(_ params: [String: String]) async throws -> JSONObject {
        let root = try await get("https://api.bilibili.com/x/web-interface/view?" + query(params), headers: Self.biliHeaders)
        guard root.string("code") == "0" else { throw URLError(.badServerResponse) }
        return root.object("data")
    }

    func biliVideoPart(_ song: Song) async throws -> BiliVideoPart {
        try await BiliPartResolver.shared.resolve(song, client: self)
    }

    fileprivate func fetchBiliPart(_ song: Song) async throws -> BiliVideoPart {
        try Task.checkCancellation()
        let storedAid = [song.raw["audioId"], song.raw["avid"], song.raw["aid"]]
            .compactMap(BiliVideoPart.positiveID).first
        let numericID = BiliVideoPart.positiveID(song.platformId)
        let page = song.biliPage
        // A link resolved from pages already contains a verified pair.
        if let storedAid, let cid = song.biliCID, song.raw["biliResolved"] == "1" {
            return BiliVideoPart(aid: storedAid, cid: cid, bvid: song.biliBV,
                                 page: page ?? 1, title: song.title, duration: song.duration)
        }
        if let bv = song.biliBV {
            let data = try await biliView(["bvid": bv])
            return try BiliVideoPart.select(data, cid: song.biliCID, page: page, title: song.title,
                                            legacyID: numericID, fallbackBV: bv)
        }
        guard let aid = storedAid ?? numericID else { throw URLError(.badURL) }
        // Legacy Android records used avid * 10000 + page. Never let a failed
        // explicit CID silently select another part.
        if storedAid == nil, page == nil, aid > 10_000, aid % 10_000 != 0,
           let data = try? await biliView(["aid": String(aid / 10_000)]),
           let part = try? BiliVideoPart.select(data, cid: song.biliCID, page: Int(aid % 10_000), title: song.title) {
            return part
        }
        try Task.checkCancellation()
        let data = try await biliView(["aid": String(aid)])
        return try BiliVideoPart.select(data, cid: song.biliCID, page: page, title: song.title, legacyID: numericID)
    }
}
