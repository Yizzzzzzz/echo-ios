import Foundation

// MARK: - Trigger, Pass, Skip, Network Policy & Hit Types

enum PrefetchNetworkPolicy {
    @TaskLocal static var allowsCellularAccess: Bool = true

    static let wifiOnlySession: URLSession = {
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = false
        return URLSession(configuration: config)
    }()
}

enum PrefetchTriggerReason: String, Equatable, Sendable {
    case currentPlaybackStarted = "current_started"
    case playlistChanged = "playlist_changed"
    case playModeChanged = "play_mode_changed"
    case queueChanged = "queue_changed"
    case manualTrackSwitch = "manual_track_switch"
    case trackAdvanced = "track_advanced"
    case networkChanged = "network_changed"
    case settingChanged = "setting_changed"
    case sessionModeChanged = "session_mode_changed"
}

enum PrefetchResolvePass: String, Equatable, Sendable {
    case compact = "compact"
    case fullRaceRetry = "full_race"
}

enum PrefetchSkipReason: String, Equatable, Sendable {
    case settingDisabled = "setting_disabled"
    case notPlaying = "not_playing"
    case wifiOnlyBlocked = "wifi_only_cellular"
    case offline = "offline"
    case listenTogetherActive = "listen_together"
    case dlnaCastingActive = "dlna_casting"
    case noNextSong = "no_next_song"
    case repeatOneOrSameSong = "repeat_one_or_self"
    case ximalayaExcluded = "ximalaya_excluded"
    case alreadyDownloaded = "already_downloaded"
    case localMusic = "local_music"
}

enum PrefetchSwitchHitType: Equatable, Sendable {
    case fullCache
    case directURL(sourceName: String, layer: String, ageSeconds: Int, host: String)
    case miss(reason: String)

    var label: String {
        switch self {
        case .fullCache:
            return "完整缓存"
        case .directURL:
            return "直链"
        case .miss:
            return "未命中"
        }
    }
}

enum PrefetchDownloadOutcome: Equatable, Sendable {
    case alreadyCached
    case cached
    case partialReusable(writtenBytes: Int64, expectedLength: Int64)
    case partialDiscarded(reason: String)
    case cancelled
    case rejectedPreview
    case failed(reason: String)

    var shouldInvalidateDirectURL: Bool {
        switch self {
        case .rejectedPreview:
            return true
        case .failed(let reason):
            if reason.hasPrefix("HTTP 4") || reason.hasPrefix("HTTP 5") {
                return true
            }
            let hardReasons: Set<String> = [
                "error_payload",
                "unsafe_http_response",
                "invalid_response",
                "unplayable_audio"
            ]
            return hardReasons.contains(reason)
        case .partialDiscarded(let reason):
            return reason == "error_payload" || reason == "unsafe_http_response"
        case .alreadyCached, .cached, .partialReusable, .cancelled:
            return false
        }
    }

    var shouldTriggerFullRaceRetry: Bool {
        switch self {
        case .rejectedPreview:
            return true
        case .failed(let reason):
            let nonRetryable: Set<String> = [
                "caching_not_allowed",
                "non_cacheable_url",
                "already_in_flight",
                "part_writer_busy",
                "create_dir_failed",
                "file_open_failed",
                "file_create_failed",
                "file_seek_failed",
                "write_failed",
                "stage_move_failed",
                "store_file_failed",
                "wifi_only_blocked",
                "offline",
                "cancelled"
            ]
            return !nonRetryable.contains(reason)
        case .partialDiscarded(let reason):
            return reason == "error_payload" || reason == "unsafe_http_response"
        case .alreadyCached, .cached, .partialReusable, .cancelled:
            return false
        }
    }

    var failureSummary: String {
        switch self {
        case .rejectedPreview:
            return "preview_only"
        case .failed(let reason):
            return reason
        case .partialDiscarded(let reason):
            return reason
        case .cancelled:
            return "cancelled"
        case .alreadyCached:
            return "already_cached"
        case .cached:
            return "cached"
        case .partialReusable(let written, let expected):
            return "partial_\(written)/\(expected)"
        }
    }
}

// MARK: - Gate & Exclusion Rules

struct PrefetchGateInput: Equatable, Sendable {
    let prefetchEnabled: Bool
    let wantsPlayback: Bool
    let wifiOnly: Bool
    let isOnWifi: Bool
    let isCellularOnly: Bool
    let isConnected: Bool
    let isListenTogether: Bool
    let isDlnaCasting: Bool
    let playMode: PlayMode
    let currentSongId: String?
    let nextSong: Song?
    let isNextSongDownloaded: Bool
    let isNextSongLocal: Bool

