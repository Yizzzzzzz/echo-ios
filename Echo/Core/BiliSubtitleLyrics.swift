import Foundation
import CoreFoundation

struct BiliSubtitleOverride: Codable, Equatable, Sendable {
    var biliSubtitleEnabled: Bool?
    var biliSubtitleLanguage: String?
    var biliSubtitleAiOnly: Bool?
    // Some type=1 tracks share a language code with a human upload.
    var trackID: String?
    var trackIsAI: Bool?

    func defersToManualLyrics(_ text: String?) -> Bool {
        biliSubtitleEnabled == nil && text != nil
    }

    mutating func select(_ track: BiliSubtitleTrack?) {
        biliSubtitleEnabled = true
        biliSubtitleLanguage = track?.language ?? ""
        trackID = track?.id
        trackIsAI = track?.isAI
    }

    static func load(_ id: String, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: "echo.lyrics.cc." + id),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(_ id: String, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "echo.lyrics.cc." + id)
    }
}

struct BiliSubtitlePreference: Hashable, Sendable {
    var language = ""
    var allowAI = true
    var trackID: String?
    var trackIsAI: Bool?
}

/// Both the player's synchronous path and the generic fetcher use this snapshot.
/// A saved empty string is a deliberate manual result.
struct LyricSelection: Sendable {
    let manual: String?
    let subtitles: BiliSubtitlePreference?

    init(song: Song, source: LyricSourcePreference?, choice: BiliSubtitleOverride? = nil,
         defaults: UserDefaults = .standard) {
        let isBili = song.isBiliSubtitleEligible
        let text = (source == nil || (isBili && source == .auto)) ? LyricsOverrideStore.overrideText(for: song.id, defaults: defaults) : nil
        manual = text
        guard isBili, source == nil || source == .auto else { subtitles = nil; return }
        let choice = choice ?? BiliSubtitleOverride.load(song.id, defaults: defaults)
        let global = defaults.object(forKey: EchoPlayerStorageKeys.biliSubtitleAsLyrics) as? Bool ?? true
        guard choice.biliSubtitleEnabled ?? global, !choice.defersToManualLyrics(text) else {
            subtitles = nil
            return
        }
        subtitles = BiliSubtitlePreference(
            language: choice.biliSubtitleLanguage ?? defaults.string(forKey: EchoPlayerStorageKeys.biliSubtitleLanguage) ?? "",
            allowAI: choice.biliSubtitleAiOnly ?? (defaults.object(forKey: EchoPlayerStorageKeys.biliSubtitleAiOnly) as? Bool ?? true),
            trackID: choice.trackID, trackIsAI: choice.trackIsAI
        )
    }

    var manualResult: LyricFetchResult? {
        manual.map { LyricFetchResult(lines: LyricsClient.parseDualLRC($0), sourceKey: nil, sourceLabel: "自定义歌词") }
    }
}

struct BiliSubtitleTrack: Equatable, Sendable, Identifiable {
    let id: String
    let language: String
    let title: String
    let url: URL
    let isAI: Bool
    var badge: String { isAI ? "AI 字幕" : language }

    init?(_ row: JSONObject) {
        guard let url = Self.trustedURL(row.string("subtitle_url")) else { return nil }
        self.url = url
        language = row.string("lan")
        title = row.string("lan_doc").isEmpty ? language : row.string("lan_doc")
        isAI = row.string("type") == "1" || language.lowercased().hasPrefix("ai-")
        let rawID = row.string("id_str").isEmpty ? row.string("id") : row.string("id_str")
        id = rawID.isEmpty || rawID == "0" ? "\(language):\(isAI):\(title)" : rawID
    }

    static func trustedURL(_ raw: String) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("\\") else { return nil }
        if value.hasPrefix("//") { value = "https:" + value }
        else if value.lowercased().hasPrefix("http://") { value = "https://" + value.dropFirst(7) }
        else if !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              ["hdslb.com", "bilibili.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return nil }
        return url
    }

    private static func base(_ code: String) -> String {
        let normalized = code.lowercased()
        let bare = normalized.hasPrefix("ai-") ? normalized.dropFirst(3) : normalized[...]
        return String(bare.prefix { $0 != "-" && $0 != "_" })
    }

    private static func script(_ code: String) -> String? {
        let parts = code.lowercased().split { $0 == "-" || $0 == "_" }
        if parts.contains(where: { ["hant", "tw", "hk", "mo"].contains($0) }) { return "hant" }
        if parts.contains(where: { ["hans", "cn", "sg"].contains($0) }) { return "hans" }
        return nil
    }

    func matches(_ pref: BiliSubtitlePreference) -> Bool {
        let wanted = pref.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isAI == (pref.trackIsAI ?? wanted.hasPrefix("ai-")) else { return false }
        if wanted.isEmpty { return pref.trackID == id }
        if language.lowercased() == wanted { return true }
        guard !isAI, Self.base(language) == Self.base(wanted) else { return false }
        if Self.base(wanted) == "zh", let target = Self.script(wanted), let actual = Self.script(language) {
            return target == actual
        }
        return true
    }

