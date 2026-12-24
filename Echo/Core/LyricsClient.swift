import Foundation

struct LyricCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let source: String
    let accessKey: String
}

struct LyricFetchResult: Sendable {
    let lines: [LyricLine]
    let sourceKey: LyricOffsetSourceKey?
    let sourceLabel: String
}

struct LyricsClient: Sendable {
    var client = SearchClient()

    func lyrics(_ song: Song, preferWords: Bool) async throws -> [LyricLine] {
        let result = try await fetchLyrics(song, preferWords: preferWords, sourceOverride: nil)
        return result.lines
    }

    /// 080 / 081 按优先来源尝试获取歌词，失败自动回退；B站歌曲优先尝试 CC/AI 字幕。
    func fetchLyrics(
        _ song: Song,
        preferWords: Bool,
        sourceOverride: LyricSourcePreference? = nil
    ) async throws -> LyricFetchResult {
        // 081 B站字幕作歌词
        if song.platform == .bilibili,
           (sourceOverride == nil || sourceOverride == .auto),
           EchoPlayerStorageKeys.isBiliSubtitleAsLyricsEnabled {
            let subLines = await fetchBilibiliSubtitles(song)
            if !subLines.isEmpty {
                return LyricFetchResult(lines: subLines, sourceKey: .bilibili, sourceLabel: "B站字幕")
            }
        }

        let preferred = sourceOverride ?? LyricSourcePreference.current
        if preferred != .auto {
            if let explicit = await fetchFromSource(preferred, song: song, preferWords: preferWords), !explicit.lines.isEmpty {
                return explicit
            }
        }

        // 自动回退顺序：原生平台 -> 酷狗关键词 -> LRCLIB
        let nativeSource: LyricSourcePreference? = {
            switch song.platform {
            case .netease: return .netease
            case .qq: return .qq
            case .kugou: return .kugou
            default: return nil
            }
        }()

        var fallbackOrder: [LyricSourcePreference] = []
        if let native = nativeSource { fallbackOrder.append(native) }
        for candidate in [LyricSourcePreference.kugou, .lrclib] where !fallbackOrder.contains(candidate) {
            fallbackOrder.append(candidate)
        }

        for source in fallbackOrder where source != preferred {
            if let result = await fetchFromSource(source, song: song, preferWords: preferWords), !result.lines.isEmpty {
                return result
            }
        }

        return LyricFetchResult(lines: [], sourceKey: nil, sourceLabel: "无歌词")
    }