    init(
        prefetchEnabled: Bool,
        wantsPlayback: Bool = true,
        wifiOnly: Bool,
        isOnWifi: Bool,
        isCellularOnly: Bool,
        isConnected: Bool,
        isListenTogether: Bool,
        isDlnaCasting: Bool,
        playMode: PlayMode,
        currentSongId: String?,
        nextSong: Song?,
        isNextSongDownloaded: Bool,
        isNextSongLocal: Bool
    ) {
        self.prefetchEnabled = prefetchEnabled
        self.wantsPlayback = wantsPlayback
        self.wifiOnly = wifiOnly
        self.isOnWifi = isOnWifi
        self.isCellularOnly = isCellularOnly
        self.isConnected = isConnected
        self.isListenTogether = isListenTogether
        self.isDlnaCasting = isDlnaCasting
        self.playMode = playMode
        self.currentSongId = currentSongId
        self.nextSong = nextSong
        self.isNextSongDownloaded = isNextSongDownloaded
        self.isNextSongLocal = isNextSongLocal
    }
}

enum PrefetchGateDecision: Equatable, Sendable {
    case allow(Song)
    case skip(PrefetchSkipReason)
}

enum PrefetchGate {
    static func evaluate(_ input: PrefetchGateInput) -> PrefetchGateDecision {
        if !input.prefetchEnabled {
            return .skip(.settingDisabled)
        }
        if !input.wantsPlayback {
            return .skip(.notPlaying)
        }
        if !input.isConnected {
            return .skip(.offline)
        }
        if input.wifiOnly && (!input.isOnWifi || input.isCellularOnly) {
            return .skip(.wifiOnlyBlocked)
        }
        if input.isListenTogether {
            return .skip(.listenTogetherActive)
        }
        if input.isDlnaCasting {
            return .skip(.dlnaCastingActive)
        }
        if input.playMode == .repeatOne {
            return .skip(.repeatOneOrSameSong)
        }
        guard let nextSong = input.nextSong else {
            return .skip(.noNextSong)
        }
        if let currentId = input.currentSongId, nextSong.id == currentId {
            return .skip(.repeatOneOrSameSong)
        }
        if nextSong.platform == .ximalaya {
            return .skip(.ximalayaExcluded)
        }
        if input.isNextSongDownloaded {
            return .skip(.alreadyDownloaded)
        }
        if input.isNextSongLocal || nextSong.raw["localFile"] != nil {
            return .skip(.localMusic)
        }
        return .allow(nextSong)
    }
}

// MARK: - Next Track Alignment Planner (keeps shuffle prefetch & advance aligned)

struct NextTrackAlignmentPlanner: Sendable {
    private(set) var plannedShuffleNextSongID: String?

    mutating func invalidateShufflePlan() {
        plannedShuffleNextSongID = nil
    }

    mutating func pinShuffleNext(songId: String) {
        plannedShuffleNextSongID = songId
    }

    mutating func nextIndexForPrefetch(
        in queue: [Song],
        current: Int,
        mode: PlayMode,
        excluding excluded: Set<String>,
        pickRandom: ([Int]) -> Int? = { $0.randomElement() }
    ) -> Int? {
        guard queue.indices.contains(current) else {
            plannedShuffleNextSongID = nil
            return nil
        }
        let currentId = queue[current].id
        switch mode {
        case .repeatOne:
            plannedShuffleNextSongID = nil
            return nil
        case .sequence:
            plannedShuffleNextSongID = nil
            guard let nextIdx = nextPlayableIndex(queue: queue, after: current, excluding: excluded),
                  queue.indices.contains(nextIdx),
                  queue[nextIdx].id != currentId else {
                return nil
            }
            return nextIdx
        case .shuffle:
            if let plannedId = plannedShuffleNextSongID,
               plannedId != currentId,
               !excluded.contains(plannedId),
               let idx = queue.firstIndex(where: { $0.id == plannedId }) {
                return idx
            }
            let candidates = queue.indices.filter { idx in
                let candidateId = queue[idx].id
                return candidateId != currentId && !excluded.contains(candidateId)
            }
            guard let chosen = pickRandom(candidates), queue.indices.contains(chosen) else {
                plannedShuffleNextSongID = nil
                return nil
            }
            plannedShuffleNextSongID = queue[chosen].id
            return chosen
        }
    }

    mutating func consumeNextIndexForAdvance(
        in queue: [Song],
        current: Int,
        mode: PlayMode,
        excluding excluded: Set<String>,
        pickRandom: ([Int]) -> Int? = { $0.randomElement() }
    ) -> Int? {
        guard queue.indices.contains(current) else {
            plannedShuffleNextSongID = nil
            return nil
        }
        let currentId = queue[current].id
        switch mode {
        case .shuffle:
            if let plannedId = plannedShuffleNextSongID {
                plannedShuffleNextSongID = nil
                if plannedId != currentId,
                   !excluded.contains(plannedId),
                   let idx = queue.firstIndex(where: { $0.id == plannedId }) {
                    return idx
                }
            }
            let candidates = queue.indices.filter { idx in
                let candidateId = queue[idx].id
                return candidateId != currentId && !excluded.contains(candidateId)
            }
            return pickRandom(candidates)
        case .sequence, .repeatOne:
            plannedShuffleNextSongID = nil
            return playbackSuccessor(in: queue, current: current, mode: mode, excluding: excluded)
        }
    }
}

