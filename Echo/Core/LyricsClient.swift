import Foundation

struct LyricsClient: Sendable {
    var client = SearchClient()

    func lyrics(_ song: Song) async throws -> [(time: TimeInterval, text: String)] {
        let id = encoded(song.platformId)
        let text: String
        switch song.platform {
        case .netease:
            let root = try await client.get("https://music.163.com/api/song/lyric?id=\(id)&lv=-1&tv=-1&rv=-1&yv=-1&ytv=-1&yrv=-1",
                                            headers: ["Referer":"https://music.163.com/"])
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
        return Self.parse(text)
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