    private func fetchFromSource(
        _ source: LyricSourcePreference,
        song: Song,
        preferWords: Bool
    ) async -> LyricFetchResult? {
        switch source {
        case .auto:
            return nil
        case .amll:
            // AMLL 公开索引在无镜像配置下暂不可用，诚实跳过
            return nil
        case .netease:
            guard let targetSong = await resolveCrossPlatformSong(for: song, target: .netease) else { return nil }
            let lines = (try? await fetchNeteaseLyrics(targetSong, preferWords: preferWords)) ?? []
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .netease, sourceLabel: "网易云")
        case .qq:
            guard let targetSong = await resolveCrossPlatformSong(for: song, target: .qq) else { return nil }
            let lines = (try? await fetchQQLyrics(targetSong)) ?? []
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .qq, sourceLabel: "QQ音乐")
        case .kugou:
            let lines = (try? await fetchKugouLyrics(song)) ?? []
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .kugou, sourceLabel: "酷狗")
        case .lrclib:
            let lines = (try? await fetchLRCLIBLyrics(song)) ?? []
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .lrclib, sourceLabel: "LRCLIB")
        }
    }

    private func resolveCrossPlatformSong(for song: Song, target: Platform) async -> Song? {
        if song.platform == target { return song }
        let keyword = [song.title, song.artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return nil }
        guard let candidates = try? await client.search(
            platform: target,
            keyword: keyword,
            page: 1,
            pageSize: 5,
            includeCovers: false
        ), !candidates.isEmpty else {
            return nil
        }
        let normalizedTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let matched = candidates.first(where: { candidate in
            let title = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let artist = candidate.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let titleMatch = title == normalizedTitle || title.contains(normalizedTitle) || normalizedTitle.contains(title)
            let artistMatch = normalizedArtist.isEmpty || artist.contains(normalizedArtist) || normalizedArtist.contains(artist)
            return titleMatch && artistMatch
        }) {
            return matched
        }
        return candidates.first
    }

    private func fetchNeteaseLyrics(_ song: Song, preferWords: Bool) async throws -> [LyricLine] {
        let id = encoded(song.platformId)
        let base = "https://music.163.com/api/song/lyric"
        let params = "?id=\(id)&lv=-1&tv=-1&rv=-1&yv=-1&ytv=-1&yrv=-1"
        let headers = ["Referer": "https://music.163.com/"]
        if preferWords, let result = try? await client.get(base + "/v1" + params, headers: headers, timeout: 5) {
            let tlyric = result.object("tlyric").string("lyric")
            let romalrc = result.object("romalrc").string("lyric")
            let lines = Self.parseYRC(result.object("yrc").string("lyric"))
            if !lines.isEmpty {
                return Self.mergeTracks(base: lines, translationLRC: tlyric, romanizationLRC: romalrc)
            }
            let fallback = result.object("lrc").string("lyric")
            if !fallback.isEmpty {
                return Self.mergeTracks(base: Self.lineLyrics(fallback), translationLRC: tlyric, romanizationLRC: romalrc)
            }
        }
        let root = try await client.get(base + params, headers: headers)
        let tlyric = root.object("tlyric").string("lyric")
        let romalrc = root.object("romalrc").string("lyric")
        if preferWords {
            let lines = Self.parseYRC(root.object("yrc").string("lyric"))
            if !lines.isEmpty {
                return Self.mergeTracks(base: lines, translationLRC: tlyric, romanizationLRC: romalrc)
            }
        }
        let text = root.object("lrc").string("lyric")
        return Self.mergeTracks(base: Self.lineLyrics(text), translationLRC: tlyric, romanizationLRC: romalrc)
    }

    private func fetchQQLyrics(_ song: Song) async throws -> [LyricLine] {
        let result = try await client.qq("music.musichallSong.PlayLyricInfo", "GetPlayLyricInfo",
                                         ["songMID": song.platformId, "trans": 1, "qrc": 0, "crypt": 0])
        let text = Self.decode(result.string("lyric"))
        let trans = Self.decode(result.string("trans"))
        return Self.mergeTracks(base: Self.lineLyrics(text), translationLRC: trans, romanizationLRC: "")
    }

    private func fetchKugouLyrics(_ song: Song) async throws -> [LyricLine] {
        let args = query(["ver": "1", "man": "yes", "client": "pc", "keyword": song.artist + " - " + song.title,
                          "duration": String(Int(exactly: ((song.duration ?? 0) * 1000).rounded()) ?? 0),
                          "hash": song.raw["hash"] ?? ""])
        let root = try await client.get("https://lyrics.kugou.com/search?" + args)
        guard let match = root.rows("candidates").first else { return [] }
        let params = query(["ver": "1", "client": "pc", "id": match.string("id"), "accesskey": match.string("accesskey"),
                            "fmt": "lrc", "charset": "utf8"])
        let data = try await client.get("https://lyrics.kugou.com/download?" + params)
        let text = Self.decode(data.string("content"))
        return Self.parseDualLRC(text)
    }

    /// 080 LRCLIB 公开歌词接口（lrclib.net/api/get）
    private func fetchLRCLIBLyrics(_ song: Song) async throws -> [LyricLine] {
        var params: [String: String] = [
            "track_name": song.title,
            "artist_name": song.artist
        ]
        if let album = song.album, !album.isEmpty {
            params["album_name"] = album
        }
        if let duration = song.duration, duration > 0 {
            params["duration"] = String(Int(duration.rounded()))
        }
        let urlString = "https://lrclib.net/api/get?" + query(params)
        let root = try await client.get(urlString, headers: ["User-Agent": "Echo-iOS/1.0"], timeout: 8)
        let synced = root.string("syncedLyrics")
        if !synced.isEmpty {
            return Self.parseDualLRC(synced)
        }
        let plain = root.string("plainLyrics")
        if !plain.isEmpty {
            return plain.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .enumerated()
                .map { LyricLine(id: $0.offset, time: Double($0.offset) * 3.0, text: $0.element, words: []) }
        }
        return []
    }

    /// 081 B站 CC/AI 字幕转带时间轴歌词行
    private func fetchBilibiliSubtitles(_ song: Song) async -> [LyricLine] {
        let bvid = encoded(song.platformId)
        guard let view = try? await client.get("https://api.bilibili.com/x/web-interface/view?bvid=" + bvid, headers: SearchClient.biliHeaders) else {
            return []
        }
        let cid = view.object("data").string("cid")
        guard !cid.isEmpty else { return [] }

        var subtitles: [JSONObject] = []
        if let wbi = try? await client.bili("player/wbi/v2", params: ["bvid": song.platformId, "cid": cid]) {
            subtitles = wbi.object("subtitle").rows("subtitles")
        }
        if subtitles.isEmpty,
           let v2 = try? await client.get("https://api.bilibili.com/x/player/v2?bvid=\(bvid)&cid=\(encoded(cid))", headers: SearchClient.biliHeaders) {
            subtitles = v2.object("data").object("subtitle").rows("subtitles")
        }
        guard !subtitles.isEmpty else { return [] }

        // 优先选择中文（含 ai-zh / zh-CN / zh-Hans / zh-Hant）
        let selected = subtitles.first(where: { row in
            let lan = row.string("lan").lowercased()
            let doc = row.string("lan_doc")
            return (lan.contains("zh") || doc.contains("中文")) && !row.string("subtitle_url").isEmpty
        }) ?? subtitles.first(where: { !$0.string("subtitle_url").isEmpty })

        guard let rawURL = selected?.string("subtitle_url"), !rawURL.isEmpty else { return [] }
        let normalizedURL = rawURL.hasPrefix("//") ? "https:" + rawURL : rawURL
        guard let subRoot = try? await client.get(normalizedURL, headers: SearchClient.biliHeaders, timeout: 8) else {
            return []
        }
        let body = subRoot.rows("body")
        return body.enumerated().compactMap { idx, item in
            let content = item.string("content").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { return nil }
            let from = Double(item.string("from")) ?? 0
            return LyricLine(id: idx, time: max(0, from), text: content, words: [])
        }
    }

    /// Searches candidate lyrics from Kugou lyrics API (works as a general keyword fallback too).
    func searchCandidates(keyword: String, duration: TimeInterval?, hash: String = "") async throws -> [LyricCandidate] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let args = query([
            "ver": "1",
            "man": "yes",
            "client": "pc",
            "keyword": trimmed,
            "duration": String(Int(exactly: ((duration ?? 0) * 1000).rounded()) ?? 0),
            "hash": hash
        ])
        let root = try await client.get("https://lyrics.kugou.com/search?" + args)
        return root.rows("candidates").prefix(15).compactMap { row in
            let id = row.string("id")
            let key = row.string("accesskey")
            guard !id.isEmpty, !key.isEmpty else { return nil }
            let songTitle = row.string("song").isEmpty ? trimmed : row.string("song")
            let singer = row.string("singer")
            return LyricCandidate(id: id, title: songTitle, artist: singer, source: "酷狗歌词", accessKey: key)
        }
    }

    func downloadCandidate(_ candidate: LyricCandidate) async throws -> String {
        let params = query([
            "ver": "1",
            "client": "pc",
            "id": candidate.id,
            "accesskey": candidate.accessKey,
            "fmt": "lrc",
            "charset": "utf8"
        ])
        let data = try await client.get("https://lyrics.kugou.com/download?" + params)
        return Self.decode(data.string("content"))
    }

    static func lineLyrics(_ text: String) -> [LyricLine] {
        parse(text).enumerated().map {
            LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text, words: [])
        }
    }

    /// 078 判断是否为作词/作曲/编曲/制作人等制作人员信息行
    static func isCreditLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let pattern = #"^(作词|作曲|编曲|制作人|词|曲|混音|母带|录音|监制|出品|和声|统筹|配唱|企划|人声编辑|OP|SP|Lyricist|Composer|Arranger|Producer)\s*[:：]"#
        return trimmed.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func filterCreditLines(_ lines: [LyricLine], enabled: Bool = EchoPlayerStorageKeys.isFilterLyricCreditsEnabled) -> [LyricLine] {
        guard enabled else { return lines }
        return lines.filter { !isCreditLine($0.text) }
    }

    /// Parses LRC text where lines sharing the same timestamp (within 0.1s) are treated as
    /// original + translation (+ optional romanization).
    static func parseDualLRC(_ text: String) -> [LyricLine] {
        let parsed = parse(text)
        guard !parsed.isEmpty else { return [] }
        var grouped: [(time: TimeInterval, texts: [String])] = []
        for item in parsed {
            if let last = grouped.last, abs(last.time - item.time) < 0.12 {
                grouped[grouped.count - 1].texts.append(item.text)
            } else {
                grouped.append((item.time, [item.text]))
            }
        }
        return grouped.enumerated().map { idx, row in
            let original = row.texts[0]
            let trans = row.texts.count > 1 ? row.texts[1] : nil
            let roma = row.texts.count > 2 ? row.texts[2] : nil
            return LyricLine(id: idx, time: row.time, text: original, words: [], translation: trans, romanization: roma)
        }
    }

    /// Merges separate translation / romanization LRC tracks into base lyric lines by closest timestamp (<= 0.55s).
    static func mergeTracks(base: [LyricLine], translationLRC: String, romanizationLRC: String) -> [LyricLine] {
        guard !base.isEmpty else { return [] }
        let transItems = translationLRC.isEmpty ? [] : parse(translationLRC)
        let romaItems = romanizationLRC.isEmpty ? [] : parse(romanizationLRC)
        guard !transItems.isEmpty || !romaItems.isEmpty else { return base }

        func match(in items: [(time: TimeInterval, text: String)], for time: Double) -> String? {
            guard !items.isEmpty else { return nil }
            var bestText: String?
            var bestDelta = 0.55
            for item in items {
                let delta = abs(item.time - time)
                if delta <= bestDelta {
                    bestDelta = delta
                    bestText = item.text
                }
            }
            return bestText
        }

        return base.map { line in
            LyricLine(
                id: line.id,
                time: line.time,
                text: line.text,
                words: line.words,
                translation: line.translation ?? match(in: transItems, for: line.time),
                romanization: line.romanization ?? match(in: romaItems, for: line.time)
            )
        }
    }

    /// Formats lyric lines back into editable LRC text.
    static func formatLRC(_ lines: [LyricLine]) -> String {
        var output: [String] = []
        for line in lines {
            let tag = formatTimestamp(line.time)
            output.append("\(tag)\(line.text)")
            if let trans = line.translation, !trans.isEmpty {
                output.append("\(tag)\(trans)")
            }
            if let roma = line.romanization, !roma.isEmpty {
                output.append("\(tag)\(roma)")
            }
        }
        return output.joined(separator: "\n")
    }

    private static func formatTimestamp(_ time: TimeInterval) -> String {
        let clamped = max(0, time)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "[%02d:%05.2f]", mins, secs)
    }

    private static func decode(_ text: String) -> String {
        if text.contains("[") { return text }
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ lrc: String) -> [(time: TimeInterval, text: String)] {
        guard let tag = try? NSRegularExpression(pattern: #"\[([0-9]+):([0-9]{1,2})(?:[.:]([0-9]+))?\]"#) else { return [] }
        var offset = 0.0
        var lines = [(Double, String)]()
        for line in lrc.components(separatedBy: .newlines) {
            if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") {
                offset = (Double(line.dropFirst(8).dropLast()) ?? 0) / 1000
                continue
            }
            let input = line as NSString
            let tags = tag.matches(in: line, range: NSRange(location: 0, length: input.length))
            guard let last = tags.last else { continue }
            let text = input.substring(from: NSMaxRange(last.range)).trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            for match in tags {
                func component(_ i: Int) -> String {
                    let range = match.range(at: i)
                    return range.location == NSNotFound ? "" : input.substring(with: range)
                }
                let seconds = (Double(component(1)) ?? 0) * 60 + (Double(component(2)) ?? 0)
                lines.append((seconds + (Double("0." + component(3)) ?? 0), text))
            }
        }
        return lines.sorted { $0.0 < $1.0 }.map { (max(0, $0.0 + offset), $0.1) }
    }
}

