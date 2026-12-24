import Foundation

func playableURL(_ raw: String) -> URL? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let prompt = #"(?:/|[?&])(?:vip[_-]?(?:prompt|tip|notice)|member[_-]?prompt|(?:is_try|is_trial|preview)=1)(?:[./?&#]|$)"#
    guard let url = URL(string: value), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
          !(url.host ?? "").isEmpty, value.range(of: prompt, options: [.regularExpression,.caseInsensitive]) == nil else { return nil }
    return url
}

enum BiliStreamPolicy {
    static let akamaiHost = "upos-hz-mirrorakam.akamaized.net"
    static let streamDomains = ["bilivideo.com", "bilivideo.cn", "mountaintoys.cn"]
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    static let referer = "https://www.bilibili.com"
    static let origin = "https://www.bilibili.com"

    static func hostMatchesDomain(_ host: String, domain: String) -> Bool {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedHost.isEmpty, !normalizedDomain.isEmpty else { return false }
        return normalizedHost == normalizedDomain || normalizedHost.hasSuffix("." + normalizedDomain)
    }

    static func isBiliStreamHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        if normalized == akamaiHost { return true }
        return streamDomains.contains { hostMatchesDomain(normalized, domain: $0) }
    }

    static func isBiliStreamURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host else { return false }
        return isBiliStreamHost(host)
    }

    static func playbackHeaders(for url: URL, cookie: String? = nil) -> [String: String] {
        guard isBiliStreamURL(url) else { return [:] }
        var headers: [String: String] = [
            "Referer": referer,
            "Origin": origin,
            "User-Agent": userAgent
        ]
        let host = (url.host ?? "").lowercased()
        let allowCookie = url.scheme?.lowercased() == "https" && host != akamaiHost
        if allowCookie, let trimmedCookie = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedCookie.isEmpty {
            headers["Cookie"] = trimmedCookie
        }
        return headers
    }

    static func resolvedHeaders(
        for url: URL,
        baseHeaders: [String: String] = [:],
        biliCookie: String? = nil
    ) -> [String: String] {
        var merged = baseHeaders
        for key in merged.keys where key.caseInsensitiveCompare("Cookie") == .orderedSame {
            merged.removeValue(forKey: key)
        }
        if isBiliStreamURL(url) {
            let biliHeaders = playbackHeaders(for: url, cookie: biliCookie)
            for (key, value) in biliHeaders {
                merged[key] = value
            }
        }
        return merged
    }

    static func streamURLScore(_ url: URL) -> Int {
        let host = (url.host ?? "").lowercased()
        let isBilivideo = hostMatchesDomain(host, domain: "bilivideo.com") || hostMatchesDomain(host, domain: "bilivideo.cn")
        if host.hasPrefix("upos-") && isBilivideo { return 3 }
        if isBilivideo { return 2 }
        if hostMatchesDomain(host, domain: "mountaintoys.cn") { return 1 }
        return 0
    }

    static func prioritizeStreamURLs(primary: String, backups: [String]) -> [URL] {
        var seen = Set<String>()
        var candidates: [(index: Int, url: URL)] = []
        let all = [primary] + backups
        for (idx, raw) in all.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted, let url = playableURL(trimmed) else { continue }
            candidates.append((idx, url))
        }
        return candidates.sorted { lhs, rhs in
            let lScore = streamURLScore(lhs.url)
            let rScore = streamURLScore(rhs.url)
            if lScore != rScore { return lScore > rScore }
            return lhs.index < rhs.index
        }.map(\.url)
    }
}

func isShortPlaybackPrompt(expected: TimeInterval?, actual: TimeInterval) -> Bool {
    (expected ?? 0) >= 60 && actual > 0 && actual <= 15
}

struct PlaybackAttempts: Sendable {
    // Freeze the maximum number of winners per play even if search IDs change.
    // Own + 4 platforms × 3 songs per script, own/KG directs, pin and two GD lanes.
    private let limit: Int
    var exhausted: Bool { candidates.count >= limit }

