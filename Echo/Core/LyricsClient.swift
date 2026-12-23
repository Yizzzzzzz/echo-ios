import Foundation

struct LyricsClient: Sendable {
    var client = SearchClient()

    func lyrics(_ song: Song, preferWords: Bool) async throws -> [LyricLine] {
        let id = encoded(song.platformId)
        let text: String
        switch song.platform {
        case .netease:
            let base = "https://music.163.com/api/song/lyric"
            let params = "?id=\(id)&lv=-1&tv=-1&rv=-1&yv=-1&ytv=-1&yrv=-1"
            let headers = ["Referer": "https://music.163.com/"]
            if preferWords, let result = try? await client.get(base + "/v1" + params, headers: headers, timeout: 5) {
                let lines = Self.parseYRC(result.object("yrc").string("lyric"))
                if !lines.isEmpty { return lines }
                let fallback = result.object("lrc").string("lyric")
                if !fallback.isEmpty { return Self.lineLyrics(fallback) }
            }
            let root = try await client.get(base + params, headers: headers)
            if preferWords {
                let lines = Self.parseYRC(root.object("yrc").string("lyric"))
                if !lines.isEmpty { return lines }
            }
            text = root.object("lrc").string("lyric")
        case .qq:
            let result = try await client.qq("music.musichallSong.PlayLyricInfo", "GetPlayLyricInfo",
                                             ["songMID":song.platformId, "trans":1, "qrc":0, "crypt":0])
            text = Self.decode(result.string("lyric"))
        case .kugou:
            let args = query(["ver":"1", "man":"yes", "client":"pc", "keyword":song.artist + " - " + song.title,
                              "duration":String(Int(exactly: ((song.duration ?? 0)*1000).rounded()) ?? 0),
                              "hash":song.raw["hash"] ?? ""])
            let root = try await client.get("https://lyrics.kugou.com/search?" + args)
            guard let match = root.rows("candidates").first else { return [] }
            let params = query(["ver":"1", "client":"pc", "id":match.string("id"), "accesskey":match.string("accesskey"),
                                "fmt":"lrc", "charset":"utf8"])
            let data = try await client.get("https://lyrics.kugou.com/download?" + params)
            text = Self.decode(data.string("content"))
        default: return []
        }
        return Self.lineLyrics(text)
    }

    private static func lineLyrics(_ text: String) -> [LyricLine] {
        parse(text).enumerated().map {
            LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text, words: [])
        }
    }

    private static func decode(_ text: String) -> String {
        if text.contains("[") { return text }
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ lrc: String) -> [(time: TimeInterval, text: String)] {
        guard let tag = try? NSRegularExpression(pattern: #"\[([0-9]+):([0-9]{1,2})(?:[.:]([0-9]+))?\]"#) else { return [] }
        var offset = 0.0
        var lines = [(Double,String)]()
        for line in lrc.components(separatedBy: .newlines) {
            if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") {
                offset = (Double(line.dropFirst(8).dropLast()) ?? 0)/1000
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
                let seconds = (Double(component(1)) ?? 0)*60 + (Double(component(2)) ?? 0)
                lines.append((seconds + (Double("0." + component(3)) ?? 0), text))
            }
        }
        return lines.sorted { $0.0 < $1.0 }.map { (max(0, $0.0 + offset), $0.1) }
    }
}

struct LyricWord: Equatable, Sendable {
    let time: Double
    let duration: Double
    let text: String

    func progress(at time: Double) -> Double {
        guard duration > 0 else { return time >= self.time ? 1 : 0 }
        return min(1, max(0, (time - self.time) / duration))
    }
}

struct LyricLine: Identifiable, Equatable, Sendable {
    let id: Int
    let time: Double
    let text: String
    let words: [LyricWord]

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