struct LyricWord: Equatable, Codable, Sendable {
    let time: Double
    let duration: Double
    let text: String

    func progress(at time: Double) -> Double {
        guard duration > 0 else { return time >= self.time ? 1 : 0 }
        return min(1, max(0, (time - self.time) / duration))
    }
}

struct LyricLine: Identifiable, Equatable, Codable, Sendable {
    let id: Int
    let time: Double
    let text: String
    let words: [LyricWord]
    let translation: String?
    let romanization: String?

    init(
        id: Int,
        time: Double,
        text: String,
        words: [LyricWord],
        translation: String? = nil,
        romanization: String? = nil
    ) {
        self.id = id
        self.time = time
        self.text = text
        self.words = words
        self.translation = translation
        self.romanization = romanization
    }

    // Positive offsets delay the displayed lyric.
    func seekTime(offset: Double) -> Double { max(0, time + offset) }

    static func activeIndex(in lines: [LyricLine], at time: Double, offset: Double) -> Int? {
        lines.lastIndex { $0.time + offset <= time }
    }
}

extension LyricsClient {
    static func parseYRC(_ text: String) -> [LyricLine] {
        guard let header = try? NSRegularExpression(pattern: #"^\[(\d+),\d+\]"#),
              let tag = try? NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)"#) else { return [] }
        var rows: [(Double, [LyricWord])] = []
        for line in text.components(separatedBy: .newlines) {
            let input = line as NSString
            let range = NSRange(location: 0, length: input.length)
            guard let start = header.firstMatch(in: line, range: range),
                  let ms = Double(input.substring(with: start.range(at: 1))), ms.isFinite else { continue }
            let tags = tag.matches(in: line, range: range)
            var words: [LyricWord] = []
            for (i, match) in tags.enumerated() {
                let from = NSMaxRange(match.range)
                let to = i + 1 < tags.count ? tags[i + 1].range.location : input.length
                guard from < to,
                      let time = Double(input.substring(with: match.range(at: 1))), time.isFinite,
                      let duration = Double(input.substring(with: match.range(at: 2))), duration.isFinite else { continue }
                let word = input.substring(with: NSRange(location: from, length: to - from))
                words.append(LyricWord(time: time / 1000, duration: duration / 1000, text: word))
            }
            if !words.isEmpty { rows.append((ms / 1000, words)) }
        }
        return rows.sorted { $0.0 < $1.0 }.enumerated().map { index, row in
            LyricLine(id: index, time: row.0, text: row.1.map(\.text).joined(), words: row.1)
        }
    }
}