// MARK: - Target Realignment Tracker

struct PrefetchTargetSignature: Equatable, Sendable {
    let songId: String
    let songTitle: String
    let quality: String
    let fixedSource: FixedAudioSource
}

enum PrefetchRealignmentAction: Equatable, Sendable {
    case noop
    case keepCurrent
    case cancelOnly(previousSongId: String, previousTitle: String)
    case start(generation: UInt64, cancellingPreviousSongId: String?, cancellingPreviousTitle: String?)
}

struct PrefetchTargetTracker: Sendable {
    private enum State: Equatable, Sendable {
        case idle
        case active
        case completed
        case failed
    }

    private(set) var currentTarget: PrefetchTargetSignature?
    private(set) var generation: UInt64 = 0
    private var state: State = .idle

    var hasActiveTask: Bool {
        state == .active && currentTarget != nil
    }

    mutating func realign(
        to target: PrefetchTargetSignature?,
        reason: PrefetchTriggerReason
    ) -> PrefetchRealignmentAction {
        guard let target else {
            guard let prev = currentTarget else {
                state = .idle
                return .noop
            }
            let wasActive = (state == .active)
            generation &+= 1
            currentTarget = nil
            state = .idle
            return wasActive
                ? .cancelOnly(previousSongId: prev.songId, previousTitle: prev.songTitle)
                : .noop
        }

        if currentTarget == target {
            switch state {
            case .active, .completed:
                return .keepCurrent
            case .failed:
                // 仅在网络恢复/开关变化时对同一目标重新尝试，避免无关队列编辑触发重复失败重试。
                if reason != .networkChanged && reason != .settingChanged {
                    return .keepCurrent
                }
            case .idle:
                break
            }
        }

        let prevActiveId = state == .active ? currentTarget?.songId : nil
        let prevActiveTitle = state == .active ? currentTarget?.songTitle : nil
        generation &+= 1
        currentTarget = target
        state = .active
        return .start(
            generation: generation,
            cancellingPreviousSongId: prevActiveId,
            cancellingPreviousTitle: prevActiveTitle
        )
    }

    mutating func markFinished(generation finishedGen: UInt64, succeeded: Bool) {
        guard finishedGen == generation, currentTarget != nil else { return }
        state = succeeded ? .completed : .failed
    }

    @discardableResult
    mutating func cancelAll() -> (songId: String, title: String)? {
        let prev = state == .active ? currentTarget : nil
        generation &+= 1
        currentTarget = nil
        state = .idle
        return prev.map { ($0.songId, $0.songTitle) }
    }
}

// MARK: - Bounded Two-Pass Prefetch Resolve Policy (Compact -> Full Race Once)

enum PrefetchResolveOutcome: Sendable {
    case success(ResolvedAudio, pass: PrefetchResolvePass)
    case cancelled
    case failed(failedLayer: String, errorSummary: String)
}

enum PrefetchExecutionOutcome: Sendable {
    case completed(audio: ResolvedAudio, pass: PrefetchResolvePass, outcome: PrefetchDownloadOutcome)
    case cancelled
    case failed(failedLayer: String, errorSummary: String)
}

enum PrefetchRetryRunner {
    static let maxFullRaceRetries = 1

    static func resolve(
        compactResolve: @Sendable () async throws -> ResolvedAudio,
        fullRaceResolve: @Sendable () async throws -> ResolvedAudio,
        isCurrent: @Sendable () -> Bool = { true },
        onCompactFailed: (@Sendable (Error) async -> Void)? = nil
    ) async -> PrefetchResolveOutcome {
        guard !Task.isCancelled, isCurrent() else { return .cancelled }

        do {
            let audio = try await compactResolve()
            guard !Task.isCancelled, isCurrent() else { return .cancelled }
            return .success(audio, pass: .compact)
        } catch {
            if isCancellationOrStale(error) || Task.isCancelled || !isCurrent() {
                return .cancelled
            }
            if let onCompactFailed {
                await onCompactFailed(error)
            }
        }

        // 仅用与起播一致的完整竞速重试一次，绝不无限重试。
        var lastError: Error = URLError(.resourceUnavailable)
        for _ in 0..<maxFullRaceRetries {
            guard !Task.isCancelled, isCurrent() else { return .cancelled }
            do {
                let audio = try await fullRaceResolve()
                guard !Task.isCancelled, isCurrent() else { return .cancelled }
                return .success(audio, pass: .fullRaceRetry)
            } catch {
                if isCancellationOrStale(error) || Task.isCancelled || !isCurrent() {
                    return .cancelled
                }
                lastError = error
            }
        }

        return .failed(failedLayer: "full_race", errorSummary: summarizeError(lastError))
    }

