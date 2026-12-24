import SwiftUI
import Combine
import AVFoundation
import Foundation
import MediaPlayer
import UIKit

enum PlayMode: String, CaseIterable {
    case sequence
    case repeatAll
    case shuffle
    case repeatOne

    var iconName: String {
        switch self {
        case .sequence: return "arrow.right"
        case .repeatAll: return "repeat"
        case .shuffle: return "shuffle"
        case .repeatOne: return "repeat.1"
        }
    }

    var label: String {
        switch self {
        case .sequence: return "顺序播放"
        case .repeatAll: return "列表循环"
        case .shuffle: return "随机播放"
        case .repeatOne: return "单曲循环"
        }
    }

    mutating func cycle() {
        switch self {
        case .sequence: self = .repeatAll
        case .repeatAll: self = .shuffle
        case .shuffle: self = .repeatOne
        case .repeatOne: self = .sequence
        }
    }
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    @Published private(set) var queue: [Song] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var resolvedSourceName: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var playbackAlertMessage: String?
    @Published private(set) var isPrivateFMActive: Bool = false

    static let noCustomSourcePrompt = "这首歌暂时无法播放。你还没有导入自定义音源，导入后可播放更多歌曲（设置/音源页导入）。"
    static let genericPlaybackFailureMessage = "这首歌暂时无法播放，请稍后再试或换一首。"

    static func playbackFailureMessage(
        error: Error?,
        isResolutionFailure: Bool,
        hasCustomSources: Bool
    ) -> (errorMessage: String, shouldPromptImportSource: Bool) {
        if isResolutionFailure && !hasCustomSources {
            return (noCustomSourcePrompt, true)
        }
        return (genericPlaybackFailureMessage, false)
    }

    static func assetOptions(
        for url: URL,
        headers: [String: String] = [:],
        biliCookie: String? = nil
    ) -> [String: Any]? {
        let merged = BiliStreamPolicy.resolvedHeaders(for: url, baseHeaders: headers, biliCookie: biliCookie)
        guard !merged.isEmpty else { return nil }
        return ["AVURLAssetHTTPHeaderFieldsKey": merged]
    }

    private var playingAudio: ResolvedAudio?
    private var attempts = PlaybackAttempts()
    private var localOnly = false
    private var initiatedByUser = true
    private var activeResourceLoader: CachingResourceLoaderDelegate?

    func dismissPlaybackAlert() {
        playbackAlertMessage = nil
    }
    private var privateFMFetcher: (@Sendable () async -> [Song])?
    private var isRefillingFM = false
    static let playbackRateKey = "playback.rate"
    static let supportedPlaybackRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    @Published var playbackRate: Float = {
        let stored = UserDefaults.standard.float(forKey: "playback.rate")
        return stored > 0 && stored.isFinite ? stored : 1.0
    }() {
        didSet {
            let valid = playbackRate > 0 && playbackRate.isFinite ? playbackRate : 1.0
            if valid != playbackRate {
                playbackRate = valid
                return
            }
            UserDefaults.standard.set(valid, forKey: Self.playbackRateKey)
            if wantsPlayback && !interrupted && player.currentItem != nil && player.timeControlStatus == .playing {
                player.rate = valid
            }
            updateNowPlayingPlaybackState()
        }
    }