    init(scriptCount: Int = 0) {
        limit = 13 * scriptCount + 7
    }

    private(set) var candidates = Set<String>()
    private(set) var urls = Set<URL>()

    mutating func record(_ audio: ResolvedAudio) {
        if let id = audio.candidateID { candidates.insert(id) }
        urls.insert(audio.url)
    }

    func accept(_ audio: ResolvedAudio?, id: String) -> ResolvedAudio? {
        guard !exhausted, var audio, !candidates.contains(id), !urls.contains(audio.url) else { return nil }
        audio.candidateID = id
        return audio
    }
}

enum PlaybackPriority: Int, Sendable {
    case direct, exact, alternate

    func shouldWait(directPending: Bool, exactPending: Bool, elapsedMS: Int) -> Bool {
        if self != .direct && directPending && elapsedMS < 650 { return true }
        return self == .alternate && exactPending && elapsedMS < 400
    }
}

enum RaceDecision: Equatable {
    case waitForResult, startGD, exhausted

    static func next(remaining: Int, elapsed: Bool, gdStarted: Bool) -> Self {
        if !gdStarted && (elapsed || remaining == 0) { return .startGD }
        return remaining == 0 ? .exhausted : .waitForResult
    }
}

enum ScriptLane {
    case cross, regular

    static func next(occupied: Int, cross: Bool, regular: Bool, burst: Int) -> Self? {
        guard occupied < 4 else { return nil }
        if cross && (!regular || burst < 3) { return .cross }
        if regular { return .regular }
        return nil
    }
}

enum FixedAudioSource: String, CaseIterable, Identifiable, Sendable {
    case auto
    case direct
    case kugou
    case kuwo
    case netease
    case migu
    case qq

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动竞速"
        case .direct: return "本平台直链"
        case .kugou: return "酷狗"
        case .kuwo: return "酷我"
        case .netease: return "网易云"
        case .migu: return "咪咕"
        case .qq: return "QQ音乐"
        }
    }

    var targetPlatform: Platform? {
        switch self {
        case .kugou: return .kugou
        case .kuwo: return .kuwo
        case .netease: return .netease
        case .migu: return .migu
        case .qq: return .qq
        case .auto, .direct: return nil
        }
    }

    static let sheetOrder: [FixedAudioSource] = [.direct, .kugou, .kuwo, .netease, .migu, .qq, .auto]
}

enum FixedAudioSourceStore {
    private static let keyPrefix = "echo.resolver.fixedSource."

    static func identityKey(for song: Song) -> String {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(title)|\(artist)"
    }

    static func source(for song: Song) -> FixedAudioSource {
        guard let raw = UserDefaults.standard.string(forKey: keyPrefix + identityKey(for: song)),
              let parsed = FixedAudioSource(rawValue: raw) else {
            return .auto
        }
        return parsed
    }

    static func set(_ source: FixedAudioSource, for song: Song) {
        let key = keyPrefix + identityKey(for: song)
        if source == .auto {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(source.rawValue, forKey: key)
        }
    }
}

private struct Match: Sendable {
    let song: Song
    let exact: Bool
}

private enum Event: Sendable {
    case timer, grace(Int), gd(ResolvedAudio?)
    case finished(PlaybackPriority, PlaybackPriority, ResolvedAudio?)
}

private func firstSuccess<T: Sendable, R: Sendable>(
    _ inputs: [T], limit: Int = 4, resolve: @escaping @Sendable (T) async -> R?
) async -> R? {
    await withTaskGroup(of: R?.self) { group in
        defer { group.cancelAll() }
        var iterator = inputs.makeIterator()
        for _ in 0..<limit {
            guard !Task.isCancelled, let value = iterator.next() else { break }
            group.addTask { await resolve(value) }
        }
        for await result in group {
            if let result { return result }
            if !Task.isCancelled, let value = iterator.next() {
                group.addTask { await resolve(value) }
            }
        }
        return nil
    }
}