    /// 覆盖完整「解析 → 下载 → 验证」生命周期的有界两阶段预取：
    /// 快速阶段解析失败、下载遇到资源失效/错误响应、或验证判定试听片段时，排除失败 URL/候选后执行一次完整竞速重试。
    static func execute(
        compactResolve: @Sendable () async throws -> ResolvedAudio,
        fullRaceResolve: @Sendable (_ excluding: PlaybackAttempts) async throws -> ResolvedAudio,
        downloadAndValidate: @Sendable (_ audio: ResolvedAudio, _ pass: PrefetchResolvePass) async -> PrefetchDownloadOutcome,
        isCurrent: @Sendable () async -> Bool = { true },
        scriptCount: Int = 0,
        onCompactFailed: (@Sendable (_ failedLayer: String, _ errorSummary: String) async -> Void)? = nil
    ) async -> PrefetchExecutionOutcome {
        guard !Task.isCancelled, await isCurrent() else { return .cancelled }

        var excludedAttempts = PlaybackAttempts(scriptCount: scriptCount)
        do {
            let compactAudio = try await compactResolve()
            guard !Task.isCancelled, await isCurrent() else { return .cancelled }

            let outcome = await downloadAndValidate(compactAudio, .compact)
            if outcome == .cancelled || Task.isCancelled {
                return .cancelled
            }
            let stillCurrentAfterDownload = await isCurrent()
            if !stillCurrentAfterDownload {
                return .cancelled
            }
            if !outcome.shouldTriggerFullRaceRetry {
                return .completed(audio: compactAudio, pass: .compact, outcome: outcome)
            }
            if outcome == .rejectedPreview {
                excludedAttempts.record(compactAudio)
            } else {
                excludedAttempts.recordURLOnly(compactAudio.url)
            }
            if let onCompactFailed {
                await onCompactFailed("compact_download", outcome.failureSummary)
            }
        } catch {
            if isCancellationOrStale(error) || Task.isCancelled {
                return .cancelled
            }
            let stillCurrentAfterCompactError = await isCurrent()
            if !stillCurrentAfterCompactError {
                return .cancelled
            }
            if let onCompactFailed {
                await onCompactFailed("compact", summarizeError(error))
            }
        }

        var lastError: Error = URLError(.resourceUnavailable)
        for _ in 0..<maxFullRaceRetries {
            guard !Task.isCancelled, await isCurrent() else { return .cancelled }
            do {
                let fullAudio = try await fullRaceResolve(excludedAttempts)
                guard !Task.isCancelled, await isCurrent() else { return .cancelled }
                let outcome = await downloadAndValidate(fullAudio, .fullRaceRetry)
                if outcome == .cancelled || Task.isCancelled {
                    return .cancelled
                }
                let stillCurrentAfterRetryDownload = await isCurrent()
                if !stillCurrentAfterRetryDownload {
                    return .cancelled
                }
                return .completed(audio: fullAudio, pass: .fullRaceRetry, outcome: outcome)
            } catch {
                if isCancellationOrStale(error) || Task.isCancelled {
                    return .cancelled
                }
                let stillCurrentAfterRetryError = await isCurrent()
                if !stillCurrentAfterRetryError {
                    return .cancelled
                }
                lastError = error
            }
        }

        return .failed(failedLayer: "full_race", errorSummary: summarizeError(lastError))
    }

    static func isCancellationOrStale(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let resolverError = error as? ResolverError, resolverError == .staleRequest {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        return false
    }

    static func summarizeError(_ error: Error) -> String {
        if let resolverError = error as? ResolverError {
            switch resolverError {
            case .previewOnly: return "preview_only"
            case .staleRequest: return "stale_request"
            }
        }
        if let urlError = error as? URLError {
            return "URLError(\(urlError.code.rawValue))"
        }
        let nsError = error as NSError
        return "\(nsError.domain)(\(nsError.code))"
    }
}

// MARK: - Prefetched Direct URL Store (Retains URL + Headers + Source + ResolvedAt)

struct PrefetchedAudioRecord: Sendable {
    let songId: String
    let cacheKey: String
    let quality: String
    let fixedSource: FixedAudioSource
    let audio: ResolvedAudio
    let resolvedAt: Date
    let resolvedPass: PrefetchResolvePass
    let resolvedLayer: String
    let taskID: UUID
    let generation: UInt64
    let storeEpoch: UInt64

