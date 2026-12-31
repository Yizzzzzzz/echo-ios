import Compression
import CryptoKit
import Foundation

struct LyricCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let source: String
    let accessKey: String
}

struct LyricFetchResult: Codable, Equatable, Sendable {
    let lines: [LyricLine]
    let sourceKey: LyricOffsetSourceKey?
    let sourceLabel: String
}

struct LyricsClient: Sendable {
    var client = SearchClient()
    var cache = LyricsCache.shared
    var finalCache: FinalLyricsCache? = .shared
    var subtitleLoader: @MainActor @Sendable () -> BiliSubtitleLoader = { .shared }
    var ximalayaTranscriptFetcher: (@Sendable (String, String?) async throws -> String?)? = nil

    static func supportsCrossPlatformLyrics(for platform: Platform) -> Bool {
        switch platform {
        case .ximalaya:
            return false
        case .kugou, .kuwo, .netease, .bilibili, .migu, .qq:
            return true
        }
    }

    static func staticTranscriptLines(from text: String?) -> [LyricLine] {
        guard let text else { return [] }
        let paragraphs = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return paragraphs.enumerated().map { index, paragraph in
            LyricLine(id: index, time: 0, text: paragraph, words: [])
        }
    }

    func lyrics(_ song: Song, preferWords: Bool, forceRefresh: Bool = false) async throws -> [LyricLine] {
        let result = try await fetchLyrics(song, preferWords: preferWords, forceRefresh: forceRefresh)
        return result.lines
    }

    typealias LinePreview = @MainActor @Sendable (LyricFetchResult) -> Void

    /// Resolve manual lyrics and CC before touching external word or translation caches.
    func fetchLyrics(
        _ song: Song,
        preferWords: Bool,
        sourceOverride: LyricSourcePreference? = nil,
        forceRefresh: Bool = false,
        selection: LyricSelection? = nil,
        downloadedAudio: URL? = nil,
        isCurrent: (@Sendable () -> Bool)? = nil,
        onLineLyrics: LinePreview? = nil
    ) async throws -> LyricFetchResult {
        func checkCurrent() -> Bool {
            !Task.isCancelled && (isCurrent?() ?? true)
        }

        // 喜马拉雅有声内容不走跨平台歌词匹配、不查 FinalLyricsCache 跨平台结果，仅展示声音静态文稿。
        if !Self.supportsCrossPlatformLyrics(for: song.platform) {
            guard checkCurrent() else { throw CancellationError() }
            let text: String?
            if let customFetcher = ximalayaTranscriptFetcher {
                text = try? await customFetcher(song.platformId, nil)
            } else {
                let cookie = await MainActor.run {
                    PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
                }
                text = try? await XimalayaClient(session: client.session).transcript(
                    trackId: song.platformId,
                    cookie: cookie
                )
            }
            guard checkCurrent() else { throw CancellationError() }
            let lines = Self.staticTranscriptLines(from: text)
            return LyricFetchResult(
                lines: lines,
                sourceKey: nil,
                sourceLabel: lines.isEmpty ? "暂无文稿" : "喜马拉雅文稿"
            )
        }

        if song.isBiliSubtitleEligible {
            let selection = selection ?? LyricSelection(song: song, source: sourceOverride)
            if let preference = selection.subtitles {
                // Clearing CC caches invalidates the loader's generation without cancelling
                // the player task. Retry once, then keep the normal fallback chain.
                for _ in 0..<2 {
                    guard checkCurrent() else { throw CancellationError() }
                    let lines: [LyricLine]
                    do {
                        lines = try await subtitleLoader().lyrics(for: song, preference: preference)
                    } catch is CancellationError {
                        continue
                    } catch {
                        break
                    }
                    guard !lines.isEmpty else { break }
                    guard checkCurrent() else { throw CancellationError() }
                    return LyricFetchResult(lines: lines, sourceKey: .bilibili, sourceLabel: "B站字幕")
                }
                guard checkCurrent() else { throw CancellationError() }
            }
            if let manual = selection.manualResult { return manual }
        }

        let preferred = sourceOverride ?? LyricSourcePreference.current
        func finalize(_ result: LyricFetchResult) -> LyricFetchResult {
            if !result.lines.isEmpty, checkCurrent(), let pref = result.sourceKey?.preferenceSource {
                cache.recordPreferredSource(pref, for: song)
            }
            return result
        }

        // A downloaded sidecar may outlive the signed tracks and the account.
        // Only the preferred provider precedes it in the Bilibili fallback chain.
        if song.isBiliSubtitleEligible, let downloadedAudio, downloadedAudio.isFileURL {
            let url = downloadedAudio.deletingPathExtension().appendingPathExtension("lrc")
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let lines = Self.parseDualLRC(text)
                if !lines.isEmpty {
                    if preferred != .auto, let result = await fetchFromSource(
                        preferred, song: song, preferWords: preferWords, forceRefresh: forceRefresh, isCurrent: isCurrent
                    ) {
                        return finalize(result)
                    }
                    guard checkCurrent() else { throw CancellationError() }
                    return LyricFetchResult(lines: lines, sourceKey: nil, sourceLabel: "下载歌词")
                }
            }
        }

        guard checkCurrent() else { throw CancellationError() }
        let key = FinalLyricsCache.Key(songID: song.id, preferWords: preferWords, preferred: preferred)
        let cached = finalCache?.lookup(key, forceRefresh: forceRefresh)
        if let cached {
            guard key.needsWordUpgrade(cached), sourceOverride != .lrclib else { return cached }
            await onLineLyrics?(cached)
        }