struct Resolver: Sendable {
    var search = SearchClient()
    var engine = LxScriptEngine.shared
    var gd = GdMusic.shared

    func resolve(_ song: Song, quality: String = "320k", excluding attempts: PlaybackAttempts = .init()) async throws -> ResolvedAudio {
        Task { @MainActor in
            LogStore.shared.log("开始解析音源: \(song.title) (\(song.platform.displayName))", level: .info, category: "Resolver")
        }
        do {
            let resolved = try await withThrowingTaskGroup(of: ResolvedAudio.self) { group in
                group.addTask {
                    try await Task.sleep(for: .seconds(25))
                    throw URLError(.timedOut)
                }
                group.addTask {
                    let fixed = FixedAudioSourceStore.source(for: song)
                    if fixed == .direct || song.platform == .bilibili {
                        guard let audio = await native(song, quality, attempts) else {
                            throw URLError(.resourceUnavailable)
                        }
                        return audio
                    }
                    if attempts.candidates.isEmpty, let platform = fixed.targetPlatform {
                        if let audio = await resolveFixedPlatformWithTimeout(song, platform: platform, quality: quality),
                           !attempts.urls.contains(audio.url) { return audio }
                        try Task.checkCancellation()
                    }
                    guard let audio = await race(song, quality, attempts) else {
                        try Task.checkCancellation()
                        throw URLError(.resourceUnavailable)
                    }
                    return audio
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                try Task.checkCancellation()
                return first
            }
            let host = resolved.url.host ?? "unknown"
            Task { @MainActor in
                LogStore.shared.log("音源解析成功: \(resolved.sourceName) [host=\(host)]", level: .info, category: "Resolver")
            }
            return resolved
        } catch {
            if !(error is CancellationError) {
                let desc = error.localizedDescription
                Task { @MainActor in
                    LogStore.shared.log("音源解析失败: \(song.title) (\(song.platform.displayName)) - \(desc)", level: .warning, category: "Resolver")
                }
            }
            throw error
        }
    }

    private func resolveFixedPlatformWithTimeout(_ song: Song, platform: Platform, quality: String) async -> ResolvedAudio? {
        await withTaskGroup(of: ResolvedAudio?.self) { group in
            group.addTask {
                await resolveFixedPlatform(song, platform: platform, quality: quality)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            defer { group.cancelAll() }
            if let first = await group.next() {
                return first
            }
            return nil
        }
    }

    private func resolveFixedPlatform(_ song: Song, platform: Platform, quality: String) async -> ResolvedAudio? {
        if song.platform == platform, let audio = await native(song, quality, .init()) {
            return audio
        }
        let keyword = song.title + " " + song.artist
        let results = (try? await search.search(platform: platform, keyword: keyword, includeCovers: false)) ?? []
        let ranked = Array(Self.rank(song, results).prefix(2))
        for candidate in ranked {
            if Task.isCancelled { return nil }
            if let audio = await native(candidate, quality, .init()) {
                return audio
            }
        }
        let scripts = Array(await engine.scripts.filter(\.enabled).prefix(3))
        if !scripts.isEmpty {
            for candidate in ranked {
                for script in scripts {
                    if Task.isCancelled { return nil }
                    if let audio = await scriptAudio(script, candidate, quality, .init(), cross: true) {
                        return audio
                    }
                }
            }
        }
        return nil
    }

    private func native(_ song: Song, _ quality: String, _ attempts: PlaybackAttempts) async -> ResolvedAudio? {
        let id = "direct:" + song.id
        guard !Task.isCancelled, !attempts.candidates.contains(id) else { return nil }
        return attempts.accept(try? await direct(song, quality: quality), id: id)
    }

    private func scriptAudio(_ script: LxScript, _ song: Song, _ quality: String,
                             _ attempts: PlaybackAttempts, cross: Bool) async -> ResolvedAudio? {
        let id = script.id.uuidString + ":" + song.id
        guard !Task.isCancelled, !attempts.candidates.contains(id) else { return nil }
        let audio = await ScriptSlots.shared.run(script, song, quality, cross: cross)
        return attempts.accept(audio, id: id)
    }

    private func crossPlatform(_ song: Song, _ quality: String, _ scripts: [LxScript],
                               _ attempts: PlaybackAttempts) async -> (PlaybackPriority, ResolvedAudio)? {
        let order: [Platform] = [.kugou, .kuwo, .netease, .migu]
        let matches = await withTaskGroup(of: (Platform, [Match]).self) { group in
            for platform in order where platform != song.platform && (platform == .kugou || !scripts.isEmpty) {
                group.addTask {
                    let results = try? await search.search(platform: platform, keyword: song.title + " " + song.artist, includeCovers: false)
                    return (platform, Self.ranked(song, results ?? []))
                }
            }
            var found = [Platform: [Match]]()
            for await (platform, list) in group { found[platform] = list }
            return (0..<3).flatMap { index in
                order.compactMap { platform -> Match? in
                    guard let list = found[platform], index < list.count else { return nil }
                    return list[index]
                }
            }
        }
        return await firstSuccess(matches) { match -> (PlaybackPriority, ResolvedAudio)? in
            let candidate = match.song
            let priority: PlaybackPriority = match.exact ? .exact : .alternate
            if candidate.platform == .kugou {
                let direct = await withTaskGroup(of: ResolvedAudio?.self) { group in
                    defer { group.cancelAll() }
                    group.addTask { await native(candidate, quality, attempts) }
                    group.addTask {
                        try? await Task.sleep(for: .seconds(10))
                        return nil
                    }
                    return await group.next() ?? nil
                }
                if let direct { return (priority, direct) }
            }
            guard let audio = await firstSuccess(scripts, resolve: {
                await scriptAudio($0, candidate, quality, attempts, cross: true)
            }) else { return nil }
            return (priority, audio)
        }
    }

    private func race(_ song: Song, _ quality: String, _ attempts: PlaybackAttempts) async -> ResolvedAudio? {
        let scripts = await engine.scripts.filter(\.enabled)
        return await withTaskGroup(of: Event.self) { group in
            defer { group.cancelAll() }
            var directPending = song.platform == .netease || song.platform == .kugou
            if directPending {
                group.addTask { .finished(.direct, .direct, await native(song, quality, attempts)) }
            }
            let imported: PlaybackPriority = song.platform == .netease ? .alternate : .exact
            group.addTask {
                let audio = await firstSuccess(scripts, limit: 3) {
                    await scriptAudio($0, song, quality, attempts, cross: false)
                }
                return .finished(imported, imported, audio)
            }
            group.addTask {
                let result = await crossPlatform(song, quality, scripts, attempts)
                return .finished(.exact, result?.0 ?? .alternate, result?.1)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return .timer
            }
            var pending = directPending ? 3 : 2
            var exactPending = imported == .exact ? 2 : 1
            var best: (PlaybackPriority, ResolvedAudio)?
            var elapsedMS = 0
            var gdStarted = !GdMusic.isEnabled
            var elapsed = false
            while !Task.isCancelled, let event = await group.next() {
                switch event {
                case .timer: elapsed = true
                case .grace(let ms): elapsedMS = max(elapsedMS, ms)
                case .gd(let audio):
                    pending -= 1
                    if best == nil, let audio { return audio }
                case .finished(let lane, let priority, let audio):
                    pending -= 1
                    if lane == .direct { directPending = false }
                    if lane == .exact { exactPending -= 1 }
                    if let audio {
                        if best == nil {
                            for ms in [400, 650] {
                                group.addTask {
                                    try? await Task.sleep(for: .milliseconds(ms))
                                    return .grace(ms)
                                }
                            }
                        }
                        if priority.rawValue < (best?.0.rawValue ?? Int.max) { best = (priority, audio) }
                    }
                }
                if let best {
                    if !best.0.shouldWait(directPending: directPending, exactPending: exactPending > 0,
                                          elapsedMS: elapsedMS) { return best.1 }
                    continue
                }
                switch RaceDecision.next(remaining: pending, elapsed: elapsed, gdStarted: gdStarted) {
                case .exhausted: return nil
                case .startGD:
                    gdStarted = true
                    pending += 1
                    group.addTask { .gd(await gd.resolve(song, excluding: attempts)) }
                case .waitForResult: break
                }
            }
            return nil
        }
    }

    static func rank(_ song: Song, _ candidates: [Song]) -> [Song] {
        ranked(song, candidates).map(\.song)
    }

    private static func ranked(_ song: Song, _ candidates: [Song]) -> [Match] {
        func clean(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        func base(_ text: String) -> String {
            let suffix = #"(?:\s*(?:[(（【\[]|[-–—])\s*(?:live(?: ?版|\s+(?:at|in|from)\s+.+)?|现场版?|.*演唱会(?:现场)?版?|录音室版|studio version|《[^》]+》(?:第.+期)?|.+第[零一二三四五六七八九十0-9]+期)\s*[)）】\]]?\s*)+$"#
            return clean(text.replacingOccurrences(of: suffix, with: "", options: [.regularExpression,.caseInsensitive]))
        }
        func tokens(_ text: String) -> Set<String> {
            Set(text.lowercased().components(separatedBy: CharacterSet(charactersIn: "/、,，&;；")).map {
                clean($0.replacingOccurrences(of: #" (feat|ft\.).*"#, with: "", options: .regularExpression))
            }.filter { !$0.isEmpty })
        }
        let title = clean(song.title), artists = tokens(song.artist)
        guard !title.isEmpty, !artists.isEmpty else { return [] }
        var ranked = [(Song,Int,Double)]()
        for candidate in candidates {
            let exact = title == clean(candidate.title)
            let other = tokens(candidate.artist)
            guard exact || base(song.title) == base(candidate.title), !other.isEmpty,
                  artists.isSubset(of: other) || other.isSubset(of: artists) else { continue }
            var difference = Double.infinity
            if let a = song.duration, let b = candidate.duration, a > 0, b > 0 {
                difference = abs(a.rounded(.down) - b.rounded(.down))
                if difference > 30 { continue }
            }
            ranked.append((candidate, (exact ? 2 : 0) + (artists == other ? 1 : 0), difference))
        }
        return ranked.sorted { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }.prefix(3).map { Match(song: $0.0, exact: $0.1 == 3) }
    }

    private func direct(_ song: Song, quality: String = "320k") async throws -> ResolvedAudio? {
        let id = encoded(song.platformId)
        let targetQuality = AudioQuality.from(raw: quality)
        func result(_ value: String, seconds: Double = 0) -> ResolvedAudio? {
            if let expected = song.duration, expected >= 60, seconds > 0, seconds < expected * 0.6 {
                return nil
            }
            guard let url = playableURL(value) else { return nil }
            return ResolvedAudio(url: url, sourceName: song.platform.displayName)
        }
        switch song.platform {
        case .netease:
            // TODO: support Android's authenticated EAPI v1 session. Phase 1 uses the public player endpoint.
            let br = targetQuality.neteaseBitrate
            let root = try await search.get("https://music.163.com/api/song/enhance/player/url?ids=%5B\(id)%5D&br=\(br)",
                                            headers: ["Referer":"https://music.163.com/"], timeout: 5)
            guard let item = root.rows("data").first, item.string("code") == "200",
                  item["freeTrialInfo"] == nil || item["freeTrialInfo"] is NSNull,
                  !["1", "true"].contains(item.string("isTrial").lowercased()) else { return nil }
            return result(item.string("url"), seconds: (Double(item.string("time")) ?? 0)/1000)
        case .bilibili:
            let view = try await search.get("https://api.bilibili.com/x/web-interface/view?bvid=" + id, headers: SearchClient.biliHeaders)
            let cid = view.object("data").string("cid")
            guard !cid.isEmpty else { return nil }
            let data = try await search.bili("player/wbi/playurl", params: [
                "bvid":song.platformId, "cid":cid, "fnval":"16", "qn":"80", "fourk":"1"])
            let streams = data.object("dash").rows("audio").sorted {
                (Int($0.string("bandwidth")) ?? 0) > (Int($1.string("bandwidth")) ?? 0)
            }
            var urls = [URL]()
            for stream in streams {
                let primary = stream.string("baseUrl").isEmpty ? stream.string("base_url") : stream.string("baseUrl")
                var backups: [String] = []
                for key in ["backupUrl", "backup_url"] {
                    if let list = stream[key] as? [String] {
                        backups.append(contentsOf: list)
                    } else {
                        let single = stream.string(key)
                        if !single.isEmpty { backups.append(single) }
                    }
                }
                let prioritized = BiliStreamPolicy.prioritizeStreamURLs(primary: primary, backups: backups)
                for url in prioritized where !urls.contains(url) { urls.append(url) }
            }
            guard let first = urls.first else { return nil }
            return ResolvedAudio(url: first, sourceName: song.platform.displayName,
                                 headers: BiliStreamPolicy.playbackHeaders(for: first),
                                 backupURLs: Array(urls.dropFirst()))
        case .kugou:
            for (type, field) in targetQuality.kugouCandidates {
                guard let hash = song.raw[field], !hash.isEmpty else { continue }
                try Task.checkCancellation()
                guard let root = try? await kugou(song, hash, type), root.string("status") == "1",
                      ["","0"].contains(root.string("error_code")), root.string("is_free_part") != "1" else { continue }
                let time = Double(root.string("timeLength")) ?? Double(root.string("timelength")) ?? 0
                var playable = [URL]()
                for key in ["url","backup_url"] {
                    let urls = root[key] as? [String] ?? [root.string(key)]
                    for url in urls {
                        if let audio = result(url, seconds: time > 10000 ? time/1000 : time),
                           !playable.contains(audio.url) { playable.append(audio.url) }
                    }
                }
                if let first = playable.first {
                    return ResolvedAudio(url: first, sourceName: song.platform.displayName,
                                         backupURLs: Array(playable.dropFirst()))
                }
            }
            return nil
        default: return nil
        }
    }

    private func kugou(_ song: Song, _ hash: String, _ quality: String) async throws -> JSONObject {
        // Android's temporary identity path avoids registering Android device details on iOS.
        let dfid = "-", mid = lxMD5(dfid), time = String(Int(Date().timeIntervalSince1970))
        let album = song.raw["albumId"] ?? ""
        var params = ["album_id":album.isEmpty ? "0" : album, "area_code":"1", "hash":hash,
            "ssa_flag":"is_fromtrack", "version":"11430", "page_id":"151369488", "quality":quality,
            "album_audio_id":Int64(song.platformId) == nil ? "0" : song.platformId,
            "behavior":"play", "pid":"2", "cmd":"26", "pidversion":"3001", "IsFreePart":"0",
            "cdnBackup":"1", "module":"", "clienttime":time, "appid":"3116", "clientver":"11440",
            "dfid":dfid, "mid":mid, "uuid":lxMD5(dfid + mid), "userid":"0",
            "key":lxMD5(hash + "57ae12eb6890223e355ccfcb74f4f34d3116" + mid + "0")]
        let salt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
        let pairs = params.keys.sorted().map { $0 + "=" + (params[$0] ?? "") }.joined()
        params["signature"] = lxMD5(salt + pairs + salt)
        return try await search.get("https://gateway.kugou.com/v5/url?" + query(params), headers: [
            "x-router":"tracker.kugou.com", "dfid":dfid, "clienttime":time, "mid":mid,
            "User-Agent":"Android12-1070-11440-130-0-NetMusic-wifi"], timeout: 5)
    }
}
