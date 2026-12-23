import Foundation

struct LyricCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let source: String
    let accessKey: String
}

struct LyricsClient: Sendable {
    var client = SearchClient()

    func lyrics(_ song: Song, preferWords: Bool) async throws -> [LyricLine] {
        let id = encoded(song.platformId)
        switch song.platform {
        case .netease:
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
        case .qq:
            let result = try await client.qq("music.musichallSong.PlayLyricInfo", "GetPlayLyricInfo",
                                             ["songMID": song.platformId, "trans": 1, "qrc": 0, "crypt": 0])
            let text = Self.decode(result.string("lyric"))
            let trans = Self.decode(result.string("trans"))
            return Self.mergeTracks(base: Self.lineLyrics(text), translationLRC: trans, romanizationLRC: "")
        case .kugou:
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
        default:
            return []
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