        // Keep the search in the caller's cancellable task. A line preview never starts
        // a second race, and the per-provider caches still decide when to retry the network.
        var result = try await matchLyrics(
            song, preferWords: preferWords, preferred: preferred, sourceOverride: sourceOverride,
            forceRefresh: forceRefresh, isCurrent: isCurrent, onLineLyrics: cached == nil ? onLineLyrics : nil
        )
        guard checkCurrent() else { throw CancellationError() }
        if let cached {
            guard result.hasLyrics, result.lines.contains(where: \.hasWordTiming) else { return cached }
            result = Self.fillingMissingTracks(of: result, from: cached)
        }
        finalCache?.store(result, for: key)
        return finalize(result)
    }

    private func matchLyrics(
        _ song: Song,
        preferWords: Bool,
        preferred: LyricSourcePreference,
        sourceOverride: LyricSourcePreference?,
        forceRefresh: Bool,
        isCurrent: (@Sendable () -> Bool)?,
        onLineLyrics: LinePreview?
    ) async throws -> LyricFetchResult {
        func checkCurrent() -> Bool {
            !Task.isCancelled && (isCurrent?() ?? true)
        }

        // 喜马拉雅有声内容不走跨平台歌词匹配、不查 FinalLyricsCache 跨平台结果，仅展示声音静态文稿。
        if !Self.supportsCrossPlatformLyrics(for: song.platform) {
            guard checkCurrent() else { throw CancellationError() }
            let text: String?
            if let customFetcher = ximalayaTranscriptFetcher {
                text = try? await customFetcher(song.platformId, nil)
            } else {
                let cookie = await MainActor.run {
                    PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
                }
                text = try? await XimalayaClient(session: client.session).transcript(
                    trackId: song.platformId,
                    cookie: cookie
                )
            }
            guard checkCurrent() else { throw CancellationError() }
            let lines = Self.staticTranscriptLines(from: text)
            return LyricFetchResult(
                lines: lines,
                sourceKey: nil,
                sourceLabel: lines.isEmpty ? "暂无文稿" : "喜马拉雅文稿"
            )
        }

        let nativeSource: LyricSourcePreference? = {
            switch song.platform {
            case .netease: return .netease
            case .qq: return .qq
            case .kugou: return .kugou
            case .kuwo, .bilibili, .migu, .ximalaya: return nil
            }
        }()

        // 自动模式下优先复用上次成功的单曲歌词来源。
        let remembered: LyricSourcePreference? = (!preferWords && sourceOverride == nil && preferred == .auto)
            ? cache.preferredSource(for: song)
            : nil
        // 逐字能力优先：QQ 逐字默认排第一；无 QQ 逐字时依次尝试 AMLL / 网易 / 酷狗等逐字源，
        // 均无逐字才回退最佳行歌词，并尽量借高优先级来源补齐翻译/音译副轨。
        let orderedSources = Self.wordFirstSourceOrder(
            preferred: preferred,
            nativeSource: nativeSource,
            remembered: remembered,
            preferWords: preferWords
        )
        let primary = orderedSources.first(where: { $0 != .amll }) ?? .qq
        let forceAMLL = orderedSources.first == .amll
        let parallel = forceAMLL || (preferWords && preferred != .lrclib)
        var tried = Set<LyricSourcePreference>()
        var best: LyricFetchResult?
        if parallel {
            tried.insert(primary)
            tried.insert(.amll)
            best = await fetchWordFirst(
                song,
                primary: primary,
                preferWords: preferWords,
                forceAMLL: forceAMLL,
                forceRefresh: forceRefresh,
                isCurrent: isCurrent,
                onLineLyrics: preferWords ? onLineLyrics : nil
            )
            if let best = best, best.lines.contains(where: { $0.hasWordTiming }) {
                return best
            }
        }

        if let best = best, !preferWords {
            return best
        }
        // 逐字优先时行歌词不封顶：继续尝试其余逐字来源（网易 YRC / 酷狗 KRC / QQ QRC 等），
        // 找到逐字源时从已有行歌词补齐缺失译文/音译；都无逐字才回退最佳行歌词。
        for source in orderedSources {
            guard tried.insert(source).inserted else { continue }
            try Task.checkCancellation()
            guard checkCurrent() else { return LyricFetchResult(lines: [], sourceKey: nil, sourceLabel: "无歌词") }
            guard let result = await fetchFromSource(
                source,
                song: song,
                preferWords: preferWords,
                forceRefresh: forceRefresh,
                isCurrent: isCurrent
            ) else { continue }
            if !preferWords || (sourceOverride == .lrclib && source == .lrclib) {
                return result
            }
            if result.lines.contains(where: { $0.hasWordTiming }) {
                let merged = Self.fillingMissingTracks(of: result, from: best)
                return merged
            }
            if best == nil {
                best = result
                if result.hasLyrics, checkCurrent() { await onLineLyrics?(result) }
            }
        }

        if let best {
            return best
        }
        return LyricFetchResult(lines: [], sourceKey: nil, sourceLabel: "无歌词")
    }

    /// 按逐字能力优先生成歌词来源顺序：默认/自动均将 QQ 音乐（QRC 逐字）排在第一，
    /// 其后依次为 AMLL、原生逐字平台、网易云、酷狗、LRCLIB。
    static func wordFirstSourceOrder(
        preferred: LyricSourcePreference,
        nativeSource: LyricSourcePreference?,
        remembered: LyricSourcePreference? = nil,
        preferWords: Bool = true
    ) -> [LyricSourcePreference] {
        var raw: [LyricSourcePreference] = []
        let first = preferred == .auto && !preferWords ? (remembered ?? preferred) : preferred
        switch first {
        case .qq, .auto:
            raw = [.qq, .amll]
            if let nativeSource, nativeSource == .netease || nativeSource == .kugou {
                raw.append(nativeSource)
            }
            raw.append(contentsOf: [.netease, .kugou, .lrclib])
        case .amll:
            raw = [.amll, .qq]
            if let nativeSource, nativeSource == .netease || nativeSource == .kugou {
                raw.append(nativeSource)
            }
            raw.append(contentsOf: [.netease, .kugou, .lrclib])
        case .netease:
            raw = [.netease, .amll, .qq, .kugou, .lrclib]
        case .kugou:
            raw = [.kugou, .amll, .qq, .netease, .lrclib]
        case .lrclib:
            raw = [.lrclib, .qq, .amll, .netease, .kugou]
        }
        var seen = Set<LyricSourcePreference>()
        return raw.filter { $0 != .auto && seen.insert($0).inserted }
    }

    static let defaultWordFirstSourcePriority: [LyricOffsetSourceKey] = [
        .qq, .amll, .netease, .kugou, .lrclib
    ]

    /// 纯函数候选排序：逐字能力优先（按 priorityOrder 排名，默认 QQ 逐字第一），
    /// 全部候选都无逐字时再按 priorityOrder 回退行歌词；并从次优候选补齐缺失译文/音译。
    static func chooseBestWordFirstCandidate(
        _ candidates: [LyricFetchResult],
        priorityOrder: [LyricOffsetSourceKey] = defaultWordFirstSourcePriority
    ) -> LyricFetchResult? {
        let nonEmpty = candidates.filter { !$0.lines.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        func rank(_ key: LyricOffsetSourceKey?) -> Int {
            guard let key, let idx = priorityOrder.firstIndex(of: key) else { return priorityOrder.count }
            return idx
        }
        let sorted = nonEmpty.sorted { lhs, rhs in
            let lWord = lhs.lines.contains(where: { $0.hasWordTiming })
            let rWord = rhs.lines.contains(where: { $0.hasWordTiming })
            if lWord != rWord { return lWord }
            return rank(lhs.sourceKey) < rank(rhs.sourceKey)
        }
        guard var winner = sorted.first else { return nil }
        for other in sorted.dropFirst() {
            winner = fillingMissingTracks(of: winner, from: other)
        }
        return winner
    }

    private static func fillingMissingTracks(of base: LyricFetchResult, from other: LyricFetchResult?) -> LyricFetchResult {
        guard let other, !other.lines.isEmpty else { return base }
        let lines = mergeTracks(
            base: base.lines,
            transItems: other.lines.compactMap { line in line.translation.map { (line.time, $0) } },
            romaItems: other.lines.compactMap { line in line.romanization.map { (line.time, $0) } }
        )
        return LyricFetchResult(lines: lines, sourceKey: base.sourceKey, sourceLabel: base.sourceLabel)
    }

    private func fetchWordFirst(
        _ song: Song,
        primary: LyricSourcePreference,
        preferWords: Bool,
        forceAMLL: Bool,
        forceRefresh: Bool,
        isCurrent: (@Sendable () -> Bool)?,
        onLineLyrics: LinePreview?
    ) async -> LyricFetchResult? {
        await withTaskGroup(of: (Bool, LyricFetchResult?).self) { group in
            for source in [primary, .amll] {
                group.addTask {
                    let result = await self.fetchFromSource(
                        source,
                        song: song,
                        preferWords: preferWords,
                        forceRefresh: forceRefresh,
                        isCurrent: isCurrent
                    )
                    return (source == .amll, result)
                }
            }
            var native: LyricFetchResult?
            var amll: LyricFetchResult?
            var nativeArrived = false
            var amllArrived = false
            for await (isAMLL, result) in group {
                if native == nil, amll == nil, let result, result.hasLyrics,
                   !result.lines.contains(where: \.hasWordTiming), !Task.isCancelled, isCurrent?() ?? true {
                    await onLineLyrics?(result)
                }
                if isAMLL {
                    amll = result
                    amllArrived = true
                } else {
                    native = result
                    nativeArrived = true
                }
                // 未指定 AMLL 时原生逐字优先：AMLL 先到也要等原生确认是行歌词/无结果，
                // 否则竞速会绕过用户指定的来源。逐字结果完全没有译文时等另一来源补译文；
                // 已有任一行译文（或对方已到达）即可结束，不为音译等待。
                let nativeWord = native?.lines.contains(where: { $0.hasWordTiming }) == true
                let amllWord = amll?.lines.contains(where: { $0.hasWordTiming }) == true
                let done: Bool
                if forceAMLL {
                    done = amllWord && (nativeArrived || !Self.needsTracks(amll?.lines ?? []))
                } else {
                    done = nativeWord && (amllArrived || !Self.needsTracks(native?.lines ?? []))
                }
                if done {
                    group.cancelAll()
                    break
                }
            }
            return Self.chooseWordFirst(native: native, amll: amll, forceAMLL: forceAMLL)
        }
    }

    /// 是否值得等另一来源补副轨：仅当没有任何一行带译文时才等（音译缺失不等）。
    static func needsTracks(_ lines: [LyricLine]) -> Bool {
        !lines.contains { $0.translation != nil }
    }

    static func chooseWordFirst(native: LyricFetchResult?, amll: LyricFetchResult?,
                                forceAMLL: Bool = false) -> LyricFetchResult? {
        // 使用和多源回退相同的排序规则，不能让先返回的行歌词抢占逐字结果。
        let priority: [LyricOffsetSourceKey] = [native?.sourceKey, amll?.sourceKey].compactMap { $0 }
        return chooseBestWordFirstCandidate(
            [native, amll].compactMap { $0 },
            priorityOrder: forceAMLL ? Array(priority.reversed()) : priority
        )
    }

    private func fetchFromSource(
        _ source: LyricSourcePreference,
        song: Song,
        preferWords: Bool,
        forceRefresh: Bool,
        isCurrent: (@Sendable () -> Bool)?
    ) async -> LyricFetchResult? {
        guard !Task.isCancelled, isCurrent?() ?? true else { return nil }
        let key = LyricsCache.Key(song: song, source: source, preferWords: preferWords)
        if !forceRefresh, let cached = cache.lookup(key) { return cached.result }
        let result = await loadSource(source, song: song, preferWords: preferWords)
        if !Task.isCancelled, isCurrent?() ?? true {
            cache.store(result, for: key)
        }
        return result
    }

    private func loadSource(
        _ source: LyricSourcePreference,
        song: Song,
        preferWords: Bool
    ) async -> LyricFetchResult? {
        switch source {
        case .auto:
            return nil
        case .amll:
            let lines = await fetchAMLLLyrics(song)
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .amll, sourceLabel: "AMLL")
        case .netease:
            guard let targetSong = await resolveCrossPlatformSong(for: song, target: .netease) else { return nil }
            let lines = (try? await fetchNeteaseLyrics(targetSong, preferWords: preferWords)) ?? []
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .netease, sourceLabel: "网易云")
        case .qq:
            guard let targetSong = await resolveCrossPlatformSong(for: song, target: .qq) else { return nil }
            let lines = (try? await fetchQQLyrics(targetSong, preferWords: preferWords)) ?? []
            return lines.isEmpty ? nil : LyricFetchResult(lines: lines, sourceKey: .qq, sourceLabel: "QQ音乐")
        case .kugou:
            let lines = (try? await fetchKugouLyrics(song, preferWords: preferWords)) ?? []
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
        return Self.matchingLyricSong(for: song, candidates: candidates)
    }

    static func matchingLyricSong(for song: Song, candidates: [Song]) -> Song? {
        // 复用音源匹配的版本、歌手和时长规则。不能把无关搜索首项的逐字歌词当成命中。
        if let requested = CanonicalSongIdentity.descriptor(for: song) {
            return candidates.first { candidate in
                guard let match = CanonicalSongIdentity.descriptor(for: candidate) else { return false }
                return requested.matches(match)
            }
        }
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, song.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return candidates.first {
            $0.title.caseInsensitiveCompare(title) == .orderedSame
                && CanonicalSongIdentity.isDurationCompatible(song.duration, $0.duration)
        }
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

    private func fetchQQLyrics(_ song: Song, preferWords: Bool) async throws -> [LyricLine] {
        let module = "music.musichallSong.PlayLyricInfo"
        let method = "GetPlayLyricInfo"
        func request(qrc: Int) async throws -> JSONObject {
            try await client.qq(module, method, [
                "songMID": song.platformId, "trans": 1, "roma": 1, "qrc": qrc, "crypt": 0
            ])
        }

        // 不支持 QRC 的歌曲可能返回接口错误、空 XML 或不可解析的正文。
        let primary: JSONObject? = preferWords ? (try? await request(qrc: 1)) : nil
        let words = Self.qqBaseLines(primary?.string("lyric") ?? "")
        var fallback: JSONObject?
        if words.isEmpty {
            try Task.checkCancellation()
            fallback = try await request(qrc: 0)
        }
        let base = words.isEmpty ? Self.qqBaseLines(fallback?.string("lyric") ?? "") : words
        guard !base.isEmpty else { return [] }
        func auxiliary(_ key: String) -> [(time: Double, text: String)] {
            let items = Self.parseAuxiliaryTrackItems(Self.decode(primary?.string(key) ?? ""))
            if !items.isEmpty { return items }
            return Self.parseAuxiliaryTrackItems(Self.decode(fallback?.string(key) ?? ""))
        }
        return Self.mergeTracks(base: base, transItems: auxiliary("trans"), romaItems: auxiliary("roma"))
    }

    static func qqBaseLines(_ payload: String) -> [LyricLine] {
        let text = decode(payload)
        let qrc = parseQRC(text)
        return qrc.isEmpty ? lineLyrics(extractQRCContent(text)) : qrc
    }

    private static func parseAuxiliaryTrackItems(_ raw: String) -> [(time: TimeInterval, text: String)] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let qrc = parseQRC(trimmed)
        if !qrc.isEmpty {
            return qrc.map { ($0.time, $0.text) }
        }
        return parse(trimmed)
    }

    private func fetchKugouLyrics(_ song: Song, preferWords: Bool) async throws -> [LyricLine] {
        let args = query(["ver": "1", "man": "yes", "client": "pc", "keyword": song.artist + " - " + song.title,
                          "duration": String(Int(exactly: ((song.duration ?? 0) * 1000).rounded()) ?? 0),
                          "hash": song.raw["hash"] ?? ""])
        let root = try await client.get("https://lyrics.kugou.com/search?" + args)
        guard let match = root.rows("candidates").first else { return [] }
        let result = try await downloadKugouLRC(
            id: match.string("id"), accessKey: match.string("accesskey"), preferWords: preferWords
        )
        switch result {
        case .words(let lines): return lines
        case .lrc(let text): return Self.parseDualLRC(text)
        }
    }

    private enum KugouLyrics {
        case words([LyricLine])
        case lrc(String)
    }

    private func downloadKugouLRC(id: String, accessKey: String, preferWords: Bool) async throws -> KugouLyrics {
        if preferWords {
            let args = query(["ver": "1", "client": "mobi", "id": id,
                              "accesskey": accessKey, "fmt": "krc", "charset": "utf8"])
            if let data = try? await client.get("https://lyrics.kugou.com/download?" + args, timeout: 8),
               let bytes = Data(base64Encoded: data.string("content"), options: .ignoreUnknownCharacters),
               let text = Self.decryptKRC(bytes) {
                let lines = Self.parseKRC(text)
                if lines.contains(where: { $0.hasWordTiming }) { return .words(lines) }
            }
        }
        let params = query(["ver": "1", "client": "pc", "id": id, "accesskey": accessKey,
                            "fmt": "lrc", "charset": "utf8"])
        let data = try await client.get("https://lyrics.kugou.com/download?" + params)
        return .lrc(Self.decode(data.string("content")))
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
        if let duration = song.duration, duration > 0, let seconds = Int(exactly: duration.rounded()) {
            params["duration"] = String(seconds)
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

    func downloadCandidate(_ candidate: LyricCandidate, preferWords: Bool) async throws -> String {
        let result = try await downloadKugouLRC(
            id: candidate.id, accessKey: candidate.accessKey, preferWords: preferWords
        )
        switch result {
        case .words(let lines): return Self.formatLRC(lines, preserveWords: true)
        case .lrc(let text): return text
        }
    }

    static func lineLyrics(_ text: String) -> [LyricLine] {
        // 逐字时间只认增强 LRC 的 <mm:ss>；行内 [mm:ss] 是正文，不作词时间。
        guard let marker = try? NSRegularExpression(pattern: #"<(\d+):(\d{1,2})(?:[.:](\d+))?>"#) else { return [] }
        let rows = lrcRows(text, enhanced: true)
        var lines: [LyricLine] = []
        for (index, row) in rows.enumerated() {
            let input = row.text as NSString
            let tags = marker.matches(in: row.text, range: NSRange(location: 0, length: input.length))
            if tags.isEmpty {
                lines.append(LyricLine(id: lines.count, time: row.time, text: row.text, words: []))
                continue
            }
            // 同一时间的译文不应截断原文最后一个词。
            let next = rows.dropFirst(index + 1).first { $0.time - row.time >= 0.12 }?.time
            var start = row.time
            var from = 0
            var words: [LyricWord] = []
            func appendWord(to: Int, end: Double) {
                guard to > from else { return }
                let word = input.substring(with: NSRange(location: from, length: to - from))
                words.append(LyricWord(time: start, duration: max(0, end - start), text: word))
            }
            for tag in tags {
                let time = max(0, timestamp(tag, input) + row.shift)
                appendWord(to: tag.range.location, end: time)
                start = time
                from = NSMaxRange(tag.range)
            }
            appendWord(to: input.length, end: next ?? start)
            let body = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            if !body.isEmpty {
                lines.append(LyricLine(id: lines.count, time: row.time, text: body, words: words,
                                       endTime: words.last?.endTime))
            }
        }
        return lines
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
        // 过滤后 id 必须与下标一致（视图按 id==index 定位当前行），故重新编号。
        return lines.filter { !isCreditLine($0.text) }
            .enumerated().map { $0.element.filling(id: $0.offset) }
    }

    /// Parses LRC text where lines sharing the same timestamp (within 0.1s) are treated as
    /// original + translation (+ optional romanization).
    static func parseDualLRC(_ text: String) -> [LyricLine] {
        var grouped: [LyricLine] = []
        for line in lineLyrics(text) {
            if let last = grouped.last, abs(last.time - line.time) < 0.12 {
                grouped[grouped.count - 1] = last.translation == nil
                    ? last.filling(translation: line.text) : last.filling(romanization: line.text)
            } else {
                grouped.append(line.filling(id: grouped.count))
            }
        }
        return grouped
    }

    /// Merges separate translation / romanization LRC tracks into base lyric lines by closest timestamp (<= 0.55s).
    static func mergeTracks(base: [LyricLine], translationLRC: String, romanizationLRC: String) -> [LyricLine] {
        guard !base.isEmpty else { return [] }
        return mergeTracks(base: base, transItems: parse(translationLRC), romaItems: parse(romanizationLRC))
    }

    private static func mergeTracks(base: [LyricLine], transItems: [(time: Double, text: String)],
                                    romaItems: [(time: Double, text: String)]) -> [LyricLine] {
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
            line.filling(translation: match(in: transItems, for: line.time),
                         romanization: match(in: romaItems, for: line.time))
        }
    }

    /// Formats lyric lines back into editable LRC text.
    static func formatLRC(_ lines: [LyricLine], preserveWords: Bool = false) -> String {
        var output: [String] = []
        for line in lines {
            let tag = formatTimestamp(line.time)
            if preserveWords, !line.words.isEmpty {
                let timed = line.words.map { word in
                    formatTimestamp(word.time, word: true) + word.text + formatTimestamp(word.endTime, word: true)
                }.joined()
                output.append(tag + timed)
            } else {
                output.append(tag + line.text)
            }
            if let trans = line.translation, !trans.isEmpty {
                output.append("\(tag)\(trans)")
            }
            if let roma = line.romanization, !roma.isEmpty {
                output.append("\(tag)\(roma)")
            }
        }
        return output.joined(separator: "\n")
    }

    private static func formatTimestamp(_ time: TimeInterval, word: Bool = false) -> String {
        let scale = word ? 1000 : 100
        let ticks = Int(exactly: (max(0, time) * Double(scale)).rounded()) ?? 0
        let minutes = ticks / scale / 60
        let seconds = ticks / scale % 60
        let fraction = ticks % scale
        return String(format: word ? "<%02ld:%02ld.%03ld>" : "[%02ld:%02ld.%02ld]", minutes, seconds, fraction)
    }

    private static func decode(_ text: String) -> String {
        if text.contains("[") || text.contains("<") { return text }
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ lrc: String) -> [(time: TimeInterval, text: String)] {
        lrcRows(lrc, enhanced: false).map { ($0.time, $0.text) }
    }

    private static func timestamp(_ match: NSTextCheckingResult, _ input: NSString) -> Double {
        func component(_ i: Int) -> String {
            let range = match.range(at: i)
            return range.location == NSNotFound ? "" : input.substring(with: range)
        }
        let seconds = (Double(component(1)) ?? 0) * 60 + (Double(component(2)) ?? 0)
        return seconds + (Double("0." + component(3)) ?? 0)
    }

    private static func lrcRows(_ lrc: String, enhanced: Bool) -> [(time: Double, text: String, shift: Double)] {
        guard let tag = try? NSRegularExpression(pattern: #"\[([0-9]+):([0-9]{1,2})(?:[.:]([0-9]+))?\]"#) else { return [] }
        var offset = 0.0
        var lines = [(Double, String, Double)]()
        for line in lrc.components(separatedBy: .newlines) {
            if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") {
                offset = (Double(line.dropFirst(8).dropLast()) ?? 0) / 1000
                continue
            }
            let input = line as NSString
            let tags = tag.matches(in: line, range: NSRange(location: 0, length: input.length))
            guard let first = tags.first else { continue }
            var leading = [first]
            var end = NSMaxRange(first.range)
            for item in tags.dropFirst() {
                if enhanced && item.range.location != end { break }
                leading.append(item)
                end = NSMaxRange(item.range)
            }
            let text = input.substring(from: end).trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            let origin = timestamp(first, input)
            for match in leading {
                let time = timestamp(match, input)
                lines.append((time, text, time - origin))
            }
        }
        return lines.sorted { $0.0 < $1.0 }.map { (max(0, $0.0 + offset), $0.1, $0.2 + offset) }
    }
}

struct LyricWord: Equatable, Codable, Sendable {
    let time: Double
    let duration: Double
    let text: String

    var endTime: Double { time + duration }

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
    let endTime: Double?
    let isSubtitle: Bool?
    var hasWordTiming: Bool { !words.isEmpty }

    init(
        id: Int,
        time: Double,
        text: String,
        words: [LyricWord],
        translation: String? = nil,
        romanization: String? = nil,
        endTime: Double? = nil,
        isSubtitle: Bool? = nil
    ) {
        self.id = id
        self.time = time
        self.text = text
        self.words = words
        self.translation = translation
        self.romanization = romanization
        self.endTime = endTime
        self.isSubtitle = isSubtitle
    }

    fileprivate func filling(id: Int? = nil, translation: String? = nil, romanization: String? = nil) -> LyricLine {
        LyricLine(id: id ?? self.id, time: time, text: text, words: words,
                  translation: self.translation ?? translation, romanization: self.romanization ?? romanization,
                  endTime: endTime, isSubtitle: isSubtitle)
    }

    // Positive offsets delay the displayed lyric.
    func seekTime(offset: Double) -> Double { max(0, LyricTimeline.boundary(time, offset: offset)) }

    static func activeIndex(in lines: [LyricLine], at time: Double, offset: Double) -> Int? {
        LyricTimeline.index(in: lines, at: time, offset: offset)
    }
}

final class LyricsCache: @unchecked Sendable {
    static let currentSchemaVersion = 1
    static let negativeCacheTTL: TimeInterval = 120
    static let lineOnlyInWordModeTTL: TimeInterval = 300
    static let defaultInMemorySatisfiedTTL: TimeInterval = 6 * 60 * 60
    static let defaultDiskSatisfiedTTL: TimeInterval = 7 * 24 * 60 * 60

    static var defaultDirectory: URL {
        let fm = FileManager.default
        return (fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("EchoLyricsCache", isDirectory: true)
    }

    static let shared = LyricsCache(
        directory: LyricsCache.defaultDirectory,
        maxEntries: 200,
        satisfiedTTL: LyricsCache.defaultDiskSatisfiedTTL,
        maxPreferredSources: 1000
    )

    struct Key: Hashable, Sendable {
        let parserVersion = "v5-qq-qrc"
        let platform: Platform
        let platformID: String
        let title: String
        let artist: String
        let duration: Int?
        let kugouHash: String
        let source: LyricSourcePreference
        let preferWords: Bool

        init(song: Song, source: LyricSourcePreference, preferWords: Bool) {
            platform = song.platform
            platformID = song.platform == .bilibili ? song.biliPartKey : song.platformId
            title = song.title
            artist = song.artist
            duration = song.duration.flatMap { Int(exactly: $0.rounded()) }
            kugouHash = song.raw["hash"] ?? ""
            self.source = source
            self.preferWords = preferWords
        }

        var storageKey: String {
            let dur = duration.map(String.init) ?? ""
            return "\(parserVersion)|\(platform.rawValue)|\(platformID)|\(title)|\(artist)|\(dur)|\(kugouHash)|\(source.rawValue)|\(preferWords ? "1" : "0")"
        }
    }

    struct Entry: Sendable {
        let result: LyricFetchResult?
        let date: Date
    }

    private struct DiskEntryMeta: Codable, Equatable {
        let storageKey: String
        let filename: String?
        let storedAt: Date
        var lastAccessedAt: Date
        let isMiss: Bool
        let hasWordTiming: Bool
        let preferWords: Bool
    }

    private struct DiskPayload: Codable {
        let schemaVersion: Int
        let result: LyricFetchResult
    }

    private struct PreferredSourceRecord: Codable, Equatable {
        let source: LyricSourcePreference
        var duration: TimeInterval?
        var updatedAt: Date
    }

    private struct DiskIndex: Codable {
        let schemaVersion: Int
        var entries: [String: DiskEntryMeta]
        var preferredSources: [String: PreferredSourceRecord]
    }

    private let lock = NSLock()
    private let directory: URL?
    private let indexURL: URL?
    private let maxEntries: Int
    private let satisfiedTTL: TimeInterval
    private let maxPreferredSources: Int

    private var entries: [String: Entry] = [:]
    private var diskMeta: [String: DiskEntryMeta] = [:]
    private var order: [String] = []
    private var preferredSources: [String: PreferredSourceRecord] = [:]

    init(
        directory: URL? = nil,
        maxEntries: Int = 64,
        satisfiedTTL: TimeInterval = LyricsCache.defaultInMemorySatisfiedTTL,
        maxPreferredSources: Int = 1000
    ) {
        self.directory = directory
        self.indexURL = directory?.appendingPathComponent("index.json")
        self.maxEntries = max(1, maxEntries)
        self.satisfiedTTL = max(1, satisfiedTTL)
        self.maxPreferredSources = max(1, maxPreferredSources)
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            loadIndexFromDisk()
        }
    }

    /// 缓存有效期：未命中 2 分钟（短负缓存）；逐字模式只拿到行歌词时 5 分钟后重试逐字来源；
    /// 已满足模式的结果（逐字，或行模式的行歌词）保留 `satisfiedTTL`。
    private func ttl(preferWords: Bool, isMiss: Bool, hasWordTiming: Bool) -> TimeInterval {
        if isMiss { return Self.negativeCacheTTL }
        if preferWords && !hasWordTiming { return Self.lineOnlyInWordModeTTL }
        return satisfiedTTL
    }

    func lookup(_ key: Key, now: Date = Date()) -> Entry? {
        let storageKey = key.storageKey
        lock.lock()
        defer { lock.unlock() }

        if let entry = entries[storageKey] {
            let isMiss = entry.result == nil
            let hasWords = entry.result?.lines.contains(where: { $0.hasWordTiming }) == true
            guard now.timeIntervalSince(entry.date) < ttl(preferWords: key.preferWords, isMiss: isMiss, hasWordTiming: hasWords) else {
                removeEntryLocked(storageKey)
                persistIndexLocked()
                return nil
            }
            touchOrderLocked(storageKey, now: now)
            return entry
        }

        // Fallback to disk metadata when not yet loaded into memory.
        guard let meta = diskMeta[storageKey] else { return nil }
        guard now.timeIntervalSince(meta.storedAt) < ttl(preferWords: meta.preferWords, isMiss: meta.isMiss, hasWordTiming: meta.hasWordTiming) else {
            removeEntryLocked(storageKey)
            persistIndexLocked()
            return nil
        }

        let entry: Entry
        if meta.isMiss {
            entry = Entry(result: nil, date: meta.storedAt)
        } else {
            guard let filename = meta.filename,
                  let dir = directory,
                  let data = try? Data(contentsOf: dir.appendingPathComponent(filename)),
                  let payload = try? JSONDecoder().decode(DiskPayload.self, from: data),
                  payload.schemaVersion == Self.currentSchemaVersion else {
                removeEntryLocked(storageKey)
                persistIndexLocked()
                return nil
            }
            entry = Entry(result: payload.result, date: meta.storedAt)
        }

        entries[storageKey] = entry
        touchOrderLocked(storageKey, now: now)
        persistIndexLocked()
        return entry
    }

    func store(_ result: LyricFetchResult?, for key: Key, now: Date = Date()) {
        let storageKey = key.storageKey
        lock.lock()
        defer { lock.unlock() }

        let isMiss = (result == nil)
        let hasWords = result?.lines.contains(where: { $0.hasWordTiming }) == true
        var filename: String? = nil

        if let dir = directory {
            if let oldFilename = diskMeta[storageKey]?.filename, isMiss {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(oldFilename))
            }
            if let result {
                let name = Self.payloadFilename(for: storageKey)
                let payload = DiskPayload(schemaVersion: Self.currentSchemaVersion, result: result)
                if let encoded = try? JSONEncoder().encode(payload) {
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try? encoded.write(to: dir.appendingPathComponent(name), options: .atomic)
                    filename = name
                }
            }
        }

        entries[storageKey] = Entry(result: result, date: now)
        diskMeta[storageKey] = DiskEntryMeta(
            storageKey: storageKey,
            filename: filename,
            storedAt: now,
            lastAccessedAt: now,
            isMiss: isMiss,
            hasWordTiming: hasWords,
            preferWords: key.preferWords
        )
        order.removeAll { $0 == storageKey }
        order.append(storageKey)

        evictIfNeededLocked()
        persistIndexLocked()
    }

    func recordPreferredSource(_ source: LyricSourcePreference, for song: Song, now: Date = Date()) {
        guard source != .auto else { return }
        lock.lock()
        defer { lock.unlock() }

        let record = PreferredSourceRecord(
            source: source,
            duration: song.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            updatedAt: now
        )
        preferredSources[song.id] = record
        if song.platform != .bilibili, let canonical = song.canonicalBaseKey(), canonical != song.id {
            preferredSources[canonical] = record
        }
        if preferredSources.count > maxPreferredSources {
            let overflow = preferredSources.count - maxPreferredSources
            let victims = preferredSources.sorted { $0.value.updatedAt < $1.value.updatedAt }.prefix(overflow)
            for (k, _) in victims {
                preferredSources.removeValue(forKey: k)
            }
        }
        persistIndexLocked()
    }

    func preferredSource(for song: Song, now: Date = Date()) -> LyricSourcePreference? {
        lock.lock()
        defer { lock.unlock() }

        if var rec = preferredSources[song.id] {
            rec.updatedAt = now
            preferredSources[song.id] = rec
            return rec.source
        }
        if song.platform != .bilibili, let canonical = song.canonicalBaseKey(),
           var rec = preferredSources[canonical],
           CanonicalSongIdentity.isDurationCompatible(rec.duration, song.duration) {
            rec.updatedAt = now
            preferredSources[canonical] = rec
            return rec.source
        }
        return nil
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }

        entries.removeAll()
        diskMeta.removeAll()
        order.removeAll()
        preferredSources.removeAll()

        if let dir = directory {
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for url in files {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    func entryCount() -> Int {
        lock.withLock { diskMeta.count }
    }

    // MARK: - Internal Helpers

    private func touchOrderLocked(_ storageKey: String, now: Date) {
        order.removeAll { $0 == storageKey }
        order.append(storageKey)
        if var meta = diskMeta[storageKey] {
            meta.lastAccessedAt = now
            diskMeta[storageKey] = meta
        }
    }

    private func removeEntryLocked(_ storageKey: String) {
        entries.removeValue(forKey: storageKey)
        if let meta = diskMeta.removeValue(forKey: storageKey),
           let filename = meta.filename,
           let dir = directory {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(filename))
        }
        order.removeAll { $0 == storageKey }
    }

    private func evictIfNeededLocked() {
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
            if let meta = diskMeta.removeValue(forKey: oldest),
               let filename = meta.filename,
               let dir = directory {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(filename))
            }
        }
    }

    private func loadIndexFromDisk() {
        guard let indexURL, let dir = directory else { return }
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: indexURL) else { return }
        guard let decoded = try? JSONDecoder().decode(DiskIndex.self, from: data),
              decoded.schemaVersion == Self.currentSchemaVersion else {
            // Schema mismatch or corrupt index: wipe stale cache files cleanly.
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for url in files { try? fm.removeItem(at: url) }
            }
            return
        }
        diskMeta = decoded.entries
        preferredSources = decoded.preferredSources
        order = decoded.entries.values
            .sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            .map(\.storageKey)
        evictIfNeededLocked()
    }

    private func persistIndexLocked() {
        guard let indexURL, let dir = directory else { return }
        let snapshot = DiskIndex(
            schemaVersion: Self.currentSchemaVersion,
            entries: diskMeta,
            preferredSources: preferredSources
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private static func payloadFilename(for storageKey: String) -> String {
        let digest = SHA256.hash(data: Data(storageKey.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(digest).json"
    }
}

extension LyricsClient {
    fileprivate static func ordered(_ lines: [LyricLine]) -> [LyricLine] {
        lines.sorted { $0.time < $1.time }.enumerated().map { $0.element.filling(id: $0.offset) }
    }

    static func parseYRC(_ text: String) -> [LyricLine] {
        parseMilliseconds(text, krc: false)
    }

    static func parseKRC(_ text: String) -> [LyricLine] {
        parseMilliseconds(text, krc: true)
    }

    /// 提取 QQ QRC XML 外壳中的 `LyricContent` 属性（容忍正文中未转义的双引号），并还原 XML 实体。
    static func extractQRCContent(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var extracted = trimmed
        if let attrRange = trimmed.range(of: "LyricContent=\"") {
            let tail = trimmed[attrRange.upperBound...]
            if let closeTag = tail.range(of: "\"\\s*(?:/>|>|[A-Za-z_][A-Za-z0-9_]*=)", options: .regularExpression) {
                extracted = String(tail[..<closeTag.lowerBound])
            } else if let lastQuote = tail.lastIndex(of: "\"") {
                extracted = String(tail[..<lastQuote])
            }
        }
        return extracted
            .replacingOccurrences(of: "&#13;&#10;", with: "\n")
            .replacingOccurrences(of: "&#x0D;&#x0A;", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "\n")
            .replacingOccurrences(of: "&#x0A;", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "&#x0D;", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// 解析 QQ 音乐 QRC 逐字歌词：
    /// `[lineStartMs,lineDurMs]词(wordStartMs,wordDurMs)词2(wordStartMs,wordDurMs)...`
    /// 同时兼容 XML 外壳、`[offset:ms]`、可选第 3 数值字段 `(start,dur,0)` 以及词内普通括号。
    static func parseQRC(_ raw: String) -> [LyricLine] {
        let content = extractQRCContent(raw)
        guard !content.isEmpty,
              let header = try? NSRegularExpression(pattern: #"^\[(\d+),\s*(\d+)\]"#),
              let marker = try? NSRegularExpression(pattern: #"\((\d+),\s*(\d+)(?:,\s*-?\d+)?\)"#) else {
            return []
        }
        var offsetSeconds = 0.0
        var rows: [LyricLine] = []
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") {
                let rawOffset = String(line.dropFirst(8).dropLast()).trimmingCharacters(in: .whitespaces)
                if let offset = Int64(rawOffset) { offsetSeconds = Double(offset) / 1000.0 }
                continue
            }
            let input = line as NSString
            let range = NSRange(location: 0, length: input.length)
            func milliseconds(_ match: NSTextCheckingResult, _ group: Int) -> Double? {
                let r = match.range(at: group)
                guard r.location != NSNotFound,
                      let n = Double(input.substring(with: r)),
                      n.isFinite, n <= Double(Int64.max) else { return nil }
                return max(0, n)
            }
            guard let head = header.firstMatch(in: line, range: range),
                  let startMs = milliseconds(head, 1),
                  let durationMs = milliseconds(head, 2) else { continue }
            let bodyStart = NSMaxRange(head.range)
            guard bodyStart < input.length else { continue }
            let bodyRange = NSRange(location: bodyStart, length: input.length - bodyStart)
            let matches = marker.matches(in: line, range: bodyRange)
            var words: [LyricWord] = []
            var cursor = bodyStart
            for match in matches {
                guard let wordStartMs = milliseconds(match, 1),
                      let wordDurationMs = milliseconds(match, 2) else { continue }
                if match.range.location > cursor {
                    let text = input.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                    if !text.isEmpty {
                        words.append(
                            LyricWord(
                                time: max(0, wordStartMs / 1000.0 + offsetSeconds),
                                duration: wordDurationMs / 1000.0,
                                text: text
                            )
                        )
                    }
                }
                cursor = NSMaxRange(match.range)
            }
            if !words.isEmpty && cursor < input.length {
                let trailing = input.substring(from: cursor)
                if !trailing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let tailTime = words.last?.endTime ?? max(0, (startMs + durationMs) / 1000.0 + offsetSeconds)
                    words.append(LyricWord(time: tailTime, duration: 0, text: trailing))
                }
            }
            let body = matches.isEmpty
                ? input.substring(from: bodyStart).trimmingCharacters(in: .whitespaces)
                : words.map(\.text).joined()
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let lineStart = max(0, startMs / 1000.0 + offsetSeconds)
            let lineEnd = max(lineStart, (startMs + durationMs) / 1000.0 + offsetSeconds)
            rows.append(
                LyricLine(
                    id: rows.count,
                    time: lineStart,
                    text: body,
                    words: words.contains(where: { $0.duration > 0 }) ? words : [],
                    endTime: lineEnd
                )
            )
        }
        return ordered(rows)
    }

    /// KRC [language:] 副轨：type 1 = 译文，type 0 = 音译，均按文件时间行编号对齐。
    private static func krcTracks(_ lines: [String]) -> (translations: [String], romanizations: [String]) {
        guard let tag = lines.first(where: { $0.hasPrefix("[language:") && $0.hasSuffix("]") }),
              let data = Data(base64Encoded: String(tag.dropFirst(10).dropLast()), options: .ignoreUnknownCharacters),
              let json = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            return ([], [])
        }
        func track(_ type: String) -> [String] {
            guard let row = json.rows("content").first(where: { $0.string("type") == type }),
                  let items = row["lyricContent"] as? [Any] else { return [] }
            return items.map { item in
                let value = (item as? [String])?.joined(separator: " ") ?? (item as? String ?? "")
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (track("1"), track("0"))
    }

    private static func parseMilliseconds(_ text: String, krc: Bool) -> [LyricLine] {
        // 词文本切到下一个标记为止，正文里的字面 '<'（如 "<3"）不截断。
        let pattern = krc ? #"<(\d+),\s*(\d+),\s*-?\d+>"# : #"\((\d+),\s*(\d+),\s*-?\d+\)"#
        guard let header = try? NSRegularExpression(pattern: #"^\[(\d+),\s*(\d+)\]"#),
              let marker = try? NSRegularExpression(pattern: pattern) else { return [] }
        let lines = text.components(separatedBy: .newlines)
        let tracks = krc ? krcTracks(lines) : (translations: [String](), romanizations: [String]())
        var index = 0
        var rows: [LyricLine] = []
        for line in lines {
            let input = line as NSString
            let range = NSRange(location: 0, length: input.length)
            func milliseconds(_ match: NSTextCheckingResult, _ group: Int) -> Double? {
                let r = match.range(at: group)
                guard r.location != NSNotFound,
                      let n = Double(input.substring(with: r)),
                      n.isFinite, n <= Double(Int64.max) else { return nil }
                return max(0, n)
            }
            guard let head = header.firstMatch(in: line, range: range),
                  let start = milliseconds(head, 1), let duration = milliseconds(head, 2) else { continue }
            // 酷狗翻译按文件中的时间行编号，空行也占位。
            defer { index += 1 }
            let matches = marker.matches(in: line, range: range)
            var words: [LyricWord] = []
            for (i, match) in matches.enumerated() {
                guard let time = milliseconds(match, 1), let length = milliseconds(match, 2) else { continue }
                let from = NSMaxRange(match.range)
                let to = i + 1 < matches.count ? matches[i + 1].range.location : input.length
                let word = input.substring(with: NSRange(location: from, length: to - from))
                if word.isEmpty { continue }
                words.append(LyricWord(time: (krc ? start + time : time) / 1000, duration: length / 1000, text: word))
            }
            let body = matches.isEmpty
                ? input.substring(from: NSMaxRange(head.range)).trimmingCharacters(in: .whitespaces)
                : words.map(\.text).joined()
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if krc && matches.isEmpty && body.range(of: #"^\[\w+:.*\]$"#, options: .regularExpression) != nil { continue }
            func track(_ items: [String]) -> String? {
                index < items.count && !items[index].isEmpty ? items[index] : nil
            }
            rows.append(LyricLine(id: index, time: start / 1000, text: body, words: words,
                                  translation: track(tracks.translations),
                                  romanization: track(tracks.romanizations),
                                  endTime: (start + duration) / 1000))
        }
        return ordered(rows)
    }

    static func decryptKRC(_ data: Data) -> String? {
        let cap = 8 * 1024 * 1024
        guard data.count > 10, data.count <= cap, data.starts(with: "krc1".utf8) else { return nil }
        let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47,
                            0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]
        let bytes = data.dropFirst(4).enumerated().map { $0.element ^ key[$0.offset % key.count] }
        guard bytes.count >= 7, bytes[0] & 0x0f == 8 else { return nil }
        // Compression 接受原始 DEFLATE，跳过 zlib 头和 Adler-32 尾。
        var capacity = min(cap, max(65536, bytes.count * 4))
        while capacity <= cap {
            var output = [UInt8](repeating: 0, count: capacity)
            let size = bytes.withUnsafeBufferPointer { buffer -> Int in
                guard let source = buffer.baseAddress else { return 0 }
                return compression_decode_buffer(&output, capacity, source.advanced(by: 2),
                                                 buffer.count - 6, nil, COMPRESSION_ZLIB)
            }
            guard size > 0 else { return nil }
            if size < capacity {
                return String(bytes: output.prefix(size), encoding: .utf8)
            }
            capacity *= 2
        }
        return nil
    }
}

struct AmllCandidate: Equatable, Sendable {
    let file: String
    let title: String
    let titles: [String]
    let artist: String
    let artists: [String]
    let albums: [String]
    let ncmIds: [String]
    let qqIds: [String]
    let score: Double

    init?(_ row: JSONObject) {
        func strings(_ key: String) -> [String] {
            (row[key] as? [Any] ?? []).compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
        }
        file = row.string("file")
        guard file.hasSuffix(".ttml"), !file.contains("/") else { return nil }
        title = row.string("title")
        titles = strings("titles")
        artist = row.string("artist")
        artists = strings("artists")
        albums = strings("albums")
        ncmIds = strings("ncmIds")
        qqIds = strings("qqIds")
        score = Double(row.string("score")) ?? 0
    }

    private static func normalize(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: #"\b(feat|ft|featuring)\b"#, with: " ", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    func matchScore(for song: Song) -> Int {
        // 平台 ID 精确命中时跳过名称校验，下载后仍需校验时长。
        if !song.platformId.isEmpty && ((song.platform == .netease && ncmIds.contains(song.platformId)) ||
            (song.platform == .qq && qqIds.contains(song.platformId))) { return Int.max }

        let requested = Self.normalize(song.title)
        guard !requested.isEmpty else { return 0 }
        let singers = song.artist.replacingOccurrences(of: #"[/,，、&+]|\s+[xX]\s+"#, with: "/", options: .regularExpression)
            .components(separatedBy: "/").map(Self.normalize).filter { !$0.isEmpty }
        // 候选标题带 Live/Remix/伴奏等版本词而请求标题没有时是另一版本，直接否决该标题。
        func hasForeignVariant(_ candidate: String) -> Bool {
            let words = ["live", "remix", "instrumental", "karaoke", "acoustic", "unplugged",
                         "demo", "cover", "nightcore", "mashup", "sped", "slowed", "reverb", "dj"]
            let phrases = ["伴奏", "纯音乐", "现场", "翻唱", "钢琴版", "吉他版", "live版", "remix版", "dj版"]
            let candidateTokens = Set(candidate.split(separator: " ").map(String.init))
            let requestedTokens = Set(requested.split(separator: " ").map(String.init))
            if words.contains(where: { candidateTokens.contains($0) && !requestedTokens.contains($0) }) {
                return true
            }
            return phrases.contains { candidate.contains($0) && !requested.contains($0) }
        }
        func points(_ candidate: String, _ target: String, isTitle: Bool) -> Int {
            if candidate.isEmpty { return 0 }
            if isTitle && hasForeignVariant(candidate) { return 0 }
            if candidate == target { return isTitle ? 90 : 55 }
            // 子串/前缀分要求短串至少 2 字且长度比 >= 0.5，避免单字或短词误命中长标题。
            let shorter = min(candidate.count, target.count)
            let longer = max(candidate.count, target.count)
            let substringOK = shorter >= 2 && Double(shorter) / Double(longer) >= 0.5
            if substringOK && isTitle && candidate.hasPrefix(target + " ") { return 78 }
            if substringOK && (candidate.contains(target) || target.contains(candidate)) {
                return isTitle ? 64 : 40
            }
            let overlap = Set(candidate.split(separator: " ")).intersection(target.split(separator: " "))
            return overlap.count * (isTitle ? 6 : 8)
        }
        var artistScore = 0
        for candidate in (artists.isEmpty ? [artist] : artists).map(Self.normalize) {
            for singer in singers {
                artistScore = max(artistScore, points(candidate, singer, isTitle: false))
            }
        }
        if !singers.isEmpty && artistScore < 30 { return 0 }
        let titleScore = (titles.isEmpty ? [title] : titles).map {
            points(Self.normalize($0), requested, isTitle: true)
        }.max() ?? 0
        return titleScore + artistScore
    }
}

extension LyricsClient {
    static func amllDurationCompatible(expected: Double?, candidate: Double) -> Bool {
        guard let expected = expected, expected > 0 else { return true }
        guard candidate > 0 else { return false }
        let delta = candidate - expected
        // 歌词结束远早于歌曲结束多为长尾奏，放宽负差（按比例、无 60 秒封顶）；
        // 歌词比歌曲还长则多半是另一版本，保持严格。
        if delta < 0 { return abs(delta) <= max(30, expected * 0.5) }
        return delta <= min(30, max(12, expected * 0.10))
    }

    private func amllData(path: String, title: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string: "https://amlldb.bikonoo.com/" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: title == nil ? 8 : 6)
        request.setValue("Echo-iOS/1.0", forHTTPHeaderField: "User-Agent")
        if let title = title {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["query": title, "type": "title"])
        }
        let (data, response) = try await client.session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func fetchAMLLLyrics(_ song: Song) async -> [LyricLine] {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let data = try? await amllData(path: "api/search-lyrics", title: title),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [JSONObject] else { return [] }
        let candidates: [AmllCandidate] = rows.compactMap { AmllCandidate($0) }
        let scored: [(item: AmllCandidate, rank: Int)] = candidates.map { (candidate: AmllCandidate) -> (item: AmllCandidate, rank: Int) in
            (item: candidate, rank: candidate.matchScore(for: song))
        }
        let filtered: [(item: AmllCandidate, rank: Int)] = scored.filter { $0.rank >= 70 }
        let matches: [(item: AmllCandidate, rank: Int)] = filtered.sorted { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.item.score > rhs.item.score : lhs.rank > rhs.rank
        }
        for match in matches.prefix(5) {
            if Task.isCancelled { break }
            guard let bytes = try? await amllData(path: "raw-lyrics/" + encoded(match.item.file)),
                  let xml = String(data: bytes, encoding: .utf8) else { continue }
            let lines = Self.parseTTML(xml)
            let duration = lines.map { max($0.time, $0.endTime ?? 0) }.max() ?? 0
            if lines.contains(where: { $0.hasWordTiming }),
               Self.amllDurationCompatible(expected: song.duration, candidate: duration) { return lines }
        }
        return []
    }

    static func parseTTML(_ text: String) -> [LyricLine] {
        let parser = XMLParser(data: Data(text.utf8))
        let delegate = TTMLDelegate()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        return parser.parse() ? ordered(delegate.lines) : []
    }
}

private final class TTMLDelegate: NSObject, XMLParserDelegate {
    private struct Segment {
        let start: Double
        let end: Double?
        var text: String
    }

    private final class Frame {
        let start: Double?
        let end: Double?
        let role: String
        /// x-bg 及其所有后代：其中的译文/音译是背景声的，不进主行副轨。
        let isBg: Bool
        /// 直接字符数据（上一个子元素之后未消费的纯文本/分隔空格）。
        var text = ""
        var segments: [Segment] = []
        var cleanedText: String {
            text.replacingOccurrences(of: #"[\r\n]\s*"#, with: "", options: .regularExpression)
        }

        init(_ attributes: [String: String], parentIsBg: Bool = false) {
            let begin = attributes["begin"].flatMap(TTMLDelegate.seconds)
            start = begin
            if let duration = attributes["dur"].flatMap(TTMLDelegate.seconds), let begin = begin,
               attributes["end"] == nil {
                end = begin + duration
            } else {
                end = attributes["end"].flatMap(TTMLDelegate.seconds)
            }
            role = attributes["ttm:role"] ?? attributes["role"] ?? ""
            isBg = parentIsBg || role == "x-bg"
        }
    }

    private var stack: [Frame] = []
    private var translation = ""
    private var romanization = ""
    var lines: [LyricLine] = []

    private static func seconds(_ raw: String) -> Double? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var scale = 1.0
        if value.hasSuffix("ms") {
            value.removeLast(2)
            scale = 0.001
        } else if value.hasSuffix("s") {
            value.removeLast()
        } else if value.hasSuffix("m") {
            value.removeLast()
            scale = 60
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var result = 0.0
        for part in parts {
            guard let number = Double(part), number >= 0 else { return nil }
            result = result * 60 + number
        }
        result *= scale
        return result.isFinite && result < 1e16 ? result : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let name = elementName.split(separator: ":").last
        if name == "p" {
            translation = ""
            romanization = ""
            stack = [Frame(attributeDict)]
        } else if name == "span", !stack.isEmpty {
            stack.append(Frame(attributeDict, parentIsBg: stack.last?.isBg ?? false))
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
    }

    /// 把 frame 中未消费的直接文本并入其 segments：纯空格作词间分隔附到上一词，
    /// 非空纯文本（无逐字时间的片段）保留为一个 segment，时间取相邻边界。
    private func flushPending(_ frame: Frame, boundary: Double?, keepSpaceSeparator: Bool) {
        // 无 segments 时直接文本就是该 frame 的正文，不能清掉。
        guard !frame.segments.isEmpty else { return }
        let pending = frame.cleanedText
        frame.text = ""
        guard !pending.isEmpty else { return }
        if pending.allSatisfy({ $0 == " " }) {
            if keepSpaceSeparator {
                frame.segments[frame.segments.count - 1].text += pending
            }
            return
        }
        let start = frame.segments.last?.end ?? boundary ?? frame.start ?? 0
        frame.segments.append(Segment(start: start, end: boundary ?? frame.end, text: pending))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last
        guard name == "p" || name == "span", let frame = stack.popLast() else { return }
        if name == "p" {
            finish(frame)
            return
        }
        guard let parent = stack.last else { return }
        // 背景声内部的译文/音译不污染主行。
        if frame.isBg && ["x-translation", "x-roman", "x-romanization"].contains(frame.role) {
            return
        }
        // 子元素尾部的纯文本/空格先并入其自身 segments（背景声词间空格在此保留）。
        flushPending(frame, boundary: frame.end, keepSpaceSeparator: true)
        let text = frame.segments.isEmpty ? frame.cleanedText : frame.segments.map(\.text).joined()
        switch frame.role {
        case "x-translation": translation += text
        case "x-roman", "x-romanization": romanization += text
        default:
            if frame.segments.isEmpty && frame.start == nil {
                // 无时间的纯文本 span：并入父级待消费文本，保持先后顺序。
                parent.text += text
            } else {
                // 父级在该子元素之前的纯文本/分隔空格先落位，再接子 segments。
                let childStart = frame.segments.first?.start ?? frame.start
                if parent.segments.isEmpty {
                    // 首个逐字片段之前的纯文本保留为 segment；纯空格（缩进）丢弃。
                    let pending = parent.cleanedText
                    parent.text = ""
                    if !pending.isEmpty, !pending.allSatisfy({ $0 == " " }) {
                        parent.segments.append(Segment(start: parent.start ?? childStart ?? 0,
                                                       end: childStart, text: pending))
                    }
                } else {
                    flushPending(parent, boundary: childStart, keepSpaceSeparator: true)
                }
                if !frame.segments.isEmpty {
                    parent.segments.append(contentsOf: frame.segments)
                } else if let start = frame.start, !text.isEmpty {
                    parent.segments.append(Segment(start: start, end: frame.end, text: text))
                }
            }
        }
    }

    private func finish(_ frame: Frame) {
        // 行尾纯文本保留为 segment；行尾纯空格不附到最后一个词。
        flushPending(frame, boundary: frame.end, keepSpaceSeparator: false)
        let segments = frame.segments
        guard let start = frame.start ?? segments.first?.start else { return }
        let words = segments.enumerated().map { index, part -> LyricWord in
            let next = index + 1 < segments.count ? segments[index + 1].start : frame.end
            let end = part.end ?? next ?? part.start
            return LyricWord(time: part.start, duration: max(0, end - part.start), text: part.text)
        }
        let plain = frame.cleanedText
        let text = (words.isEmpty ? plain : words.map(\.text).joined()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let trans = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        let roma = romanization.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(LyricLine(id: lines.count, time: start, text: text, words: words,
                               translation: trans.isEmpty ? nil : trans, romanization: roma.isEmpty ? nil : roma,
                               endTime: frame.end ?? words.last?.endTime))
    }
}
