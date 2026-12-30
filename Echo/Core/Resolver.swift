import AVFoundation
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

// MARK: - Preview / Trial Detection & AVURLAsset Duration Probe

enum ResolverError: Error, Equatable, Sendable {
    case previewOnly
    case staleRequest
}

func isShortPlaybackPrompt(expected: TimeInterval?, actual: TimeInterval) -> Bool {
    (expected ?? 0) >= 60 && actual > 0 && actual <= 15
}

/// Preview/trial clip heuristic: when expected song duration >= 60s and actual probed/observed
/// duration is finite, positive, and below 60% of expected, treat as a trial/preview clip.
func isPreviewDuration(expected: TimeInterval?, actual: TimeInterval?) -> Bool {
    guard let expected, expected.isFinite, expected >= 60,
          let actual, actual.isFinite, actual > 0 else {
        return false
    }
    return actual < expected * 0.60
}

enum ReadyDurationVerdict: Equatable, Sendable {
    case acceptable
    case shortPrompt
    case previewClip
}

func evaluateReadyDuration(expected: TimeInterval?, actual: TimeInterval) -> ReadyDurationVerdict {
    if isShortPlaybackPrompt(expected: expected, actual: actual) { return .shortPrompt }
    if isPreviewDuration(expected: expected, actual: actual) { return .previewClip }
    return .acceptable
}

enum AudioProbeOutcome: Equatable, Sendable {
    case duration(TimeInterval)
    case indefinite
    case timedOut
    case failed
}

typealias AudioDurationProber = @Sendable (URL, [String: String]) async -> AudioProbeOutcome

enum AudioDurationProbe {
    static let defaultTimeout: Duration = .seconds(2)

    // Streaming will check the actual AVPlayerItem. Avoid spending signed URLs
    // on an extra GET or loading a playlist twice.
    static func probeForPlayback(url: URL, headers: [String: String]) async -> AudioProbeOutcome {
        guard url.query == nil, !url.isAudioPlaylist else { return .indefinite }
        return await probe(url: url, headers: headers, timeout: .milliseconds(250))
    }

    /// Only wait for the first result. A task group would also await a stalled AVFoundation load on exit.
    static func probe(
        url: URL,
        headers: [String: String] = [:],
        timeout: Duration = defaultTimeout
    ) async -> AudioProbeOutcome {
        guard !url.isFileURL else { return .indefinite }
        let resolvedHeaders = BiliStreamPolicy.resolvedHeaders(for: url, baseHeaders: headers, biliCookie: nil)
        let allowsCellular = PrefetchNetworkPolicy.allowsCellularAccess
        var options: [String: Any] = [
            AVURLAssetPreferPreciseDurationAndTimingKey: false,
            AVURLAssetAllowsCellularAccessKey: allowsCellular
        ]
        if !resolvedHeaders.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = resolvedHeaders
        }
        let asset = AVURLAsset(url: url, options: options)
        let (outcomes, continuation) = AsyncStream<AudioProbeOutcome>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let load = Task {
            do {
                let duration = try await asset.load(.duration)
                let seconds = duration.seconds
                continuation.yield(duration.isNumeric && seconds.isFinite && seconds > 0
                    ? .duration(seconds) : .indefinite)
            } catch {
                continuation.yield(.failed)
            }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            continuation.yield(.timedOut)
        }
        defer {
            continuation.finish()
            timer.cancel()
            load.cancel()
            asset.cancelLoading()
        }
        var iterator = outcomes.makeAsyncIterator()
        return await iterator.next() ?? .failed
    }

    /// Only definite preview durations eliminate a candidate; timeout/indefinite/failure allow playback.
    static func shouldEliminate(expected: TimeInterval?, outcome: AudioProbeOutcome) -> Bool {
        switch outcome {
        case .duration(let actual):
            return isPreviewDuration(expected: expected, actual: actual)
        case .indefinite, .timedOut, .failed:
            return false
        }
    }
}

// MARK: - Playback Activity Gate (startup probe yields to active playback resolution)

actor PlaybackActivityGate {
    static let shared = PlaybackActivityGate()

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Never>
    }

    private var activeCount = 0
    private var waiters: [Waiter] = []

    var isPlaybackResolving: Bool { activeCount > 0 }

    func beginPlaybackResolve() {
        activeCount += 1
    }

    func endPlaybackResolve() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending {
                waiter.continuation.resume()
            }
        }
    }

    func waitUntilIdle() async {
        guard activeCount > 0, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if activeCount == 0 || Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: idx).continuation.resume()
        }
    }
}

// MARK: - Cross-Platform Negative Cache (aligns Android PreviewFullVersionResolver.kt)

enum CrossPlatformNegativeCacheReason: Equatable, Sendable {
    /// All searched platforms succeeded with 0 matched candidates.
    case noCandidates
    /// One or more searches failed, or all matched candidates failed resolution.
    case allFailed
    /// Overall resolve timeout — never cached.
    case overallTimeout

    var ttl: TimeInterval {
        switch self {
        case .noCandidates: return 5 * 60
        case .allFailed: return 60
        case .overallTimeout: return 0
        }
    }
}

final class CrossPlatformNegativeCache: @unchecked Sendable {
    static let shared = CrossPlatformNegativeCache()

    private let lock = NSLock()
    private var entries: [String: (expiresAt: Date, scope: String)] = [:]
    private let capacity: Int

    init(capacity: Int = 500) {
        self.capacity = max(1, capacity)
    }

    static func key(for song: Song) -> String {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(song.platform.rawValue):\(song.platformId):\(title):\(artist)"
    }