    init(
        songId: String,
        cacheKey: String,
        quality: String,
        fixedSource: FixedAudioSource,
        audio: ResolvedAudio,
        resolvedAt: Date,
        resolvedPass: PrefetchResolvePass,
        resolvedLayer: String,
        taskID: UUID = UUID(),
        generation: UInt64 = 0,
        storeEpoch: UInt64 = 0
    ) {
        self.songId = songId
        self.cacheKey = cacheKey
        self.quality = quality
        self.fixedSource = fixedSource
        self.audio = audio
        self.resolvedAt = resolvedAt
        self.resolvedPass = resolvedPass
        self.resolvedLayer = resolvedLayer
        self.taskID = taskID
        self.generation = generation
        self.storeEpoch = storeEpoch
    }
}

enum PrefetchedAudioLookup: Sendable {
    case hit(PrefetchedAudioRecord, ageSeconds: TimeInterval)
    case expired(PrefetchedAudioRecord, ageSeconds: TimeInterval)
    case qualityChanged(PrefetchedAudioRecord)
    case sourceChanged(PrefetchedAudioRecord)
    case miss
}

actor PrefetchedAudioStore {
    static let shared = PrefetchedAudioStore(
        onEvict: { evicted in
            await CacheStore.shared.discardPartialAudio(for: evicted.cacheKey, remoteURL: evicted.audio.url)
        }
    )
    static let defaultDirectURLTTL: TimeInterval = 10 * 60
    static let maxRecords = 16

    private let ttl: TimeInterval
    private let maxCount: Int
    private let onEvict: (@Sendable (PrefetchedAudioRecord) async -> Void)?
    private var recordsBySongId: [String: PrefetchedAudioRecord] = [:]
    private var epoch: UInt64 = 0
    private var minValidGeneration: UInt64 = 0

    init(
        ttl: TimeInterval = PrefetchedAudioStore.defaultDirectURLTTL,
        maxCount: Int = PrefetchedAudioStore.maxRecords,
        onEvict: (@Sendable (PrefetchedAudioRecord) async -> Void)? = nil
    ) {
        self.ttl = max(1, ttl)
        self.maxCount = max(1, maxCount)
        self.onEvict = onEvict
    }

    func currentEpoch() -> UInt64 {
        epoch
    }

    /// 单调推进有效代次，确保取消或切换目标后旧预取任务无法回写直链。
    func markGenerationActive(_ generation: UInt64) {
        if generation > minValidGeneration {
            minValidGeneration = generation
        }
    }

    @discardableResult
    func store(
        _ record: PrefetchedAudioRecord,
        expectedEpoch: UInt64? = nil,
        requireLatestGeneration: Bool = false
    ) -> Bool {
        if let expectedEpoch, expectedEpoch != epoch {
            return false
        }
        if requireLatestGeneration {
            if record.generation < minValidGeneration {
                return false
            }
            if let existing = recordsBySongId[record.songId], existing.generation > record.generation {
                return false
            }
        }
        let replaced = recordsBySongId.updateValue(record, forKey: record.songId)
        var evicted = pruneIfNeeded()
        if let replaced, replaced.audio.url != record.audio.url {
            evicted.append(replaced)
        }
        if let onEvict, !evicted.isEmpty {
            for item in evicted {
                Task { await onEvict(item) }
            }
        }
        return true
    }

    func peek(for songId: String) -> PrefetchedAudioRecord? {
        recordsBySongId[songId]
    }

    func count() -> Int {
        recordsBySongId.count
    }

    func consume(
        for song: Song,
        quality: String,
        fixedSource: FixedAudioSource,
        now: Date = Date()
    ) -> PrefetchedAudioLookup {
        let matchedKey: String?
        if recordsBySongId[song.id] != nil {
            matchedKey = song.id
        } else if fixedSource == .auto, song.platform != .bilibili, song.platform != .ximalaya {
            let unifiedKey = AudioCacheKey.identityKey(for: song)
            matchedKey = recordsBySongId.first(where: { $0.value.cacheKey == unifiedKey })?.key
        } else {
            matchedKey = nil
        }

        guard let key = matchedKey, let record = recordsBySongId.removeValue(forKey: key) else {
            return .miss
        }

        let age = now.timeIntervalSince(record.resolvedAt)
        if !age.isFinite || age < 0 || age >= ttl {
            return .expired(record, ageSeconds: age)
        }
        if record.fixedSource != fixedSource {
            return .sourceChanged(record)
        }
        if record.quality != quality {
            return .qualityChanged(record)
        }
        return .hit(record, ageSeconds: age)
    }

    func invalidate(songId: String) {
        recordsBySongId.removeValue(forKey: songId)
    }

    /// 仅当存储记录属于同一预取任务时才删除，避免旧任务取消/失败误删新任务刚写入的记录。
    @discardableResult
    func invalidate(taskID: UUID, songId: String) -> Bool {
        guard let existing = recordsBySongId[songId], existing.taskID == taskID else {
            return false
        }
        recordsBySongId.removeValue(forKey: songId)
        return true
    }

    func invalidate(for song: Song) {
        recordsBySongId.removeValue(forKey: song.id)
        let unifiedKey = AudioCacheKey.identityKey(for: song)
        let matchingKeys = recordsBySongId.compactMap { entry in
            entry.value.cacheKey == unifiedKey ? entry.key : nil
        }
        for key in matchingKeys {
            recordsBySongId.removeValue(forKey: key)
        }
    }

    func clearAll() {
        epoch &+= 1
        recordsBySongId.removeAll()
    }

    private func pruneIfNeeded() -> [PrefetchedAudioRecord] {
        guard recordsBySongId.count > maxCount else { return [] }
        let sorted = recordsBySongId.sorted { $0.value.resolvedAt < $1.value.resolvedAt }
        let overflow = recordsBySongId.count - maxCount
        var evicted: [PrefetchedAudioRecord] = []
        for item in sorted.prefix(overflow) {
            if let removed = recordsBySongId.removeValue(forKey: item.key) {
                evicted.append(removed)
            }
        }
        return evicted
    }
}

// MARK: - Safe Partial Audio Resume Validation

struct VerifiedPartialAudio: Equatable, Sendable {
    let partURL: URL
    let remoteURL: URL
    let cacheKey: String
    let writtenBytes: Int64
    let expectedLength: Int64
    let eTag: String?
    let lastModified: String?
    let mimeType: String?
    let acceptsByteRanges: Bool
    let contentEncoding: String?
    let createdAt: Date