    static func candidates(_ tracks: [Self], _ pref: BiliSubtitlePreference) -> [Self] {
        let wanted = pref.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func rank(_ track: Self) -> (Int, Int, String) {
            if track.matches(pref) {
                let exact = track.language.lowercased() == wanted
                return (track.id == pref.trackID ? 0 : (exact ? 1 : 2), track.isAI ? 1 : 0, track.language)
            }
            return (base(track.language) == "zh" ? 3 : 4, track.isAI ? 1 : 0, track.language)
        }
        return tracks.filter { !$0.isAI || pref.allowAI || $0.matches(pref) }
            .sorted { rank($0) < rank($1) }
    }

    func translation(in tracks: [Self], allowAI: Bool) -> Self? {
        let primary = Self.base(language)
        guard !primary.isEmpty else { return nil }
        return tracks.filter {
            let other = Self.base($0.language)
            return !other.isEmpty && other != primary && (allowAI || !$0.isAI)
        }.min { ($0.isAI ? 1 : 0, $0.language) < ($1.isAI ? 1 : 0, $1.language) }
    }
}

struct BiliSubtitleCue: Equatable, Sendable {
    let start: Int64
    var end: Int64
    let text: String

    private static let edgeNotes = try! NSRegularExpression(
        pattern: #"^(?:[♩♪♫♬🎵🎶][\uFE0E\uFE0F]?|\s)+|(?:[♩♪♫♬🎵🎶][\uFE0E\uFE0F]?|\s)+$"#
    )

    private static func millis(_ row: JSONObject, _ key: String) -> Int64? {
        if let value = row[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() { return nil }
        guard let seconds = Double(row.string(key)), seconds.isFinite, seconds >= 0 else { return nil }
        return Int64(exactly: (seconds * 1000).rounded())
    }

    static func parse(_ rows: [JSONObject]) -> [Self] {
        let cues = rows.compactMap { row -> Self? in
            guard let start = millis(row, "from"), let content = row["content"] as? String else { return nil }
            let text = content.components(separatedBy: .newlines).map {
                edgeNotes.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: "")
            }.filter { !$0.isEmpty }.joined(separator: "\n")
            guard !text.isEmpty else { return nil }
            return Self(start: start, end: max(start + 1, millis(row, "to") ?? start), text: text)
        }.sorted { $0.start < $1.start }

        var result = [Self]()
        for cue in cues {
            if result.last?.start == cue.start && result.last?.text == cue.text { continue }
            result.append(cue)
        }
        // Clip each group to the next distinct start before dropping translation metadata.
        var nextStart = Int64.max
        for i in result.indices.reversed() {
            if i + 1 < result.count, result[i + 1].start != result[i].start {
                nextStart = result[i + 1].start
            }
            result[i].end = min(result[i].end, nextStart)
        }
        return result
    }

    private static let credits: Set<String> = Set("""
        作词 作詞 作曲 编曲 編曲 制作人 製作人 制作 製作 出品 出品人 联合出品 聯合出品 营销 營銷 策划 策劃
        企划 企劃 监制 監製 统筹 統籌 发行 發行 混音 母带 母帶 录音 錄音 和声 和聲 和音 配唱 演唱 原唱
        词 詞 曲 吉他 贝斯 貝斯 鼓 键盘 鍵盤 弦乐 弦樂 录音师 錄音師 混音师 混音師 母带工程师 制作公司
        版权 版權 鸣谢 鳴謝 特别鸣谢 特別鳴謝 op sp lyricist composer arranger producer mixing mastering
        recording vocal guitar bass drums keyboard strings
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    private var isTranslation: Bool {
        let compact = text.filter { !$0.isWhitespace }
        if compact.count >= 2 && compact.allSatisfy({ $0 == "/" || $0 == "／" }) { return false }
        if let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }),
           Self.credits.contains(text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()) { return false }
        return true
    }

    static func lines(_ original: [Self], translations: [Self]) -> [LyricLine] {
        let usable = translations.filter(\.isTranslation)
        var first = 0
        return original.enumerated().map { index, cue in
            while first < usable.count && usable[first].end <= cue.start { first += 1 }
            var matches = [String]()
            for other in usable[first...] {
                if other.start >= cue.end { break }
                let overlap = min(cue.end, other.end) - max(cue.start, other.start)
                let shorter = min(cue.end - cue.start, other.end - other.start)
                if overlap > 0 && overlap >= (shorter + 1) / 2 { matches.append(other.text) }
            }
            return LyricLine(id: index, time: Double(cue.start) / 1000, text: cue.text, words: [],
                             translation: matches.isEmpty ? nil : matches.joined(separator: "\n"),
                             endTime: Double(cue.end) / 1000, isSubtitle: true)
        }
    }
}
