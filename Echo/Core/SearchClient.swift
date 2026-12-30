import Foundation
// Immutable scaffold value types. Swift 5.9 requires unchecked conformance outside their defining file.
extension Platform: @unchecked Sendable {}
extension Song: @unchecked Sendable {}

typealias JSONObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String {
        let value = self[key]
        return ((value as? String) ?? (value as? NSNumber)?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func object(_ key: String) -> JSONObject { self[key] as? JSONObject ?? [:] }
    func rows(_ key: String) -> [JSONObject] { self[key] as? [JSONObject] ?? [] }
}

func encoded(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
}

func query(_ values: [String: String]) -> String {
    values.keys.sorted().map { encoded($0) + "=" + encoded(values[$0] ?? "") }.joined(separator: "&")
}

struct SearchClient: Sendable {
    var session: URLSession = .shared
    static let mobile = "Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"
    static let desktop = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    static let qqHeaders = ["User-Agent": desktop, "Referer": "https://y.qq.com/", "Origin": "https://y.qq.com",
                            "Accept": "application/json, text/plain, */*", "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8"]
    static let biliHeaders = ["User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36", "Referer": "https://www.bilibili.com", "Origin": "https://www.bilibili.com"]

    func get(_ path: String, headers: [String: String] = [:], timeout: Double = 15) async throws -> JSONObject {
        try Task.checkCancellation()
        guard let url = URL(string: path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        let allowsCellular = PrefetchNetworkPolicy.allowsCellularAccess
        request.allowsCellularAccess = allowsCellular
        request.allHTTPHeaderFields = headers
        if headers["User-Agent"] == nil { request.setValue(Self.mobile, forHTTPHeaderField: "User-Agent") }
        let activeSession = (!allowsCellular && session === URLSession.shared)
            ? PrefetchNetworkPolicy.wifiOnlySession
            : session
        let (data, response) = try await activeSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        var body = data
        if url.host?.hasSuffix(".qq.com") == true, let start = data.firstIndex(of: 123), let end = data.lastIndex(of: 125), start <= end {
            body = Data(data[start...end])
        }
        // Kuwo's legacy API also returns objects with single-quoted keys and values.
        if url.host == "search.kuwo.cn", (try? JSONSerialization.jsonObject(with: body)) == nil {
            let normalized = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "'", with: "\"")
            body = Data(normalized.utf8)
        }
        guard let json = try JSONSerialization.jsonObject(with: body) as? JSONObject else {
            throw URLError(.cannotParseResponse)
        }
        return json
    }

    func qq(_ module: String, _ method: String, _ params: JSONObject) async throws -> JSONObject {
        let payload: JSONObject = ["comm": ["ct": 11, "cv": "1003006"] as JSONObject,
                                   "req": ["module": module, "method": method, "param": params] as JSONObject]
        let body = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        let root = try await get("https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=" + encoded(body), headers: Self.qqHeaders)
        let req = root.object("req")
        guard ["", "0"].contains(root.string("code")), req.string("code") == "0" else { throw URLError(.badServerResponse) }
        return req.object("data")
    }

    func bili(_ path: String, params: [String: String], subtitleCookie: String? = nil) async throws -> JSONObject {
        let base = "https://api.bilibili.com/x/"
        var headers = Self.biliHeaders
        if path == "player/wbi/v2" { headers["Cookie"] = subtitleCookie }
        let nav = try await get(base + "web-interface/nav", headers: headers)
        let images = nav.object("data").object("wbi_img")
        let key = Array(["img_url", "sub_url"].compactMap {
            URL(string: images.string($0))?.deletingPathExtension().lastPathComponent
        }.joined())
        guard key.count >= 64 else { throw URLError(.cannotParseResponse) }
        let indices = [46,47,18,2,53,8,23,32,15,50,10,31,58,3,45,35,27,43,5,49,33,9,42,19,29,28,14,39,12,38,41,13]
        var values = params.mapValues { $0.filter { !"!'()*".contains($0) } }
        values["wts"] = String(Int(Date().timeIntervalSince1970))
        let args = query(values)
        let signature = lxMD5(args + String(indices.map { key[$0] }))
        let root = try await get(base + path + "?" + args + "&w_rid=" + signature, headers: headers)
        guard root.string("code") == "0" else { throw URLError(.badServerResponse) }
        return root.object("data")
    }

    func search(platform: Platform, keyword: String, page: Int = 1, pageSize: Int = 20,
                includeCovers: Bool = true) async throws -> [Song] {
        let p = max(1, page), n = max(1, pageSize)
        let k = encoded(keyword).replacingOccurrences(of: "%20", with: "+")
        let path: String
        switch platform {
        case .kuwo:
            path = "http://search.kuwo.cn/r.s?all=\(k)&ft=music&itemset=web_2013&client=kt&pn=\(p-1)&rn=\(n)&rformat=json&encoding=utf8"
        case .kugou:
            path = "http://mobilecdn.kugou.com/api/v3/search/song?format=json&keyword=\(k)&page=\(p)&pagesize=\(n)&showtype=1"
        case .netease:
            guard p-1 <= Int.max/n else { throw URLError(.badURL) }
            path = "https://music.163.com/api/cloudsearch/pc?s=\(k)&type=1&offset=\((p-1)*n)&limit=\(n)"
        case .migu:
            path = "https://pd.musicapp.migu.cn/MIGUM3.0/v1.0/content/search_all.do?isCopyright=1&isCorrect=1&pageNo=\(p)&pageSize=\(n)&searchSwitch=%7B%22song%22%3A1%7D&sort=0&text=\(k)&userSortCount=0&version=5.0.1"
        case .bilibili:
            let data = try await bili("web-interface/wbi/search/type", params: [
                "search_type":"video", "keyword":keyword, "order":"totalrank", "duration":"0", "tids":"3", "page":String(p)])
            return try Self.parse(platform, data["result"])
        case .qq:
            do {
                let result = try await qq("music.search.SearchCgiService", "DoSearchForQQMusicMobile",
                                          ["query":keyword, "search_type":0, "num_per_page":n, "page_num":p])
                let body = result.object("body")
                return try Self.parse(platform, body["item_song"] ?? body.object("song")["list"])
            } catch {
                try Task.checkCancellation()
                let legacy = try await get("https://c.y.qq.com/soso/fcgi-bin/client_search_cp?format=json&n=\(n)&p=\(p)&w=\(k)&cr=1&g_tk=5381", headers: Self.qqHeaders)
                guard legacy.string("code") == "0" else { throw URLError(.badServerResponse) }
                return try Self.parse(platform, legacy.object("data").object("song")["list"])
            }
        case .ximalaya:
            let cookie = await MainActor.run {
                PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
            }
            return try await XimalayaClient(session: session).searchTracks(
                keyword: keyword,
                page: p,
                pageSize: n,
                cookie: cookie
            )
        }
        let root = try await get(path, headers: ["Referer":"https://music.163.com/"])
        let songs: [Song]
        switch platform {
        case .netease:
            let result = root.object("result")
            if result.string("songCount") == "0" { return [] }
            songs = try Self.parse(platform, result["songs"])
        case .kuwo: songs = try Self.parse(platform, root["abslist"])
        case .migu:
            let groups = root.object("songResultData")["resultList"]
            songs = try Self.parse(platform, (groups as? [[JSONObject]])?.flatMap { $0 } ?? groups)
        case .kugou: songs = try Self.parse(platform, root.object("data")["info"])
        case .bilibili, .qq, .ximalaya: throw URLError(.unsupportedURL)
        }
        guard includeCovers, platform == .kugou else { return songs }
        let ids = Set(songs.compactMap { $0.raw["albumId"] }).subtracting(["","0"])
        let covers = await withTaskGroup(of: (String, URL?).self) { group in
            for id in ids {
                group.addTask {
                    let album = try? await get("http://mobilecdn.kugou.com/api/v3/album/info?version=9108&albumid=" + encoded(id), timeout: 8)
                    let image = album?.object("data").string("imgurl").replacingOccurrences(of: "{size}", with: "400")
                    return (id, image.flatMap(Self.cover))
                }
            }
            var result = [String: URL]()
            for await (id, url) in group { result[id] = url }
            return result
        }
        try Task.checkCancellation()
        return songs.map { song in
            Song(platform: platform, platformId: song.platformId, title: song.title, artist: song.artist,
                 album: song.album, coverURL: covers[song.raw["albumId"] ?? ""], duration: song.duration, raw: song.raw, artistId: song.artistId)
        }
    }

    private static func cover(_ value: String) -> URL? {
        guard !value.isEmpty else { return nil }
        return URL(string: value.hasPrefix("//") ? "https:" + value : value.replacingOccurrences(of: "http://", with: "https://"))
    }

    static func parse(_ platform: Platform, _ input: Any?) throws -> [Song] {
        guard let rows = input as? [JSONObject] else { throw URLError(.cannotParseResponse) }
        if platform == .ximalaya {
            let songs = try XimalayaClient.parseSearchTracks(["tracks": rows])
            if songs.isEmpty && !rows.isEmpty { throw URLError(.cannotParseResponse) }
            return songs
        }
        let songs = rows.compactMap { row -> Song? in
            func clean(_ text: String) -> String {
                text.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func names(_ key: String) -> String { row.rows(key).map { $0.string("name") }.joined(separator: "、") }
            let s = row.string
            var id = s("id"), title = s("name"), artist = "", album = "", albumID = "", image = ""
            var artistID: String? = nil
            var duration = Double(s("duration"))
            var raw = Dictionary(uniqueKeysWithValues: row.keys.map { ($0, s($0)) })
            switch platform {
            case .netease:
                let al = row.object("al")
                artist = names("ar"); album = al.string("name"); albumID = al.string("id")
                let firstArId = row.rows("ar").first?.string("id") ?? ""
                if !firstArId.isEmpty { artistID = firstArId }
                image = al.string("picUrl")
                if !image.isEmpty && !image.contains("?") { image += "?param=300y300" }
                duration = Double(s("dt")).map { $0 / 1000 }
            case .kugou:
                id = s("audio_id").isEmpty ? s("hash") : s("audio_id")
                title = s("songname"); artist = s("singername"); album = s("album_name"); albumID = s("album_id")
            case .kuwo:
                id = s("MUSICRID").replacingOccurrences(of: "^MUSIC_", with: "", options: .regularExpression)
                title = s("SONGNAME"); artist = s("ARTIST"); album = s("ALBUM"); albumID = s("ALBUMID")
                duration = Double(s("DURATION"))
                for (key, kind) in [("web_albumpic_short","albumcover"),("web_artistpic_short","starheads")] where !s(key).isEmpty {
                    image = "https://img1.kuwo.cn/star/" + kind + "/500/" + s(key).replacingOccurrences(of: "^[0-9]+/", with: "", options: .regularExpression)
                    break
                }
            case .migu:
                artist = names("singers")
                let al = row.rows("albums").first ?? [:]
                album = al.string("name"); albumID = al.string("id")
                image = row.rows("imgItems").max { $0.string("imgSizeType") < $1.string("imgSizeType") }?.string("img") ?? ""
                raw["formats"] = row.rows("rateFormats").map { $0.string("formatType") }.joined(separator: ",")
            case .bilibili:
                id = s("bvid"); title = s("title"); artist = s("author"); image = s("pic")
                // Video search returns the first page, sometimes with its CID.
                if s("p").isEmpty, s("page").isEmpty, s("subAudioId").isEmpty { raw["p"] = "1" }
                let mid = s("mid")
                if !mid.isEmpty { artistID = mid }
                duration = s("duration").split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
            case .qq:
                id = s("mid").isEmpty ? s("songmid") : s("mid")
                title = s("title").isEmpty ? (title.isEmpty ? s("songname") : title) : s("title")
                artist = names("singer"); duration = Double(s("interval"))
                let firstSingerMid = row.rows("singer").first?.string("mid") ?? ""
                if !firstSingerMid.isEmpty { artistID = firstSingerMid }
                album = row.object("album").string("name"); albumID = row.object("album").string("mid")
                if albumID.isEmpty { albumID = s("albummid"); album = s("albumname") }
                if !albumID.isEmpty { image = "https://y.qq.com/music/photo_new/T002R800x800M000" + albumID + ".jpg" }
            case .ximalaya:
                return nil
            }
            raw["albumId"] = albumID
            guard !id.isEmpty, !clean(title).isEmpty else { return nil }
            return Song(platform: platform, platformId: id, title: clean(title), artist: clean(artist),
                        album: clean(album), coverURL: cover(image), duration: duration, raw: raw, artistId: artistID)
        }
        if songs.isEmpty && !rows.isEmpty { throw URLError(.cannotParseResponse) }
        return songs
    }
}
