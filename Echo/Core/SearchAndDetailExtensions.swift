import Foundation

// MARK: - Search Category Result Models (011)

struct SearchPlaylistResult: Identifiable, Hashable, Sendable {
    let id: String
    let platform: Platform
    let name: String
    let coverURL: URL?
    let trackCount: Int
    let creatorName: String
}

struct SearchCreatorResult: Identifiable, Hashable, Sendable {
    let id: String
    let platform: Platform
    let name: String
    let avatarURL: URL?
    let subtitle: String
}

// MARK: - Artist Detail Models (016)

struct ArtistAlbumItem: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let coverURL: URL?
    let publishYear: String?
    let trackCount: Int
}

struct ArtistProfileDetail: Sendable {
    let id: String
    let platform: Platform
    let name: String
    let avatarURL: URL?
    let briefDesc: String
    let hotSongs: [Song]
    let albums: [ArtistAlbumItem]
    let albumsNote: String?
}

// MARK: - Song Wiki Models (017)

struct SongWikiDetail: Sendable {
    let description: String?
    let publishYear: String?
    let albumName: String?
    let similarSongs: [Song]
    let relatedPlaylists: [SearchPlaylistResult]
}

// MARK: - Link Recognition (012)

enum RecognizedLink: Equatable, Sendable {
    case neteaseSong(id: String)
    case neteasePlaylist(id: String)
    case neteaseArtist(id: String)
    case bilibiliVideo(bvid: String, page: Int? = nil)
    case bilibiliUploader(mid: String)
    case qqSong(mid: String)
    case kugouShare(url: String)
}

enum LinkRecognizer {
    static func recognize(_ rawText: String) -> RecognizedLink? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 1. Bilibili space/uploader URL: space.bilibili.com/12345
        if let mid = firstCapture(in: text, pattern: #"space\.bilibili\.com/(\d+)"#) {
            return .bilibiliUploader(mid: mid)
        }

        // 2. Netease playlist / song / artist URL
        if text.localizedCaseInsensitiveContains("163.com") {
            if text.localizedCaseInsensitiveContains("playlist"),
               let id = firstCapture(in: text, pattern: #"[?&]id=(\d+)"#) {
                return .neteasePlaylist(id: id)
            }
            if text.localizedCaseInsensitiveContains("artist"),
               let id = firstCapture(in: text, pattern: #"[?&]id=(\d+)"#) {
                return .neteaseArtist(id: id)
            }
            if text.localizedCaseInsensitiveContains("song"),
               let id = firstCapture(in: text, pattern: #"[?&]id=(\d+)"#) {
                return .neteaseSong(id: id)
            }
        }

        // 3. QQ Music song link
        if text.localizedCaseInsensitiveContains("y.qq.com") || text.localizedCaseInsensitiveContains("qq.com") {
            if let mid = firstCapture(in: text, pattern: #"songDetail/([0-9A-Za-z]+)"#) {
                return .qqSong(mid: mid)
            }
            if let mid = firstCapture(in: text, pattern: #"[?&]songmid=([0-9A-Za-z]+)"#) {
                return .qqSong(mid: mid)
            }
        }

        // 4. Kugou share link
        if text.localizedCaseInsensitiveContains("kugou.com"),
           let url = firstMatch(in: text, pattern: #"https?://[^\s]+"#) {
            return .kugouShare(url: url)
        }

        // 5. Standalone or embedded Bilibili BV id (case-sensitive with alphanumeric boundaries)
        if let bv = firstMatch(in: text, pattern: #"(?<![0-9A-Za-z])BV1[0-9A-Za-z]{9}(?![0-9A-Za-z])"#, caseSensitive: true),
           let range = text.range(of: bv) {
            let tail = String(text[range.upperBound...].prefix { !$0.isWhitespace && $0 != "#" })
            let page = firstCapture(in: tail, pattern: #"[?&]p=(\d+)(?!\d)"#).flatMap(Int.init)
            return .bilibiliVideo(bvid: bv, page: page.flatMap { $0 > 0 ? $0 : nil })
        }

        return nil
    }

    private static func firstMatch(in text: String, pattern: String, caseSensitive: Bool = false) -> String? {
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let swiftRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[swiftRange])
    }
}

// MARK: - SearchClient Extensions