    func isNegativeCached(for song: Song, scope: String = "", now: Date = Date()) -> Bool {
        let cacheKey = Self.key(for: song)
        return lock.withLock {
            guard let entry = entries[cacheKey], entry.scope == scope else { return false }
            if now < entry.expiresAt {
                return true
            }
            entries.removeValue(forKey: cacheKey)
            return false
        }
    }

    func record(for song: Song, reason: CrossPlatformNegativeCacheReason, scope: String = "", now: Date = Date()) {
        let ttl = reason.ttl
        guard ttl > 0 else { return }
        let cacheKey = Self.key(for: song)
        lock.withLock {
            entries = entries.filter { $0.value.expiresAt > now }
            if entries.count >= capacity, entries[cacheKey] == nil {
                if let earliest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                    entries.removeValue(forKey: earliest)
                }
            }
            entries[cacheKey] = (now.addingTimeInterval(ttl), scope)
        }
    }

    func invalidate(for song: Song) {
        let cacheKey = Self.key(for: song)
        lock.withLock {
            _ = entries.removeValue(forKey: cacheKey)
        }
    }

    func clearAll() {
        lock.withLock { entries.removeAll() }
    }
}

// MARK: - Attempts, Priorities & Race Arbitration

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

    /// 仅排除已失效/报错的直链本身，不封禁原音源，便于过期预取直链回退完整竞速时重新获取新直链。
    mutating func recordURLOnly(_ url: URL) {
        urls.insert(url)
    }

    func accept(_ audio: ResolvedAudio?, id: String) -> ResolvedAudio? {
        guard !exhausted, let audio, !candidates.contains(id) else { return nil }
        var selected: ResolvedAudio
        if !urls.contains(audio.url) {
            let filteredBackups = audio.backupURLs.filter { !urls.contains($0) }
            selected = filteredBackups.count == audio.backupURLs.count
                ? audio
                : audio.replacingURL(audio.url, backups: filteredBackups)
        } else {
            let availableBackups = audio.backupURLs.filter { !urls.contains($0) }
            guard let promoted = availableBackups.first else { return nil }
            selected = audio.replacingURL(promoted, backups: Array(availableBackups.dropFirst()))
        }
        selected.candidateID = id
        return selected
    }
}

final class PlaybackAttemptLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: PlaybackAttempts
    private var rejectedPreviewFlag = false

    let mode: ResolveMode

    init(_ attempts: PlaybackAttempts, mode: ResolveMode = .normal) {
        self.mode = mode
        self.attempts = attempts
    }

    var snapshot: PlaybackAttempts {
        lock.withLock { attempts }
    }

    var rejectedPreview: Bool {
        lock.withLock { rejectedPreviewFlag }
    }

    var exhausted: Bool {
        lock.withLock { attempts.exhausted }
    }

    var excludedCount: Int {
        lock.withLock { attempts.candidates.count + attempts.urls.count }
    }

    func containsCandidate(_ id: String) -> Bool {
        lock.withLock { attempts.candidates.contains(id) }
    }

    func accept(_ audio: ResolvedAudio?, id: String) -> ResolvedAudio? {
        lock.withLock { attempts.accept(audio, id: id) }
    }

    func recordExclusion(_ audio: ResolvedAudio, isPreview: Bool = false) {
        lock.withLock {
            attempts.record(audio)
            if isPreview { rejectedPreviewFlag = true }
        }
    }

    func markPreviewRejected() {
        lock.withLock { rejectedPreviewFlag = true }
    }
}

enum PlaybackPriority: Int, Sendable {
    case direct, exact, alternate