    init(
        partURL: URL,
        remoteURL: URL,
        cacheKey: String,
        writtenBytes: Int64,
        expectedLength: Int64,
        eTag: String?,
        lastModified: String?,
        mimeType: String?,
        acceptsByteRanges: Bool,
        contentEncoding: String? = nil,
        createdAt: Date = Date()
    ) {
        self.partURL = partURL
        self.remoteURL = remoteURL
        self.cacheKey = cacheKey
        self.writtenBytes = writtenBytes
        self.expectedLength = expectedLength
        self.eTag = eTag
        self.lastModified = lastModified
        self.mimeType = mimeType
        self.acceptsByteRanges = acceptsByteRanges
        self.contentEncoding = contentEncoding
        self.createdAt = createdAt
    }

    var strongETag: String? {
        PartialAudioResumePolicy.strongETag(from: eTag)
    }

    var normalizedLastModified: String? {
        PartialAudioResumePolicy.normalizedValidator(from: lastModified)
    }

    var ifRangeValue: String? {
        strongETag ?? normalizedLastModified
    }

    var hasTrustedValidator: Bool {
        ifRangeValue != nil
    }

    func withPartURL(_ newPartURL: URL) -> VerifiedPartialAudio {
        VerifiedPartialAudio(
            partURL: newPartURL,
            remoteURL: remoteURL,
            cacheKey: cacheKey,
            writtenBytes: writtenBytes,
            expectedLength: expectedLength,
            eTag: eTag,
            lastModified: lastModified,
            mimeType: mimeType,
            acceptsByteRanges: acceptsByteRanges,
            contentEncoding: contentEncoding,
            createdAt: createdAt
        )
    }
}

struct ParsedContentRange: Equatable, Sendable {
    let start: Int64
    let end: Int64
    let total: Int64
}

enum PartialResumeResponseDecision: Equatable, Sendable {
    case append(totalLength: Int64)
    case restartFromZero
    case rejectAndDiscard
}

enum PartialAudioResumePolicy {
    static let minimumReusableBytes: Int64 = 512

    static func normalizedValidator(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func strongETag(from raw: String?) -> String? {
        guard let trimmed = normalizedValidator(from: raw) else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("w/") { return nil }
        return trimmed
    }

    static func isUnsupportedContentEncoding(_ encoding: String?) -> Bool {
        guard let trimmed = encoding?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return false
        }
        return trimmed != "identity"
    }

    static func parseContentRange(_ header: String?) -> ParsedContentRange? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        guard lower.hasPrefix("bytes ") else { return nil }
        let spec = raw.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        let slashParts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count == 2 else { return nil }
        let rangePart = slashParts[0]
        let totalPart = slashParts[1]
        guard totalPart != "*", let total = Int64(totalPart), total > 0 else { return nil }
        let dashParts = rangePart.split(separator: "-", omittingEmptySubsequences: false)
        guard dashParts.count == 2,
              let start = Int64(dashParts[0]),
              let end = Int64(dashParts[1]),
              start >= 0, end >= start, end < total else {
            return nil
        }
        return ParsedContentRange(start: start, end: end, total: total)
    }

    static func isErrorMIMEType(_ mimeType: String?) -> Bool {
        guard let mime = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !mime.isEmpty else {
            return false
        }
        return mime.hasPrefix("text/")
            || mime.contains("html")
            || mime.contains("json")
            || mime.contains("xml")
    }

    static func looksLikeErrorPayload(_ prefix: Data, mimeType: String?) -> Bool {
        if isErrorMIMEType(mimeType) {
            return true
        }
        guard !prefix.isEmpty else { return false }
        let sample = prefix.prefix(256)
        guard let text = String(data: sample, encoding: .utf8) else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("<!doctype") || trimmed.hasPrefix("<html") || trimmed.hasPrefix("<?xml") {
            return true
        }
        if trimmed.hasPrefix("{\"") || trimmed.hasPrefix("{ \"") {
            return true
        }
        return false
    }

    static func isSafeToResume(
        partial: VerifiedPartialAudio,
        actualFileSize: Int64,
        requestedURL: URL,
        requestedCacheKey: String
    ) -> Bool {
        guard partial.remoteURL == requestedURL else { return false }
        guard partial.cacheKey == requestedCacheKey else { return false }
        guard partial.acceptsByteRanges else { return false }
        guard partial.hasTrustedValidator else { return false }
        guard !isUnsupportedContentEncoding(partial.contentEncoding) else { return false }
        guard partial.expectedLength > 0 else { return false }
        guard partial.writtenBytes >= minimumReusableBytes else { return false }
        guard partial.writtenBytes < partial.expectedLength else { return false }
        guard actualFileSize == partial.writtenBytes else { return false }
        guard !isErrorMIMEType(partial.mimeType) else { return false }
        return true
    }

