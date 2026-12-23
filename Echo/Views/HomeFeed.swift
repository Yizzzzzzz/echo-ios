import Foundation

struct HomePlaylist: Identifiable {
    let id: String
    let name: String
    let cover: URL?

    init?(_ json: JSONObject) {
        id = json.string("id")
        name = json.string("name")
        let image = json.string("coverImgUrl")
        let path = image.isEmpty ? json.string("picUrl") : image
        cover = URL(string: path.replacingOccurrences(of: "http://", with: "https://"))
        if id.isEmpty || name.isEmpty { return nil }
    }
}

enum HomeFeed {
    static func fetch(_ path: String) async throws -> JSONObject {
        try await SearchClient().get("https://music.163.com/api/" + path,
                                     headers: ["Referer": "https://music.163.com/"])
    }

    static func playlists(_ path: String?) async throws -> [HomePlaylist] {
        if let path {
            let data = try await fetch(path)
            return (data.rows("result") + data.rows("playlists")).compactMap(HomePlaylist.init)
        }
        var lists = [HomePlaylist]()
        for id in ["5320167908", "5362359247", "5300458264", "5327906368", "5341776086"] {
            try Task.checkCancellation()
            if let data = try? await fetch("playlist/detail?id=\(id)&n=1"),
               let list = HomePlaylist(data.object("result")) { lists.append(list) }
        }
        return lists
    }

    // BiliVideoIdCodec.kt — the music rank endpoint only returns numeric video IDs.
    static func videoID(_ aid: Int) -> String {
        let alphabet = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf")
        var value = ((1 << 51) | aid) ^ 23442827791579
        var result = Array("BV1000000000")
        for i in (3...11).reversed() {
            result[i] = alphabet[value % 58]
            value /= 58
        }
        result.swapAt(3, 9)
        result.swapAt(4, 7)
        return String(result)
    }

    static func rankSongs(_ rows: [JSONObject]) throws -> [Song] {
        var seen = Set<String>()
        let videos = rows.compactMap { row -> JSONObject? in
            let mv = row.string("mv_bvid")
            let upload = row.string("creation_bvid")
            let official = !mv.isEmpty && (Int(row.string("mv_aid")) ?? 0) > 0
            let bvid = official ? mv : upload
            guard official || (!upload.isEmpty && (Int(row.string("creation_aid")) ?? 0) > 0),
                  seen.insert(bvid).inserted else { return nil }
            let title = row.string("music_title")
            let cover = row.string("mv_cover")
            return ["bvid": bvid, "title": title.isEmpty ? row.string("creation_title") : title,
                    "author": row.string("singer"), "pic": official && !cover.isEmpty ? cover : row.string("creation_cover"),
                    "duration": official ? "" : row.string("creation_duration")]
        }
        return try SearchClient.parse(.bilibili, videos)
    }

    private static func musicRank(original: Bool) async throws -> [Song] {
        let base = "https://api.bilibili.com/x/copyright-music-publicity/toplist/"
        let client = SearchClient()
        let periods = try await client.get(base + "all_period?list_type=" + (original ? "2" : "1"),
                                           headers: SearchClient.biliHeaders)
        let years = periods.object("data").object("list")
        var latest = (0, 0)
        for year in years.keys {
            for period in years.rows(year) {
                guard let id = Int(period.string("ID")), id > 0 else { continue }
                let date = Int(period.string("publish_time")) ?? 0
                if (date, id) > latest { latest = (date, id) }
            }
        }
        guard latest.1 > 0 else { throw URLError(.cannotParseResponse) }
        let result = try await client.get(base + "music_list?list_id=\(latest.1)", headers: SearchClient.biliHeaders)
        return try rankSongs(result.object("data").rows("list"))
    }

    static func songs(_ id: String) async throws -> [Song] {
        if id == "热门榜" || id == "原创榜" {
            return try await musicRank(original: id == "原创榜")
        }
        if id == "bili" {
            let data = try await SearchClient().get(
                "https://app.bilibili.com/x/v2/rank/region?rid=3&type=all&pn=1&ps=100",
                headers: SearchClient.biliHeaders)
            return try SearchClient.parse(.bilibili, data.rows("data").compactMap { row -> JSONObject? in
                guard let aid = Int(row.string("param")), aid > 0 else { return nil }
                return ["bvid": videoID(aid), "title": row.string("title"), "author": row.string("name"),
                        "pic": row.string("cover"), "duration": row.string("duration")]
            })
        }
        let rows: [JSONObject]
        if id == "new" {
            let data = try await fetch("personalized/newsong?limit=30")
            rows = data.rows("result").map { $0.object("song") }
        } else {
            let data = try await fetch("playlist/detail?id=\(encoded(id))&n=100")
            rows = data.object("result").rows("tracks")
        }
        return try parseTracks(rows)
    }

    static func parseTracks(_ rows: [JSONObject]) throws -> [Song] {
        try SearchClient.parse(.netease, rows.map { row in
            var track = row
            track["ar"] = row["ar"] ?? row["artists"]
            track["al"] = row["al"] ?? row["album"]
            track["dt"] = row["dt"] ?? row["duration"]
            return track
        })
    }
}