    func shouldWait(
        directPending: Bool,
        exactPending: Bool,
        elapsedMS: Int,
        directGraceMS: Int = 650,
        exactGraceMS: Int = 400
    ) -> Bool {
        if self != .direct && directPending && elapsedMS < directGraceMS { return true }
        return self == .alternate && exactPending && elapsedMS < exactGraceMS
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

enum ResolveMode: Sendable, Equatable {
    case normal
    case prefetch
    case prefetchFull
    case download

    var isCompactPrefetch: Bool { self == .prefetch }
    var isPrefetch: Bool { self == .prefetch || self == .prefetchFull }
    var allowsGdFallback: Bool { self != .prefetch }
}

struct PlaybackRaceLane: Sendable {
    let name: String
    let maxPriority: PlaybackPriority
    let resolve: @Sendable () async -> (PlaybackPriority, ResolvedAudio)?
}

struct PlaybackRaceConfig: Sendable {
    var exactGraceMS: Int = 400
    var directGraceMS: Int = 650
    var gdDelayMS: Int = 3_000
}

enum PlaybackRaceEngine {
    private enum RaceEvent: Sendable {
        case gdDelayElapsed
        case grace(Int)
        case laneFinished(index: Int, priority: PlaybackPriority, audio: ResolvedAudio?)
        case gdFinished(ResolvedAudio?)
    }

    /// Runs all primary lanes simultaneously under direct > exact > alternate priority with
    /// 650ms / 400ms grace windows, immediate grace short-circuit when higher lines fail,
    /// GD fallback after 3s (or immediately when all primary lanes fail), and epoch gating.
    static func run(
        lanes: [PlaybackRaceLane],
        config: PlaybackRaceConfig = .init(),
        gdFallback: (@Sendable () async -> ResolvedAudio?)? = nil,
        isEpochCurrent: @escaping @Sendable () -> Bool = { true }
    ) async -> ResolvedAudio? {
        guard !Task.isCancelled, isEpochCurrent(), !lanes.isEmpty || gdFallback != nil else { return nil }
        return await withTaskGroup(of: RaceEvent.self) { group in
            defer { group.cancelAll() }

            var pendingPriorities: [Int: PlaybackPriority] = [:]
            for (idx, lane) in lanes.enumerated() {
                pendingPriorities[idx] = lane.maxPriority
                group.addTask {
                    let outcome = await lane.resolve()
                    return .laneFinished(
                        index: idx,
                        priority: outcome?.0 ?? lane.maxPriority,
                        audio: outcome?.1
                    )
                }
            }

            var gdStarted = (gdFallback == nil)
            var gdPending = false
            var gdDelayElapsed = false

            if !gdStarted {
                let delayMS = config.gdDelayMS
                group.addTask {
                    if delayMS > 0 {
                        try? await Task.sleep(for: .milliseconds(delayMS))
                    }
                    return .gdDelayElapsed
                }
            }

            var best: (PlaybackPriority, ResolvedAudio)?
            var graceStarted = false
            var elapsedMS = 0

            func startGDIfNeeded(in taskGroup: inout TaskGroup<RaceEvent>) -> Bool {
                guard !gdStarted, let fallback = gdFallback, isEpochCurrent() else { return false }
                gdStarted = true
                gdPending = true
                taskGroup.addTask {
                    .gdFinished(await fallback())
                }
                return true
            }

            if lanes.isEmpty {
                _ = startGDIfNeeded(in: &group)
            }

            while !Task.isCancelled, isEpochCurrent(), let event = await group.next() {
                guard !Task.isCancelled, isEpochCurrent() else { return nil }
                switch event {
                case .gdDelayElapsed:
                    gdDelayElapsed = true
                case .grace(let ms):
                    elapsedMS = max(elapsedMS, ms)
                case .gdFinished(let audio):
                    gdPending = false
                    if best == nil, let audio, isEpochCurrent() {
                        return audio
                    }
                case .laneFinished(let idx, let priority, let audio):
                    pendingPriorities.removeValue(forKey: idx)
                    if let audio {
                        if !graceStarted {
                            graceStarted = true
                            let exactMS = config.exactGraceMS
                            let directMS = config.directGraceMS
                            if exactMS > 0 {
                                group.addTask {
                                    try? await Task.sleep(for: .milliseconds(exactMS))
                                    return .grace(exactMS)
                                }
                            }
                            if directMS > 0 {
                                group.addTask {
                                    try? await Task.sleep(for: .milliseconds(directMS))
                                    return .grace(directMS)
                                }
                            }
                        }
                        if priority.rawValue < (best?.0.rawValue ?? Int.max) {
                            best = (priority, audio)
                        }
                    }
                }

                if let currentBest = best {
                    let directPending = pendingPriorities.values.contains(.direct)
                    let exactPending = pendingPriorities.values.contains(.exact)
                    if !currentBest.0.shouldWait(
                        directPending: directPending,
                        exactPending: exactPending,
                        elapsedMS: elapsedMS,
                        directGraceMS: config.directGraceMS,
                        exactGraceMS: config.exactGraceMS
                    ) {
                        return isEpochCurrent() ? currentBest.1 : nil
                    }
                    continue
                }

                let remaining = pendingPriorities.count + (gdPending ? 1 : 0)
                switch RaceDecision.next(remaining: remaining, elapsed: gdDelayElapsed, gdStarted: gdStarted) {
                case .exhausted:
                    return nil
                case .startGD:
                    if !startGDIfNeeded(in: &group) && remaining == 0 {
                        return nil
                    }
                case .waitForResult:
                    break
                }
            }
            return nil
        }
    }
}

// MARK: - Fixed Audio Source (bridged to PlaybackSourceStore)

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
    static func identityKey(for song: Song) -> String {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(title)|\(artist)"
    }

    static func source(for song: Song) -> FixedAudioSource {
        PlaybackSourceStore.shared.manualFixedSource(for: song)
    }

    static func set(_ source: FixedAudioSource, for song: Song) {
        PlaybackSourceStore.shared.setManualFixed(source, for: song)
    }
}

/// 手动切换音源结果评估模型（纯值可单测，用于用户可见 Toast 反馈）。
enum SourceSwitchOutcome: Equatable, Sendable {
    case switched(sourceName: String)
    case restoredAuto(sourceName: String)
    case fellBack(requested: FixedAudioSource, actualSourceName: String)
    case failed(requested: FixedAudioSource, reason: String)
    case unsupported(reason: String)

    var toastMessage: String {
        switch self {
        case .switched(let name):
            return "已切换音源：\(name)"
        case .restoredAuto(let name):
            return "已恢复自动竞速：\(name)"
        case .fellBack(let requested, let actual):
            return "\(requested.displayName)暂无可用音源，已回退：\(actual)"
        case .failed(let requested, let reason):
            return "切换至\(requested.displayName)失败：\(reason)"
        case .unsupported(let reason):
            return reason
        }
    }

    static func evaluate(
        requested: FixedAudioSource,
        resolved: ResolvedAudio
    ) -> SourceSwitchOutcome {
        let display = resolved.sourceName.isEmpty ? "未知音源" : resolved.sourceName
        switch requested {
        case .auto:
            return .restoredAuto(sourceName: display)
        case .direct:
            if resolved.playbackSource?.kind == .direct {
                return .switched(sourceName: display)
            }
            return .fellBack(requested: requested, actualSourceName: display)
        case .kugou, .kuwo, .netease, .migu, .qq:
            if let target = requested.targetPlatform,
               resolved.playbackSource?.kind != .gd,
               let resolvedPlatform = resolved.playbackSource?.targetPlatform,
               resolvedPlatform == target {
                return .switched(sourceName: display)
            }
            return .fellBack(requested: requested, actualSourceName: display)
        }
    }