    @Published var playMode = PlayMode(rawValue: UserDefaults.standard.string(forKey: "playback.mode") ?? "") ?? .sequence {
        didSet {
            UserDefaults.standard.set(playMode.rawValue, forKey: "playback.mode")
            history = ShuffleHistory()
        }
    }
    @Published private(set) var sleepTimer: SleepTimer?
    @Published private(set) var lyricOffsetSteps = 0
    @Published private(set) var lyricSourceKey: LyricOffsetSourceKey?
    @Published private(set) var lyricSourceLabel: String = "自动"
    var lyricOffset: Double {
        let base = lyricSourceKey.map { LyricDefaultOffsetStore.offset(for: $0) } ?? 0
        return base + Double(lyricOffsetSteps) / 10
    }
    @Published var preferWordLyrics = UserDefaults.standard.object(forKey: "lyrics.words") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(preferWordLyrics, forKey: "lyrics.words")
            if let song = currentSong { fetchLyrics(for: song) }
        }
    }

    private let store = PlaybackStore()
    private var checkpointTime: Double = 0
    private var pendingPosition: Double?
    private var history = ShuffleHistory()
    private var timerObservation: AnyCancellable?

    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var currentLyricIndex: Int?

    var currentSong: Song? {
        guard let idx = currentIndex, queue.indices.contains(idx) else { return nil }
        return queue[idx]
    }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var observations = Set<AnyCancellable>()
    private var itemObservations = Set<AnyCancellable>()
    private var targets: [(MPRemoteCommand, Any)] = []
    private var wantsPlayback = false
    private var interrupted = false
    private var recorded = false
    private var backgroundID = UIBackgroundTaskIdentifier.invalid
    private var generation = UUID()
    var canSeek: Bool { pendingPosition == nil && player.currentItem?.status == .readyToPlay && duration > 0 }
    private var loadTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var cachedArtwork: MPMediaItemArtwork?
    private var playSessionStartedAt: Date?
    private var playSessionSongId: String?

    private var metadataObservation: AnyCancellable?
    private weak var libraryStore: LibraryStore?
    private weak var downloadStore: DownloadStore?
    private weak var localMusicStore: LocalMusicStore?
    private let resolver = Resolver()
    private let lyricsClient = LyricsClient()

    init() {
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        observeSession()
        configureRemoteCommands()
        observeTime()
        if let saved = store.restore() {
            queue = saved.queue
            currentIndex = saved.index
            currentTime = saved.time
            duration = currentSong?.duration ?? 0
            loadOffset()
        }
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkpoint() }
            .store(in: &observations)
        player.publisher(for: \.timeControlStatus)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncPlayback() }
            .store(in: &observations)
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        for (command, token) in targets { command.removeTarget(token) }
        loadTask?.cancel()
        prefetchTask?.cancel()
        artworkTask?.cancel()
        lyricsTask?.cancel()
        let id = backgroundID
        if id != .invalid {
            Task { @MainActor in UIApplication.shared.endBackgroundTask(id) }
        }
    }

    func attachLibraryStore(_ store: LibraryStore) {
        self.libraryStore = store
        metadataObservation = store.$overrides.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateNowPlayingPlaybackState() }
    }

    func attachDownloadStore(_ store: DownloadStore) {
        self.downloadStore = store
    }

    func attachLocalMusicStore(_ store: LocalMusicStore) {
        self.localMusicStore = store
    }

    private func checkpoint() {
        flushPlaySessionDuration()
        checkpointTime = currentTime
        store.saveCursor(currentSong.map { PlaybackCursor(songID: $0.id, seconds: currentTime) })
    }

    private func flushPlaySessionDuration() {
        guard let started = playSessionStartedAt, let songId = playSessionSongId else { return }
        let now = Date()
        let delta = now.timeIntervalSince(started)
        if delta >= 1 && delta < 86400 {
            PlayEventStore.shared.addListeningSeconds(delta, for: songId)
        }
        playSessionStartedAt = isPlaying ? now : nil
    }

    func setSleepTimer(_ timer: SleepTimer?) {
        timerObservation = nil
        endOfQueueRemainingInShuffle = nil
        sleepTimer = timer
        player.volume = 1
        if case .deadline? = timer {
            timerObservation = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
                .sink { [weak self] now in self?.checkDeadline(now) }
        } else if case .endOfQueue? = timer, playMode == .shuffle {
            let excluded = excludedDislikedIds
            endOfQueueRemainingInShuffle = max(1, queue.filter { !excluded.contains($0.id) }.count)
        }
    }

    private var endOfQueueRemainingInShuffle: Int?

    @discardableResult
    private func checkDeadline(_ now: Date = Date()) -> Bool {
        guard let timer = sleepTimer, case .deadline = timer else { return false }
        let volume = timer.volume(at: now)
        if volume <= 0 {
            setSleepTimer(nil)
            pause()
            return true
        }
        if player.volume != volume { player.volume = volume }
        return false
    }

    private func loadOffset() {
        guard let song = currentSong else { return }
        lyricOffsetSteps = UserDefaults.standard.integer(forKey: "lyrics.offset." + song.id)
    }

    func setLyricOffset(_ steps: Int) {
        guard let song = currentSong else { return }
        lyricOffsetSteps = steps
        UserDefaults.standard.set(steps, forKey: "lyrics.offset." + song.id)
        updateCurrentLyricIndex(for: currentTime)
    }

    func refreshLyricOffset() {
        objectWillChange.send()
        updateCurrentLyricIndex(for: currentTime)
    }

    // MARK: - Playback Controls

    func play(song: Song, in newQueue: [Song]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            isPrivateFMActive = false
            privateFMFetcher = nil
            history = ShuffleHistory()
            var seen = Set<String>()
            queue = newQueue.filter { seen.insert($0.id).inserted }
            if let idx = queue.firstIndex(where: { $0.id == song.id }) {
                currentIndex = idx
            } else {
                queue.insert(song, at: 0)
                currentIndex = 0
            }
        } else if let idx = queue.firstIndex(where: { $0.id == song.id }) {
            currentIndex = idx
        } else {
            queue.append(song)
            currentIndex = queue.count - 1
        }
        store.saveQueue(queue)
        startCurrentSong()
    }

    /// 007 私人FM连续播放模式：入队播放，播到末尾自动续拉
    func startPrivateFM(initialSongs: [Song], fetchMore: @escaping @Sendable () async -> [Song]) {
        guard let first = initialSongs.first else { return }
        history = ShuffleHistory()
        var seen = Set<String>()
        queue = initialSongs.filter { seen.insert($0.id).inserted }
        currentIndex = queue.firstIndex(where: { $0.id == first.id }) ?? 0
        isPrivateFMActive = true
        privateFMFetcher = fetchMore
        playMode = .sequence
        store.saveQueue(queue)
        startCurrentSong()
        if queue.count <= 2 {
            refillPrivateFMIfNeeded(autoplayNext: false)
        }
    }

    private func refillPrivateFMIfNeeded(autoplayNext: Bool) {
        guard isPrivateFMActive, !isRefillingFM, let fetcher = privateFMFetcher else { return }
        isRefillingFM = true
        Task { @MainActor [weak self] in
            let fetched = await fetcher()
            guard let self else { return }
            self.isRefillingFM = false
            guard self.isPrivateFMActive else { return }
            var existing = Set(self.queue.map(\.id))
            let additions = fetched.filter { existing.insert($0.id).inserted }
            guard !additions.isEmpty else {
                if autoplayNext { self.finishPaused() }
                return
            }
            let previousEnd = self.queue.count
            self.queue.append(contentsOf: additions)
            self.store.saveQueue(self.queue)
            if autoplayNext, previousEnd < self.queue.count {
                self.currentIndex = previousEnd
                self.startCurrentSong(userInitiated: false)
            }
        }
    }

    func moveQueue(from offsets: IndexSet, to destination: Int) {
        guard let id = currentSong?.id else { return }
        queue.move(fromOffsets: offsets, toOffset: destination)
        currentIndex = queue.firstIndex { $0.id == id }
        store.saveQueue(queue)
    }

    func clearQueueKeepingCurrent() {
        guard let song = currentSong else { return }
        queue = [song]
        currentIndex = 0
        history = ShuffleHistory()
        store.saveQueue(queue)
    }

    func enqueue(_ song: Song, next: Bool) {
        guard let index = currentIndex else { play(song: song); return }
        guard song.id != currentSong?.id else { return }
        var position = index
        if let existing = queue.firstIndex(where: { $0.id == song.id }) {
            guard next else { return }
            queue.remove(at: existing)
            if existing < index { position -= 1 }
        }
        currentIndex = position
        queue.insert(song, at: next ? position + 1 : queue.count)
        store.saveQueue(queue)
    }

    func togglePlayPause() {
        guard currentSong != nil else { return }
        EchoHaptics.impact(.light)
        if wantsPlayback {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        wantsPlayback = false
        player.pause()
        endBackgroundTime()
        syncPlayback()
        checkpoint()
    }

    func resume() {
        guard currentSong != nil else { return }
        wantsPlayback = true
        guard !interrupted, !checkDeadline(), pendingPosition == nil else { return }
        if player.currentItem == nil {
            if loadTask == nil {
                startCurrentSong(position: currentTime)
            } else {
                isLoading = true
            }
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: audioSessionCategoryOptions())
            try session.setActive(true)
            player.play()
            player.rate = playbackRate
            syncPlayback()
        } catch {
            fail(error)
        }
    }

    /// 071 根据设置应用 AVAudioSession 混音选项
    func applyAudioSessionOptions() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: audioSessionCategoryOptions())
        if wantsPlayback {
            try? session.setActive(true)
        }
    }

    private func audioSessionCategoryOptions() -> AVAudioSession.CategoryOptions {
        UserDefaults.standard.bool(forKey: EchoPlayerStorageKeys.mixWithOthers) ? [.mixWithOthers] : []
    }

    private var excludedDislikedIds: Set<String> {
        guard EchoPlayerStorageKeys.isSkipDislikedEnabled else { return [] }
        return Set(libraryStore?.dislikes.map(\.id) ?? [])
    }

    func replayCurrentSong(bypassCache: Bool = true, preservePosition: Bool = false) {
        guard currentSong != nil else { return }
        let targetPosition = preservePosition ? max(0, currentTime) : 0
        startCurrentSong(autoplay: true, position: targetPosition, bypassCache: bypassCache)
    }

    func next() {
        EchoHaptics.impact(.light)
        advance(natural: false)
    }

    private func advance(natural: Bool) {
        guard let current = currentIndex, let song = currentSong else { return }
        let excluded = excludedDislikedIds
        let mode: PlayMode = !natural && playMode == .sequence ? .repeatAll : playMode
        guard let index = playbackSuccessor(in: queue, current: current, mode: mode, excluding: excluded) else {
            if isPrivateFMActive {
                refillPrivateFMIfNeeded(autoplayNext: true)
                return
            }
            if natural { finishPaused() }
            return
        }
        if playMode == .shuffle { history.remember(song.id) }
        currentIndex = index
        startCurrentSong(userInitiated: !natural)
        if isPrivateFMActive && index >= queue.count - 2 {
            refillPrivateFMIfNeeded(autoplayNext: false)
        }
    }

    private func finishPaused() {
        pause()
        seek(to: 0)
    }

    func previous() {
        guard let current = currentIndex, let song = currentSong else { return }
        EchoHaptics.impact(.light)
        let excluded = excludedDislikedIds
        if playMode == .shuffle, let index = history.previous(in: queue, current: song.id, excluding: excluded) {
            currentIndex = index
            startCurrentSong()
            return
        }
        for distance in 1...queue.count {
            let index = (current + queue.count - distance) % queue.count
            if !excluded.contains(queue[index].id) {
                currentIndex = index
                startCurrentSong()
                return
            }
        }
    }

    func seek(to time: TimeInterval) {
        guard canSeek, time.isFinite else { return }
        let clamped = max(0, min(time, max(duration, 0)))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item = player.currentItem] finished in
            Task { @MainActor in
                guard finished, let self, let item, self.player.currentItem === item else { return }
                self.readTime()
                self.updateNowPlayingPlaybackState()
            }
        }
        currentTime = clamped
        checkpoint()
        updateCurrentLyricIndex(for: clamped)
        updateNowPlayingPlaybackState()
    }

    func removeFromQueue(at offsets: IndexSet) {
        defer { store.saveQueue(queue) }
        guard let currentId = currentSong?.id else {
            queue.remove(atOffsets: offsets)
            return
        }
        queue.remove(atOffsets: offsets)
        if let newIdx = queue.firstIndex(where: { $0.id == currentId }) {
            currentIndex = newIdx
        } else if queue.isEmpty {
            stop()
        } else {
            let old = currentIndex ?? 0
            let start = min(old - offsets.filter { $0 < old }.count, queue.count - 1)
            let excluded = excludedDislikedIds
            guard let index = nextPlayableIndex(queue: queue, after: start - 1, excluding: excluded) else {
                stop()
                return
            }
            currentIndex = index
            startCurrentSong(autoplay: wantsPlayback, userInitiated: wantsPlayback)
        }
    }

    private func resetItem() {
        flushPlaySessionDuration()
        playSessionStartedAt = nil
        playSessionSongId = nil
        pendingPosition = nil
        generation = UUID()
        endBackgroundTime()
        loadTask?.cancel()
        loadTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        lyricsTask?.cancel()
        artworkTask?.cancel()
        cachedArtwork = nil
        itemObservations.removeAll()
        playingAudio = nil
        attempts = PlaybackAttempts()
        localOnly = false
        activeResourceLoader?.cancel()
        activeResourceLoader = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        isLoading = false
        recorded = false
        errorMessage = nil
    }

    func stop() {
        setSleepTimer(nil)
        isPrivateFMActive = false
        privateFMFetcher = nil
        history = ShuffleHistory()
        resetItem()
        wantsPlayback = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        currentIndex = nil
        checkpoint()
        currentTime = 0
        duration = 0
        lyrics = []
        currentLyricIndex = nil
        resolvedSourceName = nil
        updateNowPlayingPlaybackState()
    }

    // MARK: - Internal Loading

    private func startCurrentSong(autoplay: Bool = true, position: Double = 0, bypassCache: Bool = false, userInitiated: Bool = true) {
        guard let song = currentSong else { return }
        resetItem()
        wantsPlayback = autoplay
        isLoading = autoplay && !interrupted
        if isLoading {
            let token = generation
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Load audio") { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.endBackgroundTime()
                }
            }
        }
        currentTime = position
        checkpoint()
        loadOffset()
        duration = song.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        lyrics = []
        currentLyricIndex = nil
        resolvedSourceName = nil

        updateNowPlayingPlaybackState()
        fetchArtwork(for: song)
        fetchLyrics(for: song)

        initiatedByUser = userInitiated
        attempts = PlaybackAttempts(scriptCount: LxScriptStore.shared.scripts.count)
        if position > 0 { pendingPosition = position }
        let localURL = localMusicStore?.localFileURL(for: song)
        localOnly = localURL != nil
        let download = bypassCache ? nil : downloadStore?.localFileURL(for: song.id)
        loadAudio(song, download: download, local: localURL, useCache: !bypassCache)
    }

    private func loadAudio(_ song: Song, download: URL? = nil, local: URL? = nil,
                           useCache: Bool = false, backup: ResolvedAudio? = nil) {
        let quality = QualitySettings.effectivePlayQuality(isCellularOnly: NetworkPathObserver.shared.isCellularOnly).rawValue
        let token = generation
        loadTask?.cancel()
        loadTask = Task { [weak self, resolver, attempts] in
            do {
                let audio: ResolvedAudio
                if let backup {
                    audio = backup
                } else if let download {
                    audio = ResolvedAudio(url: download, sourceName: "已下载")
                } else if let local {
                    audio = ResolvedAudio(url: local, sourceName: "本地音乐")
                } else if useCache, let cached = await CacheStore.shared.cachedFileURL(for: song) {
                    audio = ResolvedAudio(url: cached, sourceName: "本地缓存")
                } else {
                    audio = try await resolver.resolve(song, quality: quality, excluding: attempts)
                }
                guard !Task.isCancelled, let self, self.generation == token else { return }
                let key = CacheBehaviorSettings.streamCacheEnabled && !audio.url.isFileURL
                    ? AudioCacheKey.identityKey(for: song) : nil
                guard let item = await self.makePlayerItem(for: audio.url, headers: audio.headers, cacheKey: key),
                      !Task.isCancelled, self.generation == token else { return }
                self.loadTask = nil
                self.playingAudio = audio
                self.resolvedSourceName = audio.sourceName
                self.player.replaceCurrentItem(with: item)
                self.observeItem(item)
                if self.wantsPlayback && self.pendingPosition == nil { self.resume() }
            } catch {
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.fail(error, isResolutionFailure: true, userInitiated: self.initiatedByUser)
            }
        }
    }

    /// 058 后台预取下一首直链并预下载到缓存
    private func prefetchNextSongIfNeeded() {
        prefetchTask?.cancel()
        prefetchTask = nil
        guard CacheBehaviorSettings.prefetchNextEnabled else { return }
        if CacheBehaviorSettings.prefetchWifiOnly && !NetworkPathObserver.shared.isOnWifi { return }
        guard let current = currentIndex else { return }
        let excluded = excludedDislikedIds
        guard let nextIdx = playbackSuccessor(in: queue, current: current, mode: playMode, excluding: excluded),
              queue.indices.contains(nextIdx) else { return }
        let nextSong = queue[nextIdx]
        guard nextSong.id != currentSong?.id else { return }
        if downloadStore?.localFileURL(for: nextSong.id) != nil { return }
        if localMusicStore?.localFileURL(for: nextSong) != nil { return }
        let quality = QualitySettings.effectivePlayQuality(isCellularOnly: NetworkPathObserver.shared.isCellularOnly).rawValue
        let biliCookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili)
        prefetchTask = Task.detached(priority: .utility) { [resolver] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if await CacheStore.shared.cachedFileURL(for: nextSong) != nil { return }
            guard !Task.isCancelled else { return }
            if let resolved = try? await resolver.resolve(nextSong, quality: quality), !Task.isCancelled {
                let cacheKey = AudioCacheKey.identityKey(for: nextSong)
                await CacheStore.shared.cacheRemoteAudio(
                    songId: cacheKey,
                    remoteURL: resolved.url,
                    headers: resolved.headers,
                    biliCookie: biliCookie
                )
            }
        }
    }

    private func endBackgroundTime() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    private func makePlayerItem(for url: URL, headers: [String: String], cacheKey: String? = nil) async -> AVPlayerItem? {
        activeResourceLoader?.cancel()
        activeResourceLoader = nil

        let biliCookie = BiliStreamPolicy.isBiliStreamURL(url)
            ? PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili)
            : nil

        if let cacheKey, !url.isFileURL, let customURL = CachingResourceLoaderDelegate.customURL(from: url) {
            let effectiveHeaders = CacheStore.effectiveDownloadHeaders(for: url, baseHeaders: headers, biliCookie: biliCookie)
            let partURL = await CacheStore.shared.partFileURL(for: cacheKey + "|" + url.absoluteString)
            guard !Task.isCancelled else { return nil }
            let loader = CachingResourceLoaderDelegate(
                originalURL: url,
                cacheKey: cacheKey,
                headers: effectiveHeaders,
                partFileURL: partURL
            )
            let asset = AVURLAsset(url: customURL)
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "echo.audio.resourceLoader.cb"))
            activeResourceLoader = loader
            return AVPlayerItem(asset: asset)
        }

        if let options = Self.assetOptions(for: url, headers: headers, biliCookie: biliCookie) {
            let asset = AVURLAsset(url: url, options: options)
            return AVPlayerItem(asset: asset)
        }
        return AVPlayerItem(url: url)
    }

    private func handleItemPlaybackFailure(_ error: Error?) {
        guard let song = currentSong, let failed = playingAudio else { return }
        playingAudio = nil
        attempts.record(failed)
        itemObservations.removeAll()
        activeResourceLoader?.cancel()
        activeResourceLoader = nil
        prefetchTask?.cancel()
        if pendingPosition == nil && currentTime > 0 { pendingPosition = currentTime }
        player.pause()
        player.replaceCurrentItem(with: nil)
        syncPlayback()

        let remaining = failed.backupURLs.filter { !attempts.urls.contains($0) }
        if let next = remaining.first {
            let backup = ResolvedAudio(url: next, sourceName: failed.sourceName, headers: failed.headers,
                                       backupURLs: Array(remaining.dropFirst()))
            loadAudio(song, backup: backup)
        } else if localOnly || attempts.exhausted || (!failed.url.isFileURL &&
                    (song.platform == .bilibili || FixedAudioSourceStore.source(for: song) == .direct)) {
            fail(error)
        } else {
            loadAudio(song)
        }
    }

    private func fail(_ error: Error?, isResolutionFailure: Bool = false, userInitiated: Bool = true) {
        let songDesc = currentSong.map { "\($0.title) (\($0.platform.displayName))" } ?? "unknown"
        let techDetail = (error as NSError?).map { "\($0.domain)(\($0.code)): \($0.localizedDescription)" } ?? "unknown"
        LogStore.shared.log(
            "播放失败: \(songDesc) [resolution=\(isResolutionFailure)] - \(techDetail)",
            level: .error,
            category: "Player"
        )
        pause()
        pendingPosition = nil
        loadTask = nil
        playingAudio = nil
        attempts = PlaybackAttempts()
        localOnly = false
        activeResourceLoader?.cancel()
        activeResourceLoader = nil
        itemObservations.removeAll()
        player.replaceCurrentItem(with: nil)
        let hasCustomSources = !LxScriptStore.shared.scripts.isEmpty
        let decision = Self.playbackFailureMessage(
            error: error,
            isResolutionFailure: isResolutionFailure,
            hasCustomSources: hasCustomSources
        )
        errorMessage = decision.errorMessage
        if decision.shouldPromptImportSource && userInitiated {
            playbackAlertMessage = decision.errorMessage
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateNowPlayingPlaybackState()
    }

    func reloadLyrics(sourceOverride: LyricSourcePreference? = nil) {
        guard let song = currentSong else { return }
        fetchLyrics(for: song, sourceOverride: sourceOverride)
    }

    private func fetchLyrics(for song: Song, sourceOverride: LyricSourcePreference? = nil) {
        lyricsTask?.cancel()
        if sourceOverride == nil, let overrideText = LyricsOverrideStore.overrideText(for: song.id) {
            lyrics = LyricsClient.filterCreditLines(LyricsClient.parseDualLRC(overrideText))
            lyricSourceKey = nil
            lyricSourceLabel = "自定义歌词"
            MoodChorusStore.recordLocalMoodIfNeeded(for: song.id, lyrics: lyrics)
            updateCurrentLyricIndex(for: currentTime)
            return
        }
        let isLocal = localMusicStore?.localFileURL(for: song) != nil
        let embedded = localMusicStore?.embeddedLyrics(for: song)
        if isLocal && sourceOverride == nil {
            if let embedded, !embedded.isEmpty {
                lyrics = LyricsClient.filterCreditLines(LocalMusicStore.parseEmbeddedLyrics(embedded))
                lyricSourceKey = nil
                lyricSourceLabel = "内嵌歌词"
                MoodChorusStore.recordLocalMoodIfNeeded(for: song.id, lyrics: lyrics)
                updateCurrentLyricIndex(for: currentTime)
            } else {
                lyrics = []
                lyricSourceKey = nil
                lyricSourceLabel = "无歌词"
                currentLyricIndex = nil
            }
            return
        }
        lyricsTask = Task { [weak self, lyricsClient, preferWordLyrics] in
            do {
                let result = try await lyricsClient.fetchLyrics(song, preferWords: preferWordLyrics, sourceOverride: sourceOverride)
                guard !Task.isCancelled, let self else { return }
                if !result.lines.isEmpty {
                    self.lyrics = LyricsClient.filterCreditLines(result.lines)
                    self.lyricSourceKey = result.sourceKey
                    self.lyricSourceLabel = result.sourceLabel
                    MoodChorusStore.recordLocalMoodIfNeeded(for: song.id, lyrics: self.lyrics)
                } else if let embedded, !embedded.isEmpty {
                    self.lyrics = LyricsClient.filterCreditLines(LocalMusicStore.parseEmbeddedLyrics(embedded))
                    self.lyricSourceKey = nil
                    self.lyricSourceLabel = "内嵌歌词"
                    MoodChorusStore.recordLocalMoodIfNeeded(for: song.id, lyrics: self.lyrics)
                } else {
                    self.lyrics = []
                    self.lyricSourceKey = nil
                    self.lyricSourceLabel = "无歌词"
                }
                self.updateCurrentLyricIndex(for: self.currentTime)
            } catch {
                if Task.isCancelled { return }
                if let embedded, !embedded.isEmpty, let self {
                    self.lyrics = LyricsClient.filterCreditLines(LocalMusicStore.parseEmbeddedLyrics(embedded))
                    self.lyricSourceKey = nil
                    self.lyricSourceLabel = "内嵌歌词"
                    MoodChorusStore.recordLocalMoodIfNeeded(for: song.id, lyrics: self.lyrics)
                    self.updateCurrentLyricIndex(for: self.currentTime)
                } else {
                    self?.lyrics = []
                    self?.lyricSourceKey = nil
                    self?.lyricSourceLabel = "无歌词"
                    self?.currentLyricIndex = nil
                }
            }
        }
    }

    private func fetchArtwork(for song: Song) {
        guard let url = song.coverURL else { return }
        artworkTask = Task { [weak self] in
            guard let image = await CoverImageCache.shared.image(for: url),
                  !Task.isCancelled, let self else { return }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.cachedArtwork = artwork
            self.updateNowPlayingPlaybackState()
        }
    }

    // MARK: - Observers & Audio Session

    private func observeSession() {
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    self.interrupted = true
                    self.player.pause()
                    self.syncPlayback()
                } else {
                    self.interrupted = false
                    let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    if self.wantsPlayback && AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume) {
                        self.resume()
                    } else {
                        self.pause()
                    }
                }
            }
            .store(in: &observations)
        center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
                    self?.pause()
                }
            }
            .store(in: &observations)
    }

    private func syncPlayback() {
        let wasPlaying = isPlaying
        let playing = wantsPlayback && !interrupted && player.timeControlStatus == .playing
        let loading = wantsPlayback && !interrupted && !playing
        if isPlaying != playing { isPlaying = playing }
        if isLoading != loading { isLoading = loading }
        if isPlaying {
            if !wasPlaying {
                playSessionStartedAt = Date()
                playSessionSongId = currentSong?.id
            }
            if abs(player.rate - playbackRate) > 0.01 {
                player.rate = playbackRate
            }
            endBackgroundTime()
            if !recorded, let song = currentSong {
                recorded = true
                libraryStore?.recordPlayed(song)
                prefetchNextSongIfNeeded()
            }
        } else if wasPlaying {
            flushPlaySessionDuration()
        }
        readTime()
        updateNowPlayingPlaybackState()
    }

    private func observeTime() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.checkDeadline() else { return }
                self.readTime()
            }
        }
    }

    private func readTime() {
        guard pendingPosition == nil, let item = player.currentItem, item.status == .readyToPlay else { return }
        let seconds = item.currentTime().seconds
        if seconds.isFinite && seconds >= 0 {
            if abs(seconds - currentTime) >= 0.2 { currentTime = seconds }
            if abs(seconds - checkpointTime) >= 5 { checkpoint() }
            updateCurrentLyricIndex(for: seconds)
        }
        let length = item.duration.seconds
        if length.isFinite && length > 0 && duration != length {
            duration = length
            updateNowPlayingPlaybackState()
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item else { return }
                if item.status == .readyToPlay, self.playingAudio?.url.isFileURL == false,
                   self.currentSong?.platform != .bilibili,
                   isShortPlaybackPrompt(expected: self.currentSong?.duration, actual: item.duration.seconds) {
                    self.handleItemPlaybackFailure(URLError(.badServerResponse))
                } else if item.status == .failed {
                    self.handleItemPlaybackFailure(item.error)
                }
                else if item.status == .readyToPlay, let position = self.pendingPosition {
                    let length = item.duration.seconds
                    let target = length.isFinite && position >= length ? 0 : position
                    let time = CMTime(seconds: target, preferredTimescale: 600)
                    item.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
                        Task { @MainActor in
                            guard let self, let item, self.player.currentItem === item else { return }
                            self.pendingPosition = nil
                            self.syncPlayback()
                            if self.wantsPlayback { self.resume() }
                        }
                    }
                } else { self.syncPlayback() }
            }
            .store(in: &itemObservations)
        let center = NotificationCenter.default
        center.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] note in
                guard let self, let item, self.player.currentItem === item else { return }
                let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? item.error
                self.handleItemPlaybackFailure(err)
            }
            .store(in: &itemObservations)
        center.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item,
                      self.wantsPlayback, !self.interrupted else { return }
                guard !self.checkDeadline() else { self.seek(to: 0); return }
                if let timer = self.sleepTimer {
                    switch timer {
                    case .tracks:
                        self.sleepTimer = timer.afterNaturalEnd
                        if self.sleepTimer == nil {
                            self.finishPaused()
                            return
                        }
                    case .endOfQueue:
                        let excluded = self.excludedDislikedIds
                        if self.playMode == .shuffle {
                            let remaining = (self.endOfQueueRemainingInShuffle ?? max(1, self.queue.filter { !excluded.contains($0.id) }.count)) - 1
                            if remaining <= 0 {
                                self.setSleepTimer(nil)
                                self.finishPaused()
                                return
                            }
                            self.endOfQueueRemainingInShuffle = remaining
                        } else {
                            let hasNextInQueue = self.currentIndex.flatMap { current in
                                playbackSuccessor(in: self.queue, current: current, mode: .sequence, excluding: excluded)
                            } != nil
                            if !hasNextInQueue {
                                self.setSleepTimer(nil)
                                self.finishPaused()
                                return
                            }
                        }
                    case .deadline:
                        break
                    }
                }
                if self.playMode == .repeatOne, let song = self.currentSong,
                   (!EchoPlayerStorageKeys.isSkipDislikedEnabled || self.libraryStore?.isDisliked(song) != true) {
                    self.player.seek(to: .zero) { [weak self, weak item] finished in
                        Task { @MainActor in
                            guard finished, let self, let item, self.player.currentItem === item,
                                  self.wantsPlayback else { return }
                            self.resume()
                        }
                    }
                } else {
                    self.advance(natural: true)
                }
            }
            .store(in: &itemObservations)
    }

    private func updateCurrentLyricIndex(for time: TimeInterval) {
        let active = LyricLine.activeIndex(in: lyrics, at: time, offset: lyricOffset)
        if currentLyricIndex != active { currentLyricIndex = active }
    }

    // MARK: - Now Playing & Remote Commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (AudioPlayerManager) -> Void) {
            command.isEnabled = false
            let token = command.addTarget { @Sendable [weak self] _ in
                guard let self else { return .commandFailed }
                Task { @MainActor in action(self) }
                return .success
            }
            targets.append((command, token))
        }
        bind(center.playCommand) { $0.resume() }
        bind(center.pauseCommand) { $0.pause() }
        bind(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        bind(center.nextTrackCommand) { $0.next() }
        bind(center.previousTrackCommand) { $0.previous() }
        let seek = center.changePlaybackPositionCommand
        seek.isEnabled = false
        let token = seek.addTarget { @Sendable [weak self] event in
            guard let self, let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime,
                  position.isFinite else { return .commandFailed }
            Task { @MainActor in self.seek(to: position) }
            return .success
        }
        targets.append((seek, token))
    }

    private func updateNowPlayingPlaybackState() {
        let center = MPRemoteCommandCenter.shared()
        for (command, _) in targets {
            let enabled = command === center.changePlaybackPositionCommand ? canSeek : currentSong != nil
            if command.isEnabled != enabled { command.isEnabled = enabled }
        }
        guard let song = currentSong else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let display = libraryStore?.displaySong(song) ?? song
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = display.title
        info[MPMediaItemPropertyArtist] = display.artist
        if let album = display.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(playbackRate) : 0.0
        if let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