    static func validateResumeResponse(
        httpResponse: HTTPURLResponse,
        expectedOffset: Int64,
        expectedPartial: VerifiedPartialAudio?
    ) -> PartialResumeResponseDecision {
        let headerLength: Int64?
        if let rawLength = httpResponse.value(forHTTPHeaderField: "Content-Length")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = Int64(rawLength), parsed >= 0 {
            headerLength = parsed
        } else if httpResponse.expectedContentLength >= 0 {
            headerLength = httpResponse.expectedContentLength
        } else {
            headerLength = nil
        }

        return validateResumeResponse(
            statusCode: httpResponse.statusCode,
            contentRangeHeader: httpResponse.value(forHTTPHeaderField: "Content-Range"),
            mimeType: httpResponse.mimeType,
            expectedOffset: expectedOffset,
            expectedTotalLength: expectedPartial?.expectedLength,
            contentLength: headerLength,
            contentEncoding: httpResponse.value(forHTTPHeaderField: "Content-Encoding"),
            responseETag: httpResponse.value(forHTTPHeaderField: "ETag"),
            responseLastModified: httpResponse.value(forHTTPHeaderField: "Last-Modified"),
            expectedETag: expectedPartial?.eTag,
            expectedLastModified: expectedPartial?.lastModified
        )
    }

    static func validateResumeResponse(
        statusCode: Int,
        contentRangeHeader: String?,
        mimeType: String?,
        expectedOffset: Int64,
        expectedTotalLength: Int64?,
        contentLength: Int64? = nil,
        contentEncoding: String? = nil,
        responseETag: String? = nil,
        responseLastModified: String? = nil,
        expectedETag: String? = nil,
        expectedLastModified: String? = nil
    ) -> PartialResumeResponseDecision {
        guard !isErrorMIMEType(mimeType) else {
            return .rejectAndDiscard
        }
        guard !isUnsupportedContentEncoding(contentEncoding) else {
            return .rejectAndDiscard
        }
        if statusCode == 200 {
            return .restartFromZero
        }
        guard statusCode == 206, expectedOffset > 0 else {
            return .rejectAndDiscard
        }
        guard let range = parseContentRange(contentRangeHeader) else {
            return .rejectAndDiscard
        }
        guard range.start == expectedOffset else {
            return .rejectAndDiscard
        }
        guard range.end == range.total - 1 else {
            return .rejectAndDiscard
        }
        if let expectedTotalLength, expectedTotalLength > 0, range.total != expectedTotalLength {
            return .rejectAndDiscard
        }
        if let contentLength, contentLength >= 0 {
            let expectedSegmentLength = range.end - range.start + 1
            guard contentLength == expectedSegmentLength else {
                return .rejectAndDiscard
            }
        }

        // 资源一致性校验：优先比对强 ETag；若无强 ETag 则比对 Last-Modified；无可信验证器一律拒绝拼接。
        if let expectedStrongETag = strongETag(from: expectedETag) {
            guard strongETag(from: responseETag) == expectedStrongETag else {
                return .rejectAndDiscard
            }
        } else if let expectedLM = normalizedValidator(from: expectedLastModified) {
            guard normalizedValidator(from: responseLastModified) == expectedLM else {
                return .rejectAndDiscard
            }
            if let rawRespETag = normalizedValidator(from: responseETag),
               rawRespETag.lowercased().hasPrefix("w/") {
                return .rejectAndDiscard
            }
        } else {
            return .rejectAndDiscard
        }

        return .append(totalLength: range.total)
    }

    static func supportsByteRanges(response: HTTPURLResponse) -> Bool {
        if response.statusCode == 206 { return true }
        if let acceptRanges = response.value(forHTTPHeaderField: "Accept-Ranges") {
            return acceptRanges.lowercased().contains("bytes")
        }
        return false
    }
}

// MARK: - Structured Redacted Prefetch Logging

enum PrefetchLogFormatter {
    static let category = "Prefetch"

    static func sourceLayer(for audio: ResolvedAudio, platform: Platform) -> String {
        if let kind = audio.playbackSource?.kind {
            return kind.rawValue
        }
        if platform == .bilibili {
            return "direct"
        }
        return "unknown"
    }

    static func safeHost(for url: URL) -> String {
        let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return host.isEmpty ? "unknown" : host
    }

    static func songLabel(_ song: Song) -> String {
        "\(song.title) [\(song.id)]"
    }

    static func started(song: Song, trigger: PrefetchTriggerReason, quality: String) -> String {
        "开始预取下一首: \(songLabel(song)) [trigger=\(trigger.rawValue), quality=\(quality)]"
    }

    static func cancelled(songId: String, songTitle: String, reason: PrefetchTriggerReason) -> String {
        "取消旧预取目标: \(songTitle) [\(songId)] [trigger=\(reason.rawValue)]"
    }