    static func failure(
        requested: FixedAudioSource,
        error: Error?,
        songPlatform: Platform
    ) -> SourceSwitchOutcome {
        if let resolverError = error as? ResolverError, resolverError == .previewOnly {
            return .failed(requested: requested, reason: "仅获取到试听片段")
        }
        if let xmError = error as? XimalayaError {
            return .failed(requested: requested, reason: xmError.localizedDescription)
        }
        if requested == .direct && !Resolver.supportsDirectPlayback(for: songPlatform) {
            return .failed(requested: requested, reason: "\(songPlatform.displayName)暂不支持原平台直链")
        }
        return .failed(requested: requested, reason: "暂无可用音源")
    }
}

private struct Match: Sendable {
    let song: Song
    let exact: Bool
}

private func firstSuccess<T: Sendable, R: Sendable>(
    _ inputs: [T], limit: Int = 4, resolve: @escaping @Sendable (T) async -> R?
) async -> R? {
    await withTaskGroup(of: R?.self) { group in
        defer { group.cancelAll() }
        var iterator = inputs.makeIterator()
        for _ in 0..<max(1, limit) {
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

// MARK: - Resolver

struct Resolver: Sendable {
    var search = SearchClient()
    var engine = LxScriptEngine.shared
    var gd = GdMusic.shared
    var sourceStore = PlaybackSourceStore.shared
    var negativeCache = CrossPlatformNegativeCache.shared
    var prober: AudioDurationProber?

    static let pinTimeout: Duration = .milliseconds(3500)
    static let manualPinTimeout: Duration = .seconds(10)
    static let maxPreviewRetryRounds = 2

    static func supportsDirectPlayback(for platform: Platform) -> Bool {
        switch platform {
        case .netease, .kugou, .bilibili, .ximalaya:
            return true
        case .kuwo, .migu, .qq:
            return false
        }
    }

    static func isDownloadAllowed(for platform: Platform) -> Bool {
        switch platform {
        case .ximalaya:
            return false
        case .kugou, .kuwo, .netease, .bilibili, .migu, .qq:
            return true
        }
    }

    func resolve(
        _ song: Song,
        quality: String = "320k",
        excluding attempts: PlaybackAttempts = .init(),
        mode: ResolveMode = .normal,
        bypassNegativeCache: Bool = false,
        isListenTogetherActive: Bool = false,
        isEpochCurrent: @escaping @Sendable () -> Bool = { true }
    ) async throws -> ResolvedAudio {
        if mode == .normal {
            await PlaybackActivityGate.shared.beginPlaybackResolve()
        }
        do {
            let resolved = try await resolveInner(
                song,
                quality: quality,
                excluding: attempts,
                mode: mode,
                bypassNegativeCache: bypassNegativeCache,
                isListenTogetherActive: isListenTogetherActive,
                isEpochCurrent: isEpochCurrent
            )
            if mode == .normal {
                await PlaybackActivityGate.shared.endPlaybackResolve()
            }
            return resolved
        } catch {
            if mode == .normal {
                await PlaybackActivityGate.shared.endPlaybackResolve()
            }
            throw error
        }
    }

    private func resolveInner(
        _ song: Song,
        quality: String,
        excluding attempts: PlaybackAttempts,
        mode: ResolveMode,
        bypassNegativeCache: Bool,
        isListenTogetherActive: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async throws -> ResolvedAudio {
        if mode == .normal {
            Task { @MainActor in
                LogStore.shared.log("开始解析音源: \(song.title) (\(song.platform.displayName))", level: .info, category: "Resolver")
            }
        }
        try Task.checkCancellation()
        guard isEpochCurrent() else { throw ResolverError.staleRequest }
        if bypassNegativeCache {
            negativeCache.invalidate(for: song)
        }
        do {
            let resolved = try await withThrowingTaskGroup(of: ResolvedAudio.self) { group in
                group.addTask {
                    try await Task.sleep(for: .seconds(25))
                    throw URLError(.timedOut)
                }
                group.addTask {
                    try await resolvePipeline(
                        song,
                        quality: quality,
                        excluding: attempts,
                        mode: mode,
                        bypassNegativeCache: bypassNegativeCache,
                        isListenTogetherActive: isListenTogetherActive,
                        isEpochCurrent: isEpochCurrent
                    )
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                try Task.checkCancellation()
                guard isEpochCurrent() else { throw ResolverError.staleRequest }
                return first
            }
            if mode == .normal {
                let host = resolved.url.host ?? "unknown"
                Task { @MainActor in
                    LogStore.shared.log("音源解析成功: \(resolved.sourceName) [host=\(host)]", level: .info, category: "Resolver")
                }
            }
            return resolved
        } catch {
            if !(error is CancellationError) && (error as? ResolverError) != .staleRequest && mode == .normal {
                let desc = LogSanitizer.errorSummary(error)
                Task { @MainActor in
                    LogStore.shared.log("音源解析失败: \(song.title) (\(song.platform.displayName)) - \(desc)", level: .warning, category: "Resolver")
                }
            }
            throw error
        }
    }

    private func resolvePipeline(
        _ song: Song,
        quality: String,
        excluding attempts: PlaybackAttempts,
        mode: ResolveMode,
        bypassNegativeCache: Bool,
        isListenTogetherActive: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async throws -> ResolvedAudio {
        let ledger = PlaybackAttemptLedger(attempts, mode: mode)

        if song.platform == .bilibili {
            guard let audio = await native(song, quality, ledger, expectedDuration: song.duration,
                                           skipProbe: true, isEpochCurrent: isEpochCurrent) else {
                try Task.checkCancellation()
                throw URLError(.resourceUnavailable)
            }
            return audio
        }

        if song.platform == .ximalaya {
            if mode == .download {
                throw XimalayaError.downloadDisabled
            }
            let id = "direct:" + song.id
            try Task.checkCancellation()
            guard isEpochCurrent() else { throw ResolverError.staleRequest }
            guard !ledger.containsCandidate(id) else { throw URLError(.resourceUnavailable) }
            let rawAudio = try await direct(song, quality: quality, expectedDuration: song.duration)
            guard let accepted = ledger.accept(rawAudio, id: id) else {
                try Task.checkCancellation()
                throw URLError(.resourceUnavailable)
            }
            return accepted
        }

        // Pin / fixed source lookup (skipped during listen-together or retry attempts).
        if !isListenTogetherActive, attempts.candidates.isEmpty, let pinEntry = sourceStore.readEntry(for: song) {
            if pinEntry.manual && pinEntry.source.kind == .direct {
                if let audio = await native(song, quality, ledger, expectedDuration: song.duration,
                                            skipProbe: false, isEpochCurrent: isEpochCurrent) {
                    return audio
                }
                try Task.checkCancellation()
                guard isEpochCurrent() else { throw ResolverError.staleRequest }
                if ledger.rejectedPreview { throw ResolverError.previewOnly }
                throw URLError(.resourceUnavailable)
            }

            // A direct/import pin inherited via canonical identity belongs to
            // another platform. Look up that platform instead of failing the pin.
            var target = pinEntry.source
            if target.kind != .cross, let platform = target.targetPlatform, platform != song.platform {
                target = PlaybackSource(kind: .cross, platform: platform.sourceCode)
            }
            if var pinnedAudio = await resolvePinnedWithTimeout(
                song,
                source: target,
                quality: quality,
                ledger: ledger,
                mode: mode,
                isManual: pinEntry.manual,
                isEpochCurrent: isEpochCurrent
            ) {
                if mode == .normal && !pinEntry.manual {
                    pinnedAudio.attemptedPin = pinEntry.source
                }
                return pinnedAudio
            }
            try Task.checkCancellation()
            guard isEpochCurrent() else { throw ResolverError.staleRequest }
            if mode == .normal && !pinEntry.manual {
                // Epoch advancement and failure accounting share the player actor.
                await MainActor.run {
                    guard !Task.isCancelled, isEpochCurrent() else { return }
                    sourceStore.recordPinFailure(for: song, failedSource: pinEntry.source)
                }
            }
        }

        // Full race with up to maxPreviewRetryRounds additional rounds if previews were eliminated.
        for round in 0...Self.maxPreviewRetryRounds {
            try Task.checkCancellation()
            guard isEpochCurrent() else { throw ResolverError.staleRequest }
            let exclusionsBefore = ledger.excludedCount
            if let audio = await race(
                song,
                quality: quality,
                ledger: ledger,
                mode: mode,
                bypassNegativeCache: bypassNegativeCache || round > 0 || !attempts.urls.isEmpty,
                isEpochCurrent: isEpochCurrent
            ) {
                return audio
            }
            try Task.checkCancellation()
            guard isEpochCurrent() else { throw ResolverError.staleRequest }
            let addedExclusions = ledger.excludedCount > exclusionsBefore
            guard round < Self.maxPreviewRetryRounds,
                  !ledger.exhausted,
                  ledger.rejectedPreview,
                  addedExclusions else {
                break
            }
        }

        try Task.checkCancellation()
        guard isEpochCurrent() else { throw ResolverError.staleRequest }
        if ledger.rejectedPreview { throw ResolverError.previewOnly }
        throw URLError(.resourceUnavailable)
    }

    // MARK: - Candidate Duration Validation

    private func validateCandidate(
        _ candidate: ResolvedAudio?,
        expectedDuration: TimeInterval?,
        ledger: PlaybackAttemptLedger,
        skipProbe: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        guard let audio = candidate, !Task.isCancelled, isEpochCurrent() else { return nil }
        guard !skipProbe, !audio.url.isFileURL,
              let expected = expectedDuration, expected.isFinite, expected >= 60 else {
            return audio
        }
        let outcome: AudioProbeOutcome
        if let prober {
            outcome = await prober(audio.url, audio.headers)
        } else if ledger.mode == .normal {
            outcome = await AudioDurationProbe.probeForPlayback(url: audio.url, headers: audio.headers)
        } else {
            outcome = await AudioDurationProbe.probe(url: audio.url, headers: audio.headers)
        }
        guard !Task.isCancelled, isEpochCurrent() else { return nil }
        if AudioDurationProbe.shouldEliminate(expected: expected, outcome: outcome) {
            ledger.recordExclusion(audio, isPreview: true)
            if case .duration(let actual) = outcome {
                Task { @MainActor in
                    LogStore.shared.log(
                        "淘汰试听候选: \(audio.sourceName) [actual=\(actual)s / expected=\(expected)s]",
                        level: .info,
                        category: "Resolver"
                    )
                }
            }
            return nil
        }
        if case .duration(let actual) = outcome {
            return audio.withProbedDuration(actual)
        }
        return audio
    }

    // MARK: - Pinned Source Resolution (auto 3.5s / manual 10s)

    private func resolvePinnedWithTimeout(
        _ song: Song,
        source: PlaybackSource,
        quality: String,
        ledger: PlaybackAttemptLedger,
        mode: ResolveMode,
        isManual: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        let timeout = isManual ? Self.manualPinTimeout : Self.pinTimeout
        return await withTaskGroup(of: ResolvedAudio?.self) { group in
            group.addTask {
                await resolvePinnedSource(
                    song,
                    source: source,
                    quality: quality,
                    ledger: ledger,
                    mode: mode,
                    isManual: isManual,
                    isEpochCurrent: isEpochCurrent
                )
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private func resolveCandidateDirectAndScripts(
        candidate: Song,
        expectedDuration: TimeInterval?,
        quality: String,
        scripts: [LxScript],
        scriptLimit: Int,
        cross: Bool,
        sourceOverride: PlaybackSource?,
        ledger: PlaybackAttemptLedger,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        let supportsNative = candidate.platform == .kugou || candidate.platform == .netease
        if !supportsNative {
            guard !scripts.isEmpty else { return nil }
            return await firstSuccess(scripts, limit: scriptLimit) { script in
                await scriptAudio(
                    script, candidate, quality, ledger, cross: cross,
                    expectedDuration: expectedDuration, isEpochCurrent: isEpochCurrent
                )
            }
        }
        if scripts.isEmpty {
            return await native(
                candidate, quality, ledger, expectedDuration: expectedDuration,
                skipProbe: false, sourceOverride: sourceOverride, isEpochCurrent: isEpochCurrent
            )
        }
        return await withTaskGroup(of: ResolvedAudio?.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                await native(
                    candidate, quality, ledger, expectedDuration: expectedDuration,
                    skipProbe: false, sourceOverride: sourceOverride, isEpochCurrent: isEpochCurrent
                )
            }
            group.addTask {
                await firstSuccess(scripts, limit: scriptLimit) { script in
                    await scriptAudio(
                        script, candidate, quality, ledger, cross: cross,
                        expectedDuration: expectedDuration, isEpochCurrent: isEpochCurrent
                    )
                }
            }
            for await result in group {
                if let result { return result }
            }
            return nil
        }
    }

    private func resolvePinnedSource(
        _ song: Song,
        source: PlaybackSource,
        quality: String,
        ledger: PlaybackAttemptLedger,
        mode: ResolveMode,
        isManual: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        let scripts = await engine.scripts.filter(\.enabled)
        let scriptLimit = mode.isCompactPrefetch ? 1 : 4
        let candidateScripts = isManual ? scripts : Array(scripts.prefix(3))

        switch source.kind {
        case .direct:
            guard source.platform.isEmpty || source.platform == song.platform.sourceCode else { return nil }
            return await native(song, quality, ledger, expectedDuration: song.duration,
                                skipProbe: false, isEpochCurrent: isEpochCurrent)

        case .imported:
            guard source.platform.isEmpty || source.platform == song.platform.sourceCode else { return nil }
            return await firstSuccess(scripts, limit: scriptLimit) { script in
                await scriptAudio(script, song, quality, ledger, cross: false,
                                  expectedDuration: song.duration, isEpochCurrent: isEpochCurrent)
            }

        case .cross:
            guard let platform = source.targetPlatform else { return nil }
            if song.platform == platform && source.trackId.isEmpty {
                return await resolveCandidateDirectAndScripts(
                    candidate: song,
                    expectedDuration: song.duration,
                    quality: quality,
                    scripts: scripts,
                    scriptLimit: scriptLimit,
                    cross: false,
                    sourceOverride: nil,
                    ledger: ledger,
                    isEpochCurrent: isEpochCurrent
                )
            }
            let keyword = song.title + " " + song.artist
            let results = (try? await search.search(platform: platform, keyword: keyword, includeCovers: false)) ?? []
            var ranked = Self.rank(song, results)
            if !source.trackId.isEmpty {
                let exactTrack = ranked.filter { $0.preferredTrackKey == source.trackId }
                if !exactTrack.isEmpty {
                    ranked = exactTrack
                } else {
                    ranked = Array(ranked.prefix(1))
                }
            } else {
                ranked = Array(ranked.prefix(isManual ? 3 : 2))
            }
            for candidate in ranked {
                if Task.isCancelled || !isEpochCurrent() { return nil }
                let crossTag = PlaybackSource(kind: .cross, platform: candidate.platform.sourceCode, trackId: candidate.preferredTrackKey)
                if let audio = await resolveCandidateDirectAndScripts(
                    candidate: candidate,
                    expectedDuration: song.duration,
                    quality: quality,
                    scripts: candidateScripts,
                    scriptLimit: scriptLimit,
                    cross: true,
                    sourceOverride: crossTag,
                    ledger: ledger,
                    isEpochCurrent: isEpochCurrent
                ) {
                    return audio
                }
            }
            return nil

        case .gd:
            return nil
        }
    }

    // MARK: - Lanes & Full Race

    private func native(
        _ song: Song,
        _ quality: String,
        _ ledger: PlaybackAttemptLedger,
        expectedDuration: TimeInterval?,
        skipProbe: Bool,
        sourceOverride: PlaybackSource? = nil,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        let id = "direct:" + song.id
        guard !Task.isCancelled, isEpochCurrent(), !ledger.containsCandidate(id) else { return nil }
        let rawAudio = try? await direct(song, quality: quality, expectedDuration: expectedDuration) {
            ledger.markPreviewRejected()
        }
        guard let accepted = ledger.accept(rawAudio, id: id) else { return nil }
        let tagged = sourceOverride != nil ? accepted.withSource(sourceOverride) : accepted
        return await validateCandidate(
            tagged,
            expectedDuration: expectedDuration,
            ledger: ledger,
            skipProbe: skipProbe,
            isEpochCurrent: isEpochCurrent
        )
    }

    static func formatScriptSourceName(scriptName: String, platform: Platform) -> String {
        let base = scriptName.trimmingCharacters(in: .whitespacesAndNewlines)
        let platformName = platform.displayName
        if base.isEmpty { return platformName }
        if base.localizedCaseInsensitiveContains(platformName) { return base }
        return "\(base) · \(platformName)"
    }

    private func scriptAudio(
        _ script: LxScript,
        _ song: Song,
        _ quality: String,
        _ ledger: PlaybackAttemptLedger,
        cross: Bool,
        expectedDuration: TimeInterval?,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        let id = script.id.uuidString + ":" + song.id
        guard !Task.isCancelled, isEpochCurrent(), !ledger.containsCandidate(id) else { return nil }
        let audio = await ScriptSlots.shared.run(script, song, quality, cross: cross)
        guard let accepted = ledger.accept(audio, id: id) else { return nil }
        let source = cross
            ? PlaybackSource(kind: .cross, platform: song.platform.sourceCode, trackId: song.preferredTrackKey)
            : PlaybackSource(kind: .imported, platform: song.platform.sourceCode)
        let displayName = Self.formatScriptSourceName(scriptName: script.name, platform: song.platform)
        return await validateCandidate(
            accepted.withSourceName(displayName).withSource(source),
            expectedDuration: expectedDuration,
            ledger: ledger,
            skipProbe: false,
            isEpochCurrent: isEpochCurrent
        )
    }

    private func crossPlatform(
        _ song: Song,
        _ quality: String,
        _ scripts: [LxScript],
        _ ledger: PlaybackAttemptLedger,
        mode: ResolveMode,
        bypassNegativeCache: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> (PlaybackPriority, ResolvedAudio)? {
        let useNegativeCache = mode == .normal && !bypassNegativeCache && ledger.snapshot.urls.isEmpty
        let scope = quality + "|" + scripts.map { $0.id.uuidString }.sorted().joined(separator: ",")
        if useNegativeCache && negativeCache.isNegativeCached(for: song, scope: scope) {
            return nil
        }

        let order: [Platform] = [.kugou, .kuwo, .netease, .migu]
        let activePlatforms = order.filter { $0 != song.platform && ($0 == .kugou || !scripts.isEmpty) }
        guard !activePlatforms.isEmpty else { return nil }

        let (matches, anySearchFailed) = await withTaskGroup(of: (Platform, [Match], Bool).self) { group in
            for platform in activePlatforms {
                group.addTask {
                    do {
                        let results = try await search.search(
                            platform: platform,
                            keyword: song.title + " " + song.artist,
                            includeCovers: false
                        )
                        return (platform, Self.ranked(song, results), false)
                    } catch {
                        return (platform, [], !(error is CancellationError))
                    }
                }
            }
            var found = [Platform: [Match]]()
            var failedAny = false
            for await (platform, list, failed) in group {
                found[platform] = list
                if failed { failedAny = true }
            }
            let interleaved = (0..<3).flatMap { index in
                order.compactMap { platform -> Match? in
                    guard let list = found[platform], index < list.count else { return nil }
                    return list[index]
                }
            }
            return (interleaved, failedAny)
        }

        guard !Task.isCancelled, isEpochCurrent() else { return nil }

        if matches.isEmpty {
            if useNegativeCache {
                negativeCache.record(for: song, reason: anySearchFailed ? .allFailed : .noCandidates, scope: scope)
            }
            return nil
        }

        let matchLimit = mode.isCompactPrefetch ? 1 : 4
        let scriptLimit = mode.isCompactPrefetch ? 1 : 4
        let expected = song.duration

        let winner = await firstSuccess(matches, limit: matchLimit) { match -> (PlaybackPriority, ResolvedAudio)? in
            let candidate = match.song
            let priority: PlaybackPriority = match.exact ? .exact : .alternate
            let crossTag = PlaybackSource(kind: .cross, platform: candidate.platform.sourceCode, trackId: candidate.preferredTrackKey)
            if candidate.platform == .kugou {
                let directAudio = await withTaskGroup(of: ResolvedAudio?.self) { group in
                    defer { group.cancelAll() }
                    group.addTask {
                        await native(candidate, quality, ledger, expectedDuration: expected,
                                     skipProbe: false, sourceOverride: crossTag, isEpochCurrent: isEpochCurrent)
                    }
                    group.addTask {
                        try? await Task.sleep(for: .seconds(10))
                        return nil
                    }
                    return await group.next() ?? nil
                }
                if let directAudio { return (priority, directAudio) }
            }
            guard !scripts.isEmpty else { return nil }
            guard let audio = await firstSuccess(scripts, limit: scriptLimit, resolve: {
                await scriptAudio($0, candidate, quality, ledger, cross: true,
                                  expectedDuration: expected, isEpochCurrent: isEpochCurrent)
            }) else { return nil }
            return (priority, audio)
        }

        if let winner {
            return winner
        }

        // Only write negative cache when resolution truly finished without cancellation/timeout.
        if useNegativeCache && !ledger.rejectedPreview && !Task.isCancelled && isEpochCurrent() {
            negativeCache.record(for: song, reason: .allFailed, scope: scope)
        }
        return nil
    }

    private func race(
        _ song: Song,
        quality: String,
        ledger: PlaybackAttemptLedger,
        mode: ResolveMode,
        bypassNegativeCache: Bool,
        isEpochCurrent: @escaping @Sendable () -> Bool
    ) async -> ResolvedAudio? {
        let scripts = await engine.scripts.filter(\.enabled)
        let expected = song.duration
        let importLimit = mode.isCompactPrefetch ? 1 : 3

        var lanes: [PlaybackRaceLane] = []

        if song.platform == .netease || song.platform == .kugou {
            lanes.append(PlaybackRaceLane(name: "direct", maxPriority: .direct) {
                guard let audio = await native(song, quality, ledger, expectedDuration: expected,
                                               skipProbe: false, isEpochCurrent: isEpochCurrent) else {
                    return nil
                }
                return (.direct, audio)
            })
        }

        let importedPriority: PlaybackPriority = song.platform == .netease ? .alternate : .exact
        if !scripts.isEmpty {
            lanes.append(PlaybackRaceLane(name: "import", maxPriority: importedPriority) {
                guard let audio = await firstSuccess(scripts, limit: importLimit, resolve: {
                    await scriptAudio($0, song, quality, ledger, cross: false,
                                      expectedDuration: expected, isEpochCurrent: isEpochCurrent)
                }) else {
                    return nil
                }
                return (importedPriority, audio)
            })
        }

        lanes.append(PlaybackRaceLane(name: "cross", maxPriority: .exact) {
            await crossPlatform(
                song,
                quality,
                scripts,
                ledger,
                mode: mode,
                bypassNegativeCache: bypassNegativeCache,
                isEpochCurrent: isEpochCurrent
            )
        })

        // 快速预取跳过 GD 兜底；完整竞速预取重试（prefetchFull）与起播一致，启用 GD 兜底。
        let gdFallback: (@Sendable () async -> ResolvedAudio?)?
        if mode.allowsGdFallback && GdMusic.isEnabled {
            gdFallback = {
                await gd.resolve(song, excluding: ledger.snapshot) { candidate in
                    await validateCandidate(
                        candidate,
                        expectedDuration: expected,
                        ledger: ledger,
                        skipProbe: false,
                        isEpochCurrent: isEpochCurrent
                    )
                }
            }
        } else {
            gdFallback = nil
        }

        return await PlaybackRaceEngine.run(
            lanes: lanes,
            config: .init(),
            gdFallback: gdFallback,
            isEpochCurrent: isEpochCurrent
        )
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

    private func direct(
        _ song: Song,
        quality: String = "320k",
        expectedDuration: TimeInterval? = nil,
        onPreviewRejected: () -> Void = {}
    ) async throws -> ResolvedAudio? {
        let id = encoded(song.platformId)
        let targetQuality = AudioQuality.from(raw: quality)
        let expected = expectedDuration ?? song.duration
        let directSource: PlaybackSource? = song.platform == .bilibili
            ? nil
            : PlaybackSource(kind: .direct, platform: song.platform.sourceCode)

        func result(_ value: String, seconds: Double = 0) -> ResolvedAudio? {
            if isPreviewDuration(expected: expected, actual: seconds > 0 ? seconds : nil) {
                onPreviewRejected()
                return nil
            }
            guard let url = playableURL(value) else { return nil }
            return ResolvedAudio(
                url: url,
                sourceName: song.platform.displayName,
                playbackSource: directSource
            )
        }
        switch song.platform {
        case .netease:
            // TODO: support Android's authenticated EAPI v1 session. Phase 1 uses the public player endpoint.
            let br = targetQuality.neteaseBitrate
            let root = try await search.get("https://music.163.com/api/song/enhance/player/url?ids=%5B\(id)%5D&br=\(br)",
                                            headers: ["Referer":"https://music.163.com/"], timeout: 5)
            guard let item = root.rows("data").first, item.string("code") == "200" else { return nil }
            let hasTrialInfo = item["freeTrialInfo"] != nil && !(item["freeTrialInfo"] is NSNull)
            let isTrialFlag = ["1", "true"].contains(item.string("isTrial").lowercased())
            if hasTrialInfo || isTrialFlag {
                onPreviewRejected()
                return nil
            }
            return result(item.string("url"), seconds: (Double(item.string("time")) ?? 0)/1000)
        case .bilibili:
            let part = try await search.biliVideoPart(song)
            var params = ["cid": String(part.cid), "fnval": "16", "qn": "80", "fourk": "1"]
            if let bv = part.bvid ?? song.biliBV { params["bvid"] = bv }
            else { params["avid"] = String(part.aid) }
            let data = try await search.bili("player/wbi/playurl", params: params)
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
                      ["","0"].contains(root.string("error_code")) else { continue }
                if root.string("is_free_part") == "1" {
                    onPreviewRejected()
                    continue
                }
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
                                         backupURLs: Array(playable.dropFirst()),
                                         playbackSource: directSource)
                }
            }
            return nil
        case .ximalaya:
            let cookie = await MainActor.run {
                PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
            }
            let client = XimalayaClient(session: search.session)
            let audio = try await client.directURL(trackId: song.platformId, cookie: cookie)
            return ResolvedAudio(
                url: audio.url,
                sourceName: song.platform.displayName,
                headers: XimalayaClient.playbackHeaders(for: [audio.url] + audio.backupURLs, cookie: cookie),
                backupURLs: audio.backupURLs,
                playbackSource: directSource
            )
        case .kuwo, .migu, .qq:
            return nil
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