extension SearchClient {
    private static func normalizedURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") {
            return URL(string: "https:" + trimmed)
        }
        return URL(string: trimmed.replacingOccurrences(of: "http://", with: "https://"))
    }

    private static func neteaseHeaders(cookie: String? = nil) -> [String: String] {
        var headers = ["Referer": "https://music.163.com/"]
        if let cookie, !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            headers["Cookie"] = cookie
        }
        return headers
    }

    // MARK: 011 Search Categories

    func searchNeteasePlaylists(keyword: String, page: Int = 1, pageSize: Int = 20) async throws -> [SearchPlaylistResult] {
        let p = max(1, page), n = max(1, pageSize)
        let k = encoded(keyword).replacingOccurrences(of: "%20", with: "+")
        let path = "https://music.163.com/api/cloudsearch/pc?s=\(k)&type=1000&offset=\((p - 1) * n)&limit=\(n)"
        let root = try await get(path, headers: Self.neteaseHeaders())
        let rows = root.object("result").rows("playlists")
        return rows.compactMap { row in
            let id = row.string("id")
            let name = row.string("name")
            guard !id.isEmpty, !name.isEmpty else { return nil }
            let cover = Self.normalizedURL(row.string("coverImgUrl"))
            let count = Int(row.string("trackCount")) ?? 0
            let creator = row.object("creator").string("nickname")
            return SearchPlaylistResult(id: id, platform: .netease, name: name, coverURL: cover, trackCount: count, creatorName: creator)
        }
    }

    func searchNeteaseArtists(keyword: String, page: Int = 1, pageSize: Int = 20) async throws -> [SearchCreatorResult] {
        let p = max(1, page), n = max(1, pageSize)
        let k = encoded(keyword).replacingOccurrences(of: "%20", with: "+")
        let path = "https://music.163.com/api/cloudsearch/pc?s=\(k)&type=100&offset=\((p - 1) * n)&limit=\(n)"
        let root = try await get(path, headers: Self.neteaseHeaders())
        let rows = root.object("result").rows("artists")
        return rows.compactMap { row in
            let id = row.string("id")
            let name = row.string("name")
            guard !id.isEmpty, !name.isEmpty else { return nil }
            let avatar = Self.normalizedURL(row.string("img1v1Url").isEmpty ? row.string("picUrl") : row.string("img1v1Url"))
            let albumSize = Int(row.string("albumSize")) ?? 0
            let subtitle = albumSize > 0 ? "\(albumSize) 张专辑" : "网易云歌手"
            return SearchCreatorResult(id: id, platform: .netease, name: name, avatarURL: avatar, subtitle: subtitle)
        }
    }

    func searchBiliUsers(keyword: String, page: Int = 1) async throws -> [SearchCreatorResult] {
        let data = try await bili("web-interface/wbi/search/type", params: [
            "search_type": "bili_user",
            "keyword": keyword,
            "page": String(max(1, page))
        ])
        let rows = data.rows("result")
        return rows.compactMap { row in
            let mid = row.string("mid")
            let name = row.string("uname")
            guard !mid.isEmpty, !name.isEmpty else { return nil }
            let avatar = Self.normalizedURL(row.string("upic"))
            let fans = Int(row.string("fans")) ?? 0
            let videos = Int(row.string("videos")) ?? 0
            let subtitle: String
            if fans > 0 {
                subtitle = "\(fans) 粉丝 · \(videos) 投稿"
            } else if videos > 0 {
                subtitle = "\(videos) 投稿"
            } else {
                subtitle = "哔哩哔哩 UP主"
            }
            return SearchCreatorResult(id: mid, platform: .bilibili, name: name, avatarURL: avatar, subtitle: subtitle)
        }
    }

    // MARK: 016 Artist / UP Detail

    func fetchNeteaseArtistDetail(id: String) async throws -> ArtistProfileDetail {
        let root = try await get("https://music.163.com/api/v1/artist/\(encoded(id))", headers: Self.neteaseHeaders())
        let artistObj = root.object("artist")
        let name = artistObj.string("name")
        let avatar = Self.normalizedURL(artistObj.string("picUrl").isEmpty ? artistObj.string("img1v1Url") : artistObj.string("picUrl"))
        let briefDesc = artistObj.string("briefDesc")
        let hotSongs = (try? HomeFeed.parseTracks(root.rows("hotSongs"))) ?? []

        var albums: [ArtistAlbumItem] = []
        var albumsNote: String? = nil
        if let albumRoot = try? await get("https://music.163.com/api/artist/albums/\(encoded(id))?limit=20", headers: Self.neteaseHeaders()) {
            albums = albumRoot.rows("hotAlbums").compactMap { row in
                let albumId = row.string("id")
                let albumName = row.string("name")
                guard !albumId.isEmpty, !albumName.isEmpty else { return nil }
                let cover = Self.normalizedURL(row.string("picUrl"))
                let size = Int(row.string("size")) ?? 0
                var yearText: String? = nil
                if let ms = Double(row.string("publishTime")), ms > 0 {
                    let date = Date(timeIntervalSince1970: ms / 1000)
                    yearText = String(Calendar.current.component(.year, from: date))
                }
                return ArtistAlbumItem(id: albumId, name: albumName, coverURL: cover, publishYear: yearText, trackCount: size)
            }
        } else {
            albumsNote = "专辑列表暂不可用"
        }

        return ArtistProfileDetail(
            id: id,
            platform: .netease,
            name: name.isEmpty ? "网易云歌手" : name,
            avatarURL: avatar,
            briefDesc: briefDesc,
            hotSongs: hotSongs,
            albums: albums,
            albumsNote: albumsNote
        )
    }

    func fetchBiliUploaderDetail(mid: String) async throws -> ArtistProfileDetail {
        var name = ""
        var avatar: URL? = nil
        var sign = ""

        if let info = try? await bili("space/wbi/acc/info", params: ["mid": mid]) {
            name = info.string("name")
            avatar = Self.normalizedURL(info.string("face"))
            sign = info.string("sign")
        }

        let songs = try await uploaderPage(mid: mid, name: name, page: 1).songs

        if name.isEmpty, let firstAuthor = songs.first?.artist, !firstAuthor.isEmpty {
            name = firstAuthor
        }

        return ArtistProfileDetail(
            id: mid,
            platform: .bilibili,
            name: name.isEmpty ? "UP主 \(mid)" : name,
            avatarURL: avatar,
            briefDesc: sign,
            hotSongs: songs,
            albums: [],
            albumsNote: nil
        )
    }

    private func uploaderPage(mid: String, name: String, page: Int) async throws
        -> (songs: [Song], rawCount: Int, total: Int?) {
        let data: JSONObject
        if let wbiArc = try? await bili("space/wbi/arc/search", params: ["mid": mid, "ps": "30", "pn": String(page)]) {
            data = wbiArc
        } else {
            let fallback = try await get("https://api.bilibili.com/x/space/arc/search?mid=\(encoded(mid))&ps=30&pn=\(page)", headers: Self.biliHeaders)
            guard fallback.string("code") == "0" else { throw URLError(.badServerResponse) }
            data = fallback.object("data")
        }

        guard let vlist = data.object("list")["vlist"] as? [JSONObject] else {
            throw IncompletePlaylist()
        }
        let songs: [Song] = vlist.compactMap { row in
            let bvid = row.string("bvid")
            let title = row.string("title")
            guard !bvid.isEmpty, !title.isEmpty else { return nil }
            let author = row.string("author").isEmpty ? name : row.string("author")
            let duration = row.string("length").split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
            return Song(
                platform: .bilibili,
                platformId: bvid,
                title: title,
                artist: author,
                album: nil,
                coverURL: Self.normalizedURL(row.string("pic")),
                duration: duration > 0 ? duration : nil,
                raw: ["bvid": bvid, "mid": mid],
                artistId: mid
            )
        }

        return (songs, vlist.count, Int(data.object("page").string("count")))
    }

    func allUploaderSongs(mid: String, name: String) async throws -> [Song] {
        var songs: [Song] = []
        var seen = Set<String>()
        var page = 1
        var total: Int?
        var loadedRawCount = 0
        while true {
            try Task.checkCancellation()
            let batch = try await uploaderPage(mid: mid, name: name, page: page)
            total = batch.total ?? total
            // 无效条目会被解析层过滤，完整性按原始已拉条数判定。
            loadedRawCount += batch.rawCount
            let added = PlatformPagination.appendUnique(into: &songs, seenIds: &seen, incoming: batch.songs)
            if let total, loadedRawCount >= total { return songs }
            if batch.rawCount < 30 {
                if let total, loadedRawCount < total { throw IncompletePlaylist() }
                return songs
            }
            // 整页都是已见歌曲说明重复分页；整页无效则继续翻页。
            guard added > 0 || batch.songs.isEmpty else { throw IncompletePlaylist() }
            page += 1
        }
    }

    // MARK: 017 Song Wiki (Netease)

    func fetchNeteaseSongWiki(id: String) async throws -> SongWikiDetail {
        let encodedId = encoded(id)
        let headers = Self.neteaseHeaders()

        var description: String? = nil
        var publishYear: String? = nil
        var albumName: String? = nil

        if let detailRoot = try? await get("https://music.163.com/api/song/detail?ids=%5B\(encodedId)%5D", headers: headers),
           let track = detailRoot.rows("songs").first {
            let al = track.object("album")
            let alName = al.string("name")
            if !alName.isEmpty { albumName = alName }
            if let ms = Double(al.string("publishTime")), ms > 0 {
                let date = Date(timeIntervalSince1970: ms / 1000)
                publishYear = "\(Calendar.current.component(.year, from: date)) 年发行"
            }
            if let alias = track["alias"] as? [String], !alias.isEmpty {
                description = alias.joined(separator: " / ")
            }
        }

        var similarSongs: [Song] = []
        if let simiRoot = try? await get("https://music.163.com/api/v1/discovery/simiSong?id=\(encodedId)", headers: headers) {
            similarSongs = (try? HomeFeed.parseTracks(simiRoot.rows("songs"))) ?? []
        }
        if similarSongs.isEmpty,
           let simiRoot = try? await get("https://music.163.com/api/discovery/simiSong?id=\(encodedId)", headers: headers) {
            similarSongs = (try? HomeFeed.parseTracks(simiRoot.rows("songs"))) ?? []
        }

        var relatedPlaylists: [SearchPlaylistResult] = []
        if let plRoot = try? await get("https://music.163.com/api/discovery/simiPlaylist?id=\(encodedId)", headers: headers) {
            relatedPlaylists = plRoot.rows("playlists").compactMap { row in
                let plId = row.string("id")
                let plName = row.string("name")
                guard !plId.isEmpty, !plName.isEmpty else { return nil }
                return SearchPlaylistResult(
                    id: plId,
                    platform: .netease,
                    name: plName,
                    coverURL: Self.normalizedURL(row.string("coverImgUrl")),
                    trackCount: Int(row.string("trackCount")) ?? 0,
                    creatorName: row.object("creator").string("nickname")
                )
            }
        }

        return SongWikiDetail(
            description: description,
            publishYear: publishYear,
            albumName: albumName,
            similarSongs: similarSongs,
            relatedPlaylists: relatedPlaylists
        )
    }

    // MARK: 012 Direct Fetch by ID

    func fetchNeteaseSongById(_ id: String) async throws -> Song? {
        let root = try await get("https://music.163.com/api/song/detail?ids=%5B\(encoded(id))%5D", headers: Self.neteaseHeaders())
        return try HomeFeed.parseTracks(root.rows("songs")).first
    }

    func fetchBiliVideoByBvid(_ bvid: String, page: Int? = nil) async throws -> Song? {
        let data = try await biliView(["bvid": bvid])
        return try Self.parseBiliVideo(data, bvid: bvid, page: page)
    }

    static func parseBiliVideo(_ data: JSONObject, bvid: String, page: Int?) throws -> Song? {
        let part = try BiliVideoPart.select(data, cid: nil, page: page ?? 1, title: "")
        let title = data.string("title")
        guard !title.isEmpty else { return nil }
        let owner = data.object("owner")
        let mid = owner.string("mid")
        return Song(
            platform: .bilibili,
            platformId: bvid,
            title: part.page > 1 && !part.title.isEmpty ? part.title : title,
            artist: owner.string("name"),
            album: nil,
            coverURL: Self.normalizedURL(data.string("pic")),
            duration: part.duration ?? Double(data.string("duration")),
            raw: ["bvid": bvid, "mid": mid, "aid": String(part.aid), "cid": String(part.cid),
                  "p": String(part.page), "biliResolved": "1"],
            artistId: mid.isEmpty ? nil : mid
        )
    }

    // MARK: 007 Discover Daily Recommend / Private FM / Toplist

    func fetchNeteaseDailyRecommend(cookie: String) async throws -> [Song] {
        let headers = Self.neteaseHeaders(cookie: cookie)
        if let root = try? await get("https://music.163.com/api/v1/discovery/recommend/songs", headers: headers) {
            let rows = root.object("data").rows("dailySongs")
            if !rows.isEmpty {
                return try HomeFeed.parseTracks(rows)
            }
            let alt = root.rows("recommend")
            if !alt.isEmpty {
                return try HomeFeed.parseTracks(alt)
            }
        }
        let fallback = try await get("https://music.163.com/api/v2/discovery/recommend/songs", headers: headers)
        let rows = fallback.object("data").rows("dailySongs")
        if !rows.isEmpty { return try HomeFeed.parseTracks(rows) }
        let recommend = fallback.rows("recommend")
        if !recommend.isEmpty { return try HomeFeed.parseTracks(recommend) }
        throw URLError(.userAuthenticationRequired)
    }

    func fetchNeteasePrivateFM(cookie: String) async throws -> [Song] {
        let headers = Self.neteaseHeaders(cookie: cookie)
        let root = try await get("https://music.163.com/api/v1/radio/get", headers: headers)
        let rows = root.rows("data")
        guard !rows.isEmpty else { throw URLError(.userAuthenticationRequired) }
        return try HomeFeed.parseTracks(rows)
    }

    func fetchNeteaseToplists() async throws -> [HomePlaylist] {
        let root = try await get("https://music.163.com/api/toplist", headers: Self.neteaseHeaders())
        return root.rows("list").compactMap(HomePlaylist.init)
    }
}
