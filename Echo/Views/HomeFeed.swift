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

    private static func biliRankPage(_ page: Int) async throws -> [Song] {
        let data = try await SearchClient().get(
            "https://app.bilibili.com/x/v2/rank/region?rid=3&type=all&pn=\(page)&ps=100",
            headers: SearchClient.biliHeaders)
        guard data["data"] is [JSONObject] else { throw IncompletePlaylist() }
        let rows = data.rows("data")
        let songs = try SearchClient.parse(.bilibili, rows.compactMap { row -> JSONObject? in
            guard let aid = Int(row.string("param")), aid > 0 else { return nil }
            return ["bvid": videoID(aid), "title": row.string("title"), "author": row.string("name"),
                    "pic": row.string("cover"), "duration": row.string("duration")]
        })
        guard songs.count == rows.count else { throw IncompletePlaylist() }
        return songs
    }

    static func songs(_ id: String) async throws -> [Song] {
        if id == "热门榜" || id == "原创榜" {
            return try await musicRank(original: id == "原创榜")
        }
        if id == "bili" { return try await biliRankPage(1) }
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

extension HomeFeed {
    // 首页的 100 首预览不能作为收藏快照。公开歌单无需登录，按曲目 ID 分批补齐。
    static func completeSongs(_ id: String, preview: [Song]) async throws -> [Song] {
        if id == "new" || id == "热门榜" || id == "原创榜" { return preview }
        if id == "bili" {
            var songs = preview
            var seen = Set(songs.map(\.platformId))
            var page = 2
            var fetchedRawCount = preview.count
            while fetchedRawCount == (page - 1) * 100 {
                try Task.checkCancellation()
                let batch = try await biliRankPage(page)
                guard !batch.isEmpty else { break }
                fetchedRawCount += batch.count
                let added = PlatformPagination.appendUnique(into: &songs, seenIds: &seen, incoming: batch)
                // 榜单变动会跨页重复，跳过重复即可；整页重复才判定分页异常。
                guard added > 0 else { throw IncompletePlaylist() }
                page += 1
            }
            return songs
        }
        guard let pid = Int64(id), pid > 0 else { throw IncompletePlaylist() }
        let ids = try await completeTrackIDs(pid, minimum: preview.count)
        let total = ids.count
        var songs: [Song] = []
        for start in stride(from: 0, to: total, by: 100) {
            try Task.checkCancellation()
            let slice = ids[start..<min(total, start + 100)]
            let query = slice.map { String($0) }.joined(separator: ",")
            let page = try await fetch("song/detail?ids=%5B\(query)%5D")
            let batch = try parseTracks(page.rows("songs"))
            // 下架曲目会被 song/detail 静默省略，跳过单条；整批为空才判定拉取失败。
            guard !batch.isEmpty else { throw IncompletePlaylist() }
            var byID: [String: Song] = [:]
            for song in batch { byID[song.platformId] = song }
            for trackID in slice {
                if let song = byID[String(trackID)] { songs.append(song) }
            }
        }
        return songs
    }

    private static func completeTrackIDs(_ pid: Int64, minimum: Int) async throws -> [Int64] {
        // 部分公开歌单只在旧版接口返回 tracks。两种响应都必须与总数对齐。
        let paths = ["v6/playlist/detail", "playlist/detail"]
        for path in paths {
            try Task.checkCancellation()
            guard let data = try? await fetch("\(path)?id=\(pid)&n=100000&s=0") else { continue }
            let playlist = data.object(path == paths[0] ? "playlist" : "result")
            guard let total = Int(playlist.string("trackCount")), total >= minimum else { continue }
            for key in ["trackIds", "tracks"] {
                let rows = playlist.rows(key)
                guard rows.count == total else { continue }
                let ids: [Int64] = rows.compactMap { Int64($0.string("id")) }
                if ids.count == total { return ids }
            }
        }
        throw IncompletePlaylist()
    }
}