    static func skipped(
        target: Song?,
        trigger: PrefetchTriggerReason,
        reason: PrefetchSkipReason
    ) -> String {
        let label = target.map(songLabel) ?? "none"
        return "跳过预取: \(label) [trigger=\(trigger.rawValue), gate=\(reason.rawValue)]"
    }

    static func safeSource(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "unknown" }
        return LogSanitizer.sanitize(trimmed)
    }

    static func compactFailedRetrying(
        song: Song,
        trigger: PrefetchTriggerReason,
        failedLayer: String = "compact",
        errorSummary: String
    ) -> String {
        "预取快速阶段失败，启动完整竞速重试: \(songLabel(song)) [trigger=\(trigger.rawValue), failedLayer=\(LogSanitizer.sanitize(failedLayer)), error=\(LogSanitizer.sanitize(errorSummary))]"
    }

    static func resolveSucceeded(
        song: Song,
        trigger: PrefetchTriggerReason,
        pass: PrefetchResolvePass,
        audio: ResolvedAudio
    ) -> String {
        let layer = sourceLayer(for: audio, platform: song.platform)
        let host = safeHost(for: audio.url)
        let source = safeSource(audio.sourceName)
        return "预取解析成功: \(songLabel(song)) [trigger=\(trigger.rawValue), pass=\(pass.rawValue), layer=\(layer), source=\(source), host=\(host)]"
    }

    static func resolveFailed(
        song: Song,
        trigger: PrefetchTriggerReason,
        failedLayer: String,
        errorSummary: String
    ) -> String {
        "预取解析失败: \(songLabel(song)) [trigger=\(trigger.rawValue), failedLayer=\(LogSanitizer.sanitize(failedLayer)), error=\(LogSanitizer.sanitize(errorSummary))]"
    }

    static func cacheOutcome(
        song: Song,
        trigger: PrefetchTriggerReason,
        pass: PrefetchResolvePass?,
        audio: ResolvedAudio?,
        outcome: PrefetchDownloadOutcome
    ) -> String {
        let source = audio.map { safeSource($0.sourceName) } ?? "cache"
        let host = audio.map { safeHost(for: $0.url) } ?? "local"
        let layer = audio.map { sourceLayer(for: $0, platform: song.platform) } ?? "cache"
        let passText = pass?.rawValue ?? "cache"
        switch outcome {
        case .alreadyCached:
            return "预取命中已有完整缓存: \(songLabel(song)) [trigger=\(trigger.rawValue)]"
        case .cached:
            return "预取完整缓存完成: \(songLabel(song)) [trigger=\(trigger.rawValue), pass=\(passText), layer=\(layer), source=\(source), host=\(host)]"
        case .partialReusable(let written, let expected):
            return "预取下载未完整，已保留直链与可安全续用字节: \(songLabel(song)) [source=\(source), layer=\(layer), bytes=\(written)/\(expected), host=\(host)]"
        case .partialDiscarded(let reason):
            return "预取下载未完整，已丢弃不安全片段: \(songLabel(song)) [source=\(source), layer=\(layer), detail=\(LogSanitizer.sanitize(reason)), host=\(host)]"
        case .cancelled:
            return "预取下载已取消: \(songLabel(song)) [source=\(source), layer=\(layer), host=\(host)]"
        case .rejectedPreview:
            return "预取下载拦截试听片段，已失效直链: \(songLabel(song)) [source=\(source), failedLayer=cache_preview_check, host=\(host)]"
        case .failed(let reason):
            let note = outcome.shouldInvalidateDirectURL ? "预取下载失败，已失效直链" : "预取下载失败，已保留直链"
            return "\(note): \(songLabel(song)) [source=\(source), failedLayer=cache_download, detail=\(LogSanitizer.sanitize(reason)), host=\(host)]"
        }
    }

    static func switchHit(song: Song, hit: PrefetchSwitchHitType) -> String {
        switch hit {
        case .fullCache:
            return "切歌命中: \(songLabel(song)) [hit=\(hit.label)]"
        case .directURL(let sourceName, let layer, let ageSeconds, let host):
            return "切歌命中: \(songLabel(song)) [hit=\(hit.label), source=\(safeSource(sourceName)), layer=\(layer), age=\(ageSeconds)s, host=\(host)]"
        case .miss(let reason):
            return "切歌命中: \(songLabel(song)) [hit=\(hit.label), detail=\(LogSanitizer.sanitize(reason))]"
        }
    }

    static func directURLPlaybackFallback(song: Song, audio: ResolvedAudio, isInvalidDuration: Bool) -> String {
        let host = safeHost(for: audio.url)
        let source = safeSource(audio.sourceName)
        let reason = isInvalidDuration ? "invalid_duration" : "expired_or_failed"
        return "预取直链起播失败，回退完整竞速: \(songLabel(song)) [source=\(source), failedLayer=direct_url_playback, reason=\(reason), host=\(host)]"
    }
}
