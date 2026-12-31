import SwiftUI
import Combine
import AVFoundation
import Foundation
import MediaPlayer
import UIKit

enum PlayMode: String, CaseIterable {
    case sequence
    case shuffle
    case repeatOne

    /// 兼容旧版持久化值：已移除的 "repeatAll" 统一迁移为 .sequence（列表循环）。
    static func migrated(rawValue: String?) -> PlayMode {
        guard let rawValue else { return .sequence }
        if rawValue == "repeatAll" { return .sequence }
        return PlayMode(rawValue: rawValue) ?? .sequence
    }

    var iconName: String {
        switch self {
        case .sequence: return "repeat"
        case .shuffle: return "shuffle"
        case .repeatOne: return "repeat.1"
        }
    }

    var label: String {
        switch self {
        case .sequence: return "顺序播放"
        case .shuffle: return "随机播放"
        case .repeatOne: return "单曲循环"
        }
    }

    mutating func cycle() {
        switch self {
        case .sequence: self = .shuffle
        case .shuffle: self = .repeatOne
        case .repeatOne: self = .sequence
        }
    }
}

/// 高频播放进度（2Hz tick）独立发布，避免 currentTime 变化使所有观察
/// AudioPlayerManager 的视图（歌单行、Tab 根等）全局失效。
/// 只有进度条/扫光/当前行等叶视图观察此对象。
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var currentLyricIndex: Int?

    fileprivate func update(currentTime: TimeInterval) {
        if self.currentTime != currentTime { self.currentTime = currentTime }
    }
    fileprivate func update(duration: TimeInterval) {
        if self.duration != duration { self.duration = duration }
    }
    fileprivate func update(currentLyricIndex: Int?) {
        if self.currentLyricIndex != currentLyricIndex { self.currentLyricIndex = currentLyricIndex }
    }
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    /// 高频进度发布通道，App 根部以 environmentObject 注入叶视图。
    let progress = PlaybackProgress()
    @Published private(set) var queue: [Song] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isLoading: Bool = false
    /// 非发布存储：逻辑/LT/NowPlaying/checkpoint 读此值；视图读 progress。
    private(set) var currentTime: TimeInterval = 0 {
        didSet { progress.update(currentTime: currentTime) }
    }
    private(set) var duration: TimeInterval = 0 {
        didSet {
            progress.update(duration: duration)
            if duration != oldValue { refreshMoodChorus() }
        }
    }
    @Published private(set) var resolvedSourceName: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var playbackAlertMessage: String?
    @Published private(set) var skipNotice: String?
    @Published private(set) var playerToast: String?
    private var skipNoticeTask: Task<Void, Never>?
    private var playerToastTask: Task<Void, Never>?
    private var failureRun = PlaybackFailureRun()
    private var probeRetry = PlaybackProbeRetry()
    private var awaitingProbe = false
    @Published private(set) var isPrivateFMActive: Bool = false

    func showPlayerToast(_ message: String, duration: Duration = .seconds(2.2)) {
        playerToastTask?.cancel()
        playerToast = message
        playerToastTask = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled, let self, self.playerToast == message else { return }
            self.playerToast = nil
        }
    }

    static let noCustomSourcePrompt = "这首歌暂时无法播放。你还没有导入自定义音源，导入后可播放更多歌曲（设置/音源页导入）。"
    static let genericPlaybackFailureMessage = "这首歌暂时无法播放，请稍后再试或换一首。"
    static let allSourcesFailedMessage = "所有可用音源均加载失败，请稍后重试或手动切换音源。"
    static let previewOnlyFailureMessage = "这首歌目前仅获取到试听片段，暂无完整版可播放。"

    static func playbackFailureMessage(
        error: Error?,
        isResolutionFailure: Bool,
        hasCustomSources: Bool
    ) -> (errorMessage: String, shouldPromptImportSource: Bool) {
        if let resolverError = error as? ResolverError, resolverError == .previewOnly {
            return (previewOnlyFailureMessage, false)
        }
        if let xmError = error as? XimalayaError {
            return (xmError.localizedDescription, false)
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return ("网络连接不可用，无法加载音频，请检查网络后重试。", false)
            case .timedOut:
                return ("音频加载超时，请稍后再试或切换音源。", false)
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return ("无法连接音频服务器，请稍后再试或切换音源。", false)
            case .cannotDecodeContentData, .cannotDecodeRawData, .cannotParseResponse:
                return ("音频格式或响应异常，暂时无法播放，请切换音源重试。", false)
            default:
                break
            }
        }
        if isResolutionFailure && !hasCustomSources {
            return (noCustomSourcePrompt, true)
        }
        if isResolutionFailure {
            return (allSourcesFailedMessage, false)
        }
        return (genericPlaybackFailureMessage, false)
    }

    /// 安全将非负秒数转换为 Int，避免 NaN / Infinity 触发 Swift 运行时陷阱。
    nonisolated static func safeNonNegativeRoundedSeconds(_ value: TimeInterval) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return Int(exactly: value.rounded()) ?? Int.max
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
    private struct PendingSourceSwitch {
        let songId: String
        let requested: FixedAudioSource
        let generation: UUID
    }
    private var pendingSourceSwitch: PendingSourceSwitch?
    /// DLNA 投屏读取当前已解析音频（原样转发用）。
    var currentResolvedAudio: ResolvedAudio? { playingAudio }
    /// Load generation of the current song. DLNA auto-next waits on this
    /// (not songID) so repeat-one / same-song replays are detected too.
    var loadGeneration: UUID { generation }
    /// Local playback intent, unaffected by the cast display state below.
    var wantsLocalPlayback: Bool { wantsPlayback }
    /// True while DLNA casting drives the displayed position/state. The
    /// local AVPlayer stays paused; isPlaying/currentTime/duration mirror
    /// the renderer (fed by DlnaCastManager polling) so the player UI,
    /// lyrics sweep and Now Playing follow the TV/speaker, not the phone.
    private(set) var isCastDisplayActive = false
    /// Rate for display interpolation: the renderer always plays at 1x.
    var displayPlaybackRate: Double { (isCastDisplayActive || lanManaged) ? 1.0 : Double(playbackRate) }
    private var attempts = PlaybackAttempts()
    private var ximalayaRefreshPolicy = XimalayaDirectRefreshPolicy()
    private var lastLoadedSong: Song?
    private var suppressResumeSaveForCurrentTrack = false
    private var localOnly = false
    private var initiatedByUser = true
    private var activeResourceLoader: CachingResourceLoaderDelegate?
    private let requestEpoch = PlaybackRequestEpoch()
    private var sawPreviewRejection = false
    private var itemPlaybackConfirmed = false
    private var itemReadyPreviewChecked = false
    private var itemPlaybackEpoch: UInt64 = 0
    private var itemInitialObservedTime: TimeInterval?

    private var reactiveSettingEnabled: Bool = BackgroundSettingsStore.shared.backdrop.reactiveEnabled
    private var wantsReactiveSampling = false
    private var audioTap: EchoAudioTap?
    private var tapCircuit = AudioTapCircuitState()
    private var deferPlayUntilReadyForTap = false
    private var tapMonitor: Task<Void, Never>?
    @Published private(set) var backgroundMotionReady = false

    private var effectiveReactiveSampling: Bool {
        !lanManaged && AudioTapLifecyclePolicy.shouldEnableSampling(
            reactiveSettingEnabled: reactiveSettingEnabled,
            uiSamplingWanted: wantsReactiveSampling,
            isPlaying: isPlaying,
            isDisabledForSong: tapCircuit.isDisabledForSong,
            isCasting: isCastDisplayActive || DlnaCastManager.shared.isCasting
        )
    }

    /// 播放页出现/消失仅门控采样布尔，绝不挂载/卸载 audioTap 或重建 audioMix。
    func setReactiveBackgroundActive(_ active: Bool) {
        wantsReactiveSampling = active
        audioTap?.samplingEnabled = effectiveReactiveSampling
    }

    private func handleBackdropModeChange(_ mode: PlayerBackdrop) {
        let wasEnabled = reactiveSettingEnabled
        reactiveSettingEnabled = mode.reactiveEnabled
        if !mode.reactiveEnabled {
            // 关闭律动设置时仅停采样，延迟卸载至切歌/停止，避免开关瞬间卡顿。
            audioTap?.samplingEnabled = false
            return
        }
        if let tap = audioTap {
            tap.samplingEnabled = effectiveReactiveSampling
            if canMonitorMix && player.timeControlStatus == .playing {
                startTapWatchdogIfNeeded()
            }
            return
        }
        // 用户在播放中途从关切换为开：若当前项已就绪，仅此次挂载一次常驻 Tap。
        if !wasEnabled,
           canMonitorMix,
           let item = player.currentItem,
           item.status == .readyToPlay,
           itemReadyPreviewChecked,
           pendingPosition == nil,
           shouldPreattachTap(for: playingAudio) {
            attachAudioTapIfNeeded(to: item)
            if player.timeControlStatus == .playing {
                startTapWatchdogIfNeeded()
            }
        }
    }

    private var canMonitorMix: Bool {
        wantsPlayback && !interrupted && !isCastDisplayActive && !DlnaCastManager.shared.isCasting
    }

    private func shouldPreattachTap(for audio: ResolvedAudio?) -> Bool {
        guard !lanManaged, let url = audio?.url else { return false }
        return AudioTapLifecyclePolicy.shouldPreattachTap(
            reactiveSettingEnabled: reactiveSettingEnabled,
            isDisabledForSong: tapCircuit.isDisabledForSong,
            isCasting: isCastDisplayActive || DlnaCastManager.shared.isCasting,
            isPlaylistURL: url.isAudioPlaylist
        )
    }

    private func removeAudioTap(preserveRate: Bool = false) {
        tapMonitor?.cancel()
        tapMonitor = nil
        guard let tap = audioTap else { return }
        tap.samplingEnabled = false
        audioTap = nil
        tap.detach()
        if preserveRate { restorePlaybackRateAfterAudioMixChange() }
    }

    private func restorePlaybackRateAfterAudioMixChange() {
        guard canMonitorMix, player.timeControlStatus == .playing,
              player.rate > 0,
              abs(player.rate - playbackRate) > 0.01 else { return }
        player.rate = playbackRate
        updateNowPlayingPlaybackState()
    }

    /// 在起播前（item 刚 readyToPlay、尚未 play 时）预挂常驻 Tap，整个播放项生命周期不因页面显隐卸载。
    private func attachAudioTapIfNeeded(to item: AVPlayerItem) {
        guard !lanManaged, audioTap == nil,
              !tapCircuit.isDisabledForSong,
              !isCastDisplayActive,
              !DlnaCastManager.shared.isCasting,
              item.status == .readyToPlay,
              let url = playingAudio?.url,
              !url.isAudioPlaylist else {
            return
        }
        guard let tap = EchoAudioTap(item: item) else {
            _ = tapCircuit.tripOnce()
            return
        }
        tap.samplingEnabled = effectiveReactiveSampling
        audioTap = tap
        restorePlaybackRateAfterAudioMixChange()
    }

    private func startTapWatchdogIfNeeded() {
        guard tapMonitor == nil,
              canMonitorMix,
              pendingPosition == nil,
              !tapCircuit.isDisabledForSong,
              let item = player.currentItem,
              let tap = audioTap,
              tap.isAttached(to: item) else {
            return
        }
        tapMonitor = Task { [weak self, weak item, weak tap] in
            var monitor = AudioTapWatchdog(
                position: item?.currentTime().seconds ?? 0,
                now: ProcessInfo.processInfo.systemUptime
            )
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                guard let item, let tap,
                      self.player.currentItem === item, self.audioTap === tap else {
                    return
                }
                guard self.canMonitorMix else {
                    self.tapMonitor = nil
                    return
                }
                let samplingActive = self.effectiveReactiveSampling
                switch monitor.check(
                    position: item.currentTime().seconds,
                    samples: tap.sampleCount,
                    failed: tap.failed,
                    samplingActive: samplingActive,
                    playing: self.player.timeControlStatus == .playing,
                    now: ProcessInfo.processInfo.systemUptime
                ) {
                case .keep:
                    continue
                case .detach:
                    guard self.tapCircuit.tripOnce() else {
                        self.tapMonitor = nil
                        return
                    }
                    tap.samplingEnabled = false
                    self.tapMonitor = nil
                    // 仅当 Tap 自身返回错误时卸载；若仅采样停更而音频正常播放，仅静默降级不重建 audioMix 避免卡顿。
                    if tap.failed {
                        self.removeAudioTap(preserveRate: true)
                    }
                    return
                case .retryWithoutTap:
                    self.tapMonitor = nil
                    self.handleItemPlaybackFailure(URLError(.timedOut))
                    return
                }
            }
        }
    }

    func backgroundAudioSample() -> (level: Float, beat: Float) {
        guard effectiveReactiveSampling, let tap = audioTap, !tap.failed else { return (0, 0) }
        return (tap.level * player.volume, tap.beat * player.volume)
    }

    func dismissPlaybackAlert() {
        playbackAlertMessage = nil
    }
    private var privateFMFetcher: (@Sendable () async -> [Song])?
    private var isRefillingFM = false
    /// 预加载续拉期间到达队尾（手动下一首/自然播完）的切歌请求，续拉完成后执行，避免丢失。
    private var pendingFMAdvance = false
    static let playbackRateKey = "playback.rate"
    static let supportedPlaybackRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    @Published var playbackRate: Float = {
        let stored = UserDefaults.standard.float(forKey: "playback.rate")
        return stored > 0 && stored.isFinite ? stored : 1.0
    }() {
        didSet {
            if lanManaged { playbackRate = oldValue; return }
            let valid = playbackRate > 0 && playbackRate.isFinite ? playbackRate : 1.0
            if valid != playbackRate {
                playbackRate = valid
                return
            }
            UserDefaults.standard.set(valid, forKey: Self.playbackRateKey)
            if wantsPlayback && !interrupted && player.currentItem != nil && player.timeControlStatus == .playing {
                player.rate = valid
                sampleLyrics()
            }
            updateNowPlayingPlaybackState()
        }
    }

    @Published var playMode = PlayMode.migrated(rawValue: UserDefaults.standard.string(forKey: "playback.mode")) {
        didSet {
            guard playMode != oldValue else { return }
            if lanManaged {
                guard !LanListenTogetherManager.shared.applying else { return }
                let selected = playMode
                playMode = oldValue
                // Avoid writing this @Published property recursively from the local host reply.
                DispatchQueue.main.async { _ = ListenTogetherCoordinator.shared.intercept(.mode(selected)) }
                return
            }
            guard ListenTogetherCoordinator.shared.permitLocalAction() else { playMode = oldValue; return }
            ListenTogetherCoordinator.shared.publish("PLAYBACK_MODE")
            UserDefaults.standard.set(playMode.rawValue, forKey: "playback.mode")
            history = ShuffleHistory()
            prefetchPlanner.invalidateShufflePlan()
            realignPrefetchIfNeeded(reason: .playModeChanged)
        }
    }
    static let lyricOffsetHalfSecondSteps = 5
    static let lyricOffsetStepRange = -600...600

    @Published private(set) var sleepTimer: SleepTimer?
    @Published private(set) var lyricOffsetSteps = 0
    private var manualLyricSourceOverride: LyricSourcePreference?
    @Published private(set) var lyricSourceKey: LyricOffsetSourceKey? {
        didSet { if oldValue != lyricSourceKey { rebuildLyricObservers() } }
    }
    @Published private(set) var lyricSourceLabel: String = ""
    @Published private(set) var lyricSourceStatus: LyricSourceStatus = .idle() {
        didSet {
            // 取词结束且无源歌词时，允许命中下载旁挂歌词对应的本地对齐。
            if nla.enabled && lyricSourceStatus.loadState == .empty && originalLyrics.isEmpty {
                nla.sourceChanged(self)
            }
        }
    }
    var lyricDefaultOffset: Double {
        lyricSourceKey.map { LyricDefaultOffsetStore.offset(for: $0) } ?? 0
    }
    var lyricOffset: Double {
        (lanLyricOffset ?? lyricDefaultOffset) + Double(lyricOffsetSteps) / 10.0
    }
    @Published var preferWordLyrics = UserDefaults.standard.object(forKey: "lyrics.words") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(preferWordLyrics, forKey: "lyrics.words")
            if let song = currentSong {
                fetchLyrics(for: song, sourceOverride: manualLyricSourceOverride, forceRefresh: false, notifyResult: false)
            }
        }
    }

    private let store = PlaybackStore()
    private var checkpointTime: Double = 0
    private var pendingPosition: Double?
    private var history = ShuffleHistory()
    private var timerObservation: AnyCancellable?

    @Published private(set) var moodChorusData: MoodChorusData?
    private var moodTask: Task<Void, Never>?
    let nla = NlaController()
    private(set) var originalLyrics: [LyricLine] = [] {
        didSet {
            lyrics = originalLyrics
            nla.sourceChanged(self)
        }
    }

    func displayAlignment(_ overlay: [LyricLine]?) {
        lyrics = overlay ?? originalLyrics
    }

    func alignmentSidecar(for key: String) -> URL? {
        guard originalLyrics.isEmpty, lyricSourceStatus.loadState == .empty,
              !LyricsOverrideStore.hasOverride(for: key) else { return nil }
        return downloadStore?.completedFileURL(for: key)?.deletingPathExtension().appendingPathExtension("lrc")
    }

    func alignmentAudio(for song: Song) -> NlaAudio {
        NlaAudio(song: song,
                 local: downloadStore?.localFileURL(for: song.id) ?? localMusicStore?.localFileURL(for: song),
                 playing: playingAudio,
                 quality: QualitySettings.effectivePlayQuality(isCellularOnly: NetworkPathObserver.shared.isCellularOnly).rawValue,
                 biliCookie: PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili),
                 inRoom: ListenTogetherCoordinator.shared.isInAnyRoom)
    }

    @Published private(set) var lyrics: [LyricLine] = [] {
        didSet { refreshMoodChorus(); rebuildLyricObservers() }
    }
    private(set) var currentLyricIndex: Int? {
        didSet { progress.update(currentLyricIndex: currentLyricIndex) }
    }

    var currentSong: Song? {
        guard let idx = currentIndex, queue.indices.contains(idx) else { return nil }
        return queue[idx]
    }

    private let player = AVPlayer()
    private var lanManaged = false
    private var lanGain: Float = 1
    private var lanLyricOffset: Double?
    private var lanTrackID: String?
    private var lanSeek: UUID?
    private var lanInitialAudio: (String, ResolvedAudio)?
    private var lanPreviousWait = true
    let lyricClock = LyricPlaybackClock()
    private var lyricSeekID: UUID?
    private var observedLyricOffset = 0.0
    private var timeObserver: Any?
    private var observations = Set<AnyCancellable>()
    private var itemObservations = Set<AnyCancellable>()
    private var targets: [(MPRemoteCommand, Any)] = []
    private var wantsPlayback = false
    private var interrupted = false
    private var recorded = false
    private var backgroundID = UIBackgroundTaskIdentifier.invalid
    private var generation = UUID()
    var canSeek: Bool {
        // While casting, seek routes to the renderer and does not need a
        // ready local item.
        if DlnaCastManager.shared.isCasting { return duration > 0 }
        return pendingPosition == nil && player.currentItem?.status == .readyToPlay && duration > 0
    }
    private var loadTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var prefetchPlanner = NextTrackAlignmentPlanner()
    private var prefetchTracker = PrefetchTargetTracker()
    private var currentItemUsedPrefetchedDirectURL = false
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var cachedArtwork: MPMediaItemArtwork?
    /// 真实出声分段统计追踪器（对齐安卓 PlaybackStatsTracker / PlaybackStatsOwner）
    private let statsTracker = PlaybackStatsTracker(
        readClearEpoch: {
            MainActor.assumeIsolated { PlayEventStore.shared.clearEpoch }
        }
    )
    /// 仅用于 1 秒起播确认后重置失败跳歌/探活计数，不参与统计时长。
    private var localPlayingSince: Date?
    private var statsProgressConfirmed = false

    private var metadataObservation: AnyCancellable?
    private var dislikesObservation: AnyCancellable?
    private weak var libraryStore: LibraryStore?
    private weak var downloadStore: DownloadStore?
    private weak var localMusicStore: LocalMusicStore?
    private let resolver = Resolver()
    private let lyricsClient = LyricsClient()

    init() {
        statsTracker.observeClearEpoch()
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        observeSession()
        configureRemoteCommands()
        observeTime()
        if let saved = store.restore() {
            queue = saved.queue
            currentIndex = saved.index
            currentTime = saved.time
            duration = currentSong?.duration ?? 0
            progress.update(currentTime: currentTime)
            progress.update(duration: duration)
            refreshMoodChorus()
            loadOffset()
        }
        NotificationCenter.default.publisher(for: BiliSubtitleLoader.accountChanged)
            .sink { [weak self] _ in
                guard let self, let song = self.currentSong, song.isBiliSubtitleEligible else { return }
                self.fetchLyrics(for: song, sourceOverride: self.manualLyricSourceOverride)
            }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkpoint() }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sampleLyrics() }
            .store(in: &observations)
        player.publisher(for: \.timeControlStatus)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncPlayback() }
            .store(in: &observations)
        BackgroundSettingsStore.shared.$backdrop
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in self?.handleBackdropModeChange(mode) }
            .store(in: &observations)
        NetworkPathObserver.shared.$isConnected
            .combineLatest(NetworkPathObserver.shared.$isOnWifi, NetworkPathObserver.shared.$isCellularOnly)
            .dropFirst()
            .removeDuplicates { lhs, rhs in
                lhs.0 == rhs.0 && lhs.1 == rhs.1 && lhs.2 == rhs.2
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.realignPrefetchIfNeeded(reason: .networkChanged) }
            .store(in: &observations)
        ListenTogetherManager.shared.$activeRoomId
            .map { $0 != nil }
            .combineLatest(ListenTogetherManager.shared.$enteringRoom)
            .map { $0 || $1 }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.handleExternalSessionStateChanged(active: active) }
            .store(in: &observations)
        LanListenTogetherManager.shared.$phase
            .map { $0 != .idle }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.handleExternalSessionStateChanged(active: active) }
            .store(in: &observations)
        DlnaCastManager.shared.$activeDevice
            .map { $0 != nil }
            .combineLatest(DlnaCastManager.shared.$isTransitioning, DlnaCastManager.shared.$stoppingCast)
            .map { $0 || $1 || $2 }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.handleExternalSessionStateChanged(active: active) }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: CacheBehaviorSettings.settingsChangedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.realignPrefetchIfNeeded(reason: .settingChanged) }
            .store(in: &observations)
    }

    deinit {
        skipNoticeTask?.cancel()
        playerToastTask?.cancel()
        moodTask?.cancel()
        tapMonitor?.cancel()
        audioTap?.detach()
        lyricClock.reset()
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
        dislikesObservation = store.$dislikes
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, EchoPlayerStorageKeys.isSkipDislikedEnabled else { return }
                self.realignPrefetchIfNeeded(reason: .queueChanged)
            }
    }

    func attachDownloadStore(_ store: DownloadStore) {
        self.downloadStore = store
    }

    /// 非订阅式查询已下载音频路径，供播放器菜单在不观察 DownloadStore 的情况下导出文件。
    func downloadedFileURL(for songId: String) -> URL? {
        guard DownloadQueuePlanner.isDownloadAllowed(forSongId: songId) else { return nil }
        return downloadStore?.localFileURL(for: songId)
    }

    func attachLocalMusicStore(_ store: LocalMusicStore) {
        self.localMusicStore = store
    }

    private func recordXimalayaResumePositionIfNeeded(for song: Song?, time: TimeInterval, duration: TimeInterval) {
        guard let song, song.platform == .ximalaya, !lanManaged, !ListenTogetherCoordinator.shared.isInAnyRoom else {
            return
        }
        let effectiveDuration = (duration.isFinite && duration > 0) ? duration : song.duration
        XimalayaResumePositionStore.shared.record(
            song: song,
            position: time,
            duration: effectiveDuration
        )
    }

    private func checkpoint(recordResume: Bool = true) {
        persistStatsSnapshot(statsTracker.flushPeriodic())
        checkpointTime = currentTime
        if recordResume && !suppressResumeSaveForCurrentTrack {
            recordXimalayaResumePositionIfNeeded(for: currentSong, time: currentTime, duration: duration)
        }
        if lanManaged && !LanListenTogetherManager.shared.hosting { return }
        store.saveCursor(currentSong.map { PlaybackCursor(songID: $0.id, seconds: currentTime) })
    }

    /// 统计清空时同步清空代次，丢弃跨清空边界的混合分段，避免旧时长/次数回流。
    func resetPlaySessionAfterStatsClear() {
        statsTracker.observeClearEpoch()
    }

    private func persistStatsSnapshot(_ snapshot: PlaybackStatsSnapshot?) {
        guard let snapshot else { return }
        PlayEventStore.shared.recordSegment(snapshot)
        if snapshot.playCountIncrement > 0 {
            libraryStore?.incrementPlayCount(for: snapshot.song, by: snapshot.playCountIncrement)
        }
    }

    func setSleepTimer(_ timer: SleepTimer?) {
        timerObservation = nil
        endOfQueueRemainingInShuffle = nil
        sleepTimer = timer
        player.volume = lanGain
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
            if lanManaged { LanListenTogetherManager.shared.leave() } else { pause() }
            return true
        }
        if player.volume != volume * lanGain { player.volume = volume * lanGain }
        return false
    }

    private func loadOffset() {
        guard let song = currentSong else { return }
        lyricOffsetSteps = max(
            Self.lyricOffsetStepRange.lowerBound,
            min(Self.lyricOffsetStepRange.upperBound, UserDefaults.standard.integer(forKey: "lyrics.offset." + song.id))
        )
    }

    /// 读取播放器实时时间（避免使用陈旧的 2Hz `currentTime` 导致调偏移后切行/扫光滞后）。
    func livePlaybackTime() -> TimeInterval {
        guard !isCastDisplayActive, lyricSeekID == nil,
              pendingPosition == nil,
              let item = player.currentItem,
              item.status == .readyToPlay else {
            return currentTime
        }
        let seconds = item.currentTime().seconds
        return (seconds.isFinite && seconds >= 0) ? seconds : currentTime
    }

    func setLyricOffset(_ steps: Int) {
        guard let song = currentSong else { return }
        let clamped = max(Self.lyricOffsetStepRange.lowerBound, min(Self.lyricOffsetStepRange.upperBound, steps))
        lyricOffsetSteps = clamped
        if lanLyricOffset == nil { UserDefaults.standard.set(clamped, forKey: "lyrics.offset." + song.id) }
        let live = livePlaybackTime()
        if live != currentTime { currentTime = live }
        rebuildLyricObservers()
    }

    func adjustLyricOffset(bySteps delta: Int) {
        setLyricOffset(lyricOffsetSteps + delta)
    }

    func refreshLyricOffset() {
        objectWillChange.send()
        let live = livePlaybackTime()
        if live != currentTime { currentTime = live }
        rebuildLyricObservers()
    }

    // MARK: - Playback Controls

    func play(song: Song, in newQueue: [Song]? = nil) {
        if ListenTogetherCoordinator.shared.intercept(.select(song, newQueue)) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        let replacedQueue = newQueue != nil && !(newQueue?.isEmpty ?? true)
        if let newQueue, !newQueue.isEmpty {
            isPrivateFMActive = false
            privateFMFetcher = nil
            pendingFMAdvance = false
            history = ShuffleHistory()
            prefetchPlanner.invalidateShufflePlan()
            var seen = Set<String>()
            queue = newQueue.filter { seen.insert($0.id).inserted }
            if let idx = queue.firstIndex(where: { $0.id == song.id }) {
                currentIndex = idx
            } else {
                queue.insert(song, at: 0)
                currentIndex = 0
            }
        } else if let idx = queue.firstIndex(where: { $0.id == song.id }) {
            prefetchPlanner.invalidateShufflePlan()
            currentIndex = idx
        } else {
            prefetchPlanner.invalidateShufflePlan()
            queue.append(song)
            currentIndex = queue.count - 1
        }
        store.saveQueue(queue)
        let trigger: PrefetchTriggerReason = replacedQueue ? .playlistChanged : .manualTrackSwitch
        if DlnaCastManager.shared.isCasting {
            // Resolve without local playback (no double audio), then cast.
            startCurrentSong(autoplay: false, prefetchTrigger: trigger)
            DlnaCastManager.shared.castResolvedCurrentSong(targetGeneration: generation)
        } else {
            startCurrentSong(prefetchTrigger: trigger)
        }
    }

    /// 007 私人FM连续播放模式：入队播放，播到末尾自动续拉
    func startPrivateFM(initialSongs: [Song], fetchMore: @escaping @Sendable () async -> [Song]) {
        if ListenTogetherCoordinator.shared.intercept(.unsupported) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        guard let first = initialSongs.first else { return }
        history = ShuffleHistory()
        prefetchPlanner.invalidateShufflePlan()
        var seen = Set<String>()
        queue = initialSongs.filter { seen.insert($0.id).inserted }
        currentIndex = queue.firstIndex(where: { $0.id == first.id }) ?? 0
        isPrivateFMActive = true
        privateFMFetcher = fetchMore
        pendingFMAdvance = false
        playMode = .sequence
        store.saveQueue(queue)
        if DlnaCastManager.shared.isCasting {
            startCurrentSong(autoplay: false, prefetchTrigger: .playlistChanged)
            DlnaCastManager.shared.castResolvedCurrentSong(targetGeneration: generation)
        } else {
            startCurrentSong(prefetchTrigger: .playlistChanged)
        }
        if queue.count <= 2 {
            refillPrivateFMIfNeeded(autoplayNext: false)
        }
    }

    private func refillPrivateFMIfNeeded(autoplayNext: Bool) {
        guard isPrivateFMActive, let fetcher = privateFMFetcher else { return }
        if isRefillingFM {
            if autoplayNext { pendingFMAdvance = true }
            return
        }
        isRefillingFM = true
        Task { @MainActor [weak self] in
            let fetched = await fetcher()
            guard let self else { return }
            self.isRefillingFM = false
            let shouldAdvance = autoplayNext || self.pendingFMAdvance
            self.pendingFMAdvance = false
            guard self.isPrivateFMActive else { return }
            var existing = Set(self.queue.map(\.id))
            let additions = fetched.filter { existing.insert($0.id).inserted }
            guard !additions.isEmpty else {
                if shouldAdvance { self.finishPaused() }
                return
            }
            let previousEnd = self.queue.count
            self.queue.append(contentsOf: additions)
            self.store.saveQueue(self.queue)
            ListenTogetherCoordinator.shared.publish("SET_QUEUE")
            guard shouldAdvance else {
                self.realignPrefetchIfNeeded(reason: .queueChanged)
                return
            }
            // 跳过不喜欢：只在新追加区间内找第一首可播，全部被排除则再续拉一批。
            let excluded = self.excludedDislikedIds
            guard let target = (previousEnd..<self.queue.count).first(where: {
                !excluded.contains(self.queue[$0].id)
            }) else {
                self.refillPrivateFMIfNeeded(autoplayNext: true)
                return
            }
            self.currentIndex = target
            if DlnaCastManager.shared.isCasting {
                self.startCurrentSong(autoplay: false, userInitiated: false, prefetchTrigger: .trackAdvanced)
                DlnaCastManager.shared.castResolvedCurrentSong(targetGeneration: self.generation)
            } else {
                self.startCurrentSong(userInitiated: false, prefetchTrigger: .trackAdvanced)
            }
        }
    }

    func moveQueue(from offsets: IndexSet, to destination: Int) {
        guard validSongListEdit(count: queue.count, offsets: offsets, destination: destination) else { return }
        if ListenTogetherCoordinator.shared.intercept(.move(offsets, destination)) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        guard let id = currentSong?.id else { return }
        queue.move(fromOffsets: offsets, toOffset: destination)
        currentIndex = queue.firstIndex { $0.id == id }
        store.saveQueue(queue)
        ListenTogetherCoordinator.shared.publish("SET_QUEUE")
        realignPrefetchIfNeeded(reason: .queueChanged)
    }

    func clearQueueKeepingCurrent() {
        if ListenTogetherCoordinator.shared.intercept(.clear) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        guard let song = currentSong else { return }
        queue = [song]
        currentIndex = 0
        history = ShuffleHistory()
        prefetchPlanner.invalidateShufflePlan()
        store.saveQueue(queue)
        ListenTogetherCoordinator.shared.publish("SET_QUEUE")
        realignPrefetchIfNeeded(reason: .queueChanged)
    }

    func enqueue(_ song: Song, next: Bool) {
        if ListenTogetherCoordinator.shared.intercept(.enqueue(song, next)) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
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
        if next && playMode == .shuffle {
            prefetchPlanner.pinShuffleNext(songId: song.id)
        }
        store.saveQueue(queue)
        ListenTogetherCoordinator.shared.publish("SET_QUEUE")
        realignPrefetchIfNeeded(reason: .queueChanged)
    }

    func togglePlayPause() {
        if ListenTogetherCoordinator.shared.intercept(.toggle) { return }
        guard currentSong != nil else { return }
        EchoHaptics.impact(.light)
        if DlnaCastManager.shared.isCasting {
            Task { await DlnaCastManager.shared.togglePlayPause() }
            return
        }
        if wantsPlayback {
            pause()
        } else {
            resume()
        }
    }

    /// Pauses playback; while casting this pauses the renderer, not the
    /// (already paused) local player. Internal local-only paths use
    /// pauseLocal() so interruptions/failures never pause the TV.
    func pause() {
        if ListenTogetherCoordinator.shared.intercept(.pause) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        if DlnaCastManager.shared.isCasting {
            Task { await DlnaCastManager.shared.pauseRemote() }
            return
        }
        pauseLocal()
        ListenTogetherCoordinator.shared.publish("PAUSE")
    }

    func pauseLocal() {
        if awaitingProbe {
            // 只取消本次等待，其他入口可能正在共享同一轮探活。
            loadTask?.cancel()
            loadTask = nil
            awaitingProbe = false
            pendingPosition = nil
            skipNotice = nil
        }
        wantsPlayback = false
        player.pause()
        // 暂停不卸载 audioTap，仅停监控并关闭采样门控，恢复播放时无重建 audioMix 卡顿。
        tapMonitor?.cancel()
        tapMonitor = nil
        audioTap?.samplingEnabled = false
        endBackgroundTime()
        if isCastDisplayActive {
            // Keep mirroring the renderer; syncPlayback would overwrite the
            // displayed state with the paused local player's.
            checkpoint()
            return
        }
        syncPlayback()
        checkpoint()
    }

    /// Resumes playback; while casting this resumes the renderer.
    func resume() {
        if ListenTogetherCoordinator.shared.intercept(.play) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        if DlnaCastManager.shared.isCasting {
            Task { await DlnaCastManager.shared.playRemote() }
            return
        }
        resumeLocal()
        ListenTogetherCoordinator.shared.publish("PLAY")
    }

    func resumeLocal() {
        guard !lanManaged else { return }
        guard let song = currentSong else { return }
        wantsPlayback = true
        guard !interrupted, !checkDeadline() else { return }
        // 中断期间探活已完成，先重建播放项，才能恢复 pendingPosition。
        if awaitingProbe, loadTask == nil {
            retryAfterProbe(song)
            return
        }
        guard pendingPosition == nil else { return }
        if deferPlayUntilReadyForTap, player.currentItem != nil {
            isLoading = true
            return
        }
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
            // 暂停时开启律动、投屏结束回到已就绪的本地项，都不会再收到 ready 通知。
            if let item = player.currentItem, shouldPreattachTap(for: playingAudio) {
                attachAudioTapIfNeeded(to: item)
            }
            player.play()
            player.rate = playbackRate
            syncPlayback()
        } catch {
            fail(error, stage: .session)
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

    nonisolated static func shouldUsePlaybackCache(bypassCache: Bool, hasManualPin: Bool) -> Bool {
        !bypassCache && !hasManualPin
    }

    func switchAudioSource(to source: FixedAudioSource) {
        if ListenTogetherCoordinator.shared.intercept(.unsupported) { return }
        guard let song = currentSong else { return }
        if localMusicStore?.localFileURL(for: song) != nil {
            showPlayerToast(SourceSwitchOutcome.unsupported(reason: "本地音乐不支持切换在线音源").toastMessage)
            return
        }
        if song.platform == .bilibili || song.platform == .ximalaya {
            showPlayerToast(SourceSwitchOutcome.unsupported(reason: "\(song.platform.displayName)音频仅支持原平台直链").toastMessage)
            return
        }
        if source == .direct && !Resolver.supportsDirectPlayback(for: song.platform) {
            let outcome = SourceSwitchOutcome.failure(requested: source, error: nil, songPlatform: song.platform)
            showPlayerToast(outcome.toastMessage)
            return
        }

        let targetPosition = max(0, livePlaybackTime())
        let shouldAutoplay = isCastDisplayActive ? isPlaying : wantsPlayback
        FixedAudioSourceStore.set(source, for: song)
        CrossPlatformNegativeCache.shared.invalidate(for: song)

        if DlnaCastManager.shared.isCasting {
            startCurrentSong(
                autoplay: false,
                position: targetPosition,
                bypassCache: true,
                preserveLyrics: true,
                invalidateAudioCache: true
            )
            pendingSourceSwitch = PendingSourceSwitch(
                songId: song.id,
                requested: source,
                generation: generation
            )
            DlnaCastManager.shared.castResolvedCurrentSong(
                targetGeneration: generation,
                startPosition: targetPosition,
                restoreWasPlaying: shouldAutoplay
            )
        } else {
            startCurrentSong(
                autoplay: shouldAutoplay,
                position: targetPosition,
                bypassCache: true,
                preserveLyrics: true,
                invalidateAudioCache: true
            )
            pendingSourceSwitch = PendingSourceSwitch(
                songId: song.id,
                requested: source,
                generation: generation
            )
        }
    }

    func replayCurrentSong(
        bypassCache: Bool = true,
        preservePosition: Bool = false,
        preservePlayState: Bool = false
    ) {
        if ListenTogetherCoordinator.shared.intercept(.unsupported) { return }
        guard currentSong != nil else { return }
        guard (preservePosition && preservePlayState) || ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        let targetPosition = preservePosition ? max(0, livePlaybackTime()) : 0
        let shouldAutoplay = preservePlayState ? (isCastDisplayActive ? isPlaying : wantsPlayback) : true
        if DlnaCastManager.shared.isCasting {
            if bypassCache {
                startCurrentSong(
                    autoplay: false,
                    position: targetPosition,
                    bypassCache: true,
                    preserveLyrics: preservePosition,
                    invalidateAudioCache: true
                )
                DlnaCastManager.shared.castResolvedCurrentSong(
                    targetGeneration: generation,
                    startPosition: targetPosition,
                    restoreWasPlaying: shouldAutoplay
                )
            } else {
                Task { await DlnaCastManager.shared.recastCurrent(startPosition: targetPosition) }
            }
            return
        }
        startCurrentSong(
            autoplay: shouldAutoplay,
            position: targetPosition,
            bypassCache: bypassCache,
            preserveLyrics: preservePosition,
            invalidateAudioCache: bypassCache
        )
    }

    func next() {
        if ListenTogetherCoordinator.shared.intercept(.next) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        EchoHaptics.impact(.light)
        if DlnaCastManager.shared.isCasting {
            Task { await DlnaCastManager.shared.castNext() }
            return
        }
        advance(natural: false)
    }

    /// Moves to the successor. With autoplay:false the next song only
    /// resolves (local player stays paused) — the DLNA auto-next path.
    /// Returns true when a successor was started or an FM refill that will
    /// start one is in flight; false at queue end.
    @discardableResult
    private func advance(natural: Bool, autoplay: Bool = true) -> Bool {
        guard let current = currentIndex, let song = currentSong else { return false }
        let excluded = excludedDislikedIds
        // 私人 FM 在顺序模式下不回绕重播队首，播到队尾且无后续可播曲目时直接触发续拉。
        if isPrivateFMActive, playMode == .sequence,
           !hasPlayableAfter(in: queue, current: current, excluding: excluded) {
            refillPrivateFMIfNeeded(autoplayNext: true)
            return true
        }
        guard let index = prefetchPlanner.consumeNextIndexForAdvance(
            in: queue,
            current: current,
            mode: playMode,
            excluding: excluded
        ) else {
            if isPrivateFMActive {
                refillPrivateFMIfNeeded(autoplayNext: true)
                return true
            }
            if natural { finishPaused() }
            return false
        }
        if playMode == .shuffle { history.remember(song.id) }
        currentIndex = index
        let trigger: PrefetchTriggerReason = natural ? .trackAdvanced : .manualTrackSwitch
        startCurrentSong(autoplay: autoplay, userInitiated: !natural, prefetchTrigger: trigger)
        if isPrivateFMActive && index >= queue.count - 2 {
            refillPrivateFMIfNeeded(autoplayNext: false)
        }
        return true
    }

    private func finishPaused() {
        pauseLocal()
        if isCastDisplayActive {
            updateCastDisplay(position: 0, duration: duration, playing: false)
        } else {
            seekLocal(to: 0)
        }
    }

    func previous() {
        if ListenTogetherCoordinator.shared.intercept(.previous) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        EchoHaptics.impact(.light)
        if DlnaCastManager.shared.isCasting {
            Task { await DlnaCastManager.shared.castPrevious() }
            return
        }
        retreat(autoplay: true)
    }

    @discardableResult
    private func retreat(autoplay: Bool) -> Bool {
        guard let current = currentIndex, let song = currentSong else { return false }
        let excluded = excludedDislikedIds
        prefetchPlanner.invalidateShufflePlan()
        if playMode == .shuffle, let index = history.previous(in: queue, current: song.id, excluding: excluded) {
            currentIndex = index
            startCurrentSong(autoplay: autoplay, prefetchTrigger: .manualTrackSwitch)
            return true
        }
        for distance in 1...queue.count {
            let index = (current + queue.count - distance) % queue.count
            if !excluded.contains(queue[index].id) {
                currentIndex = index
                startCurrentSong(autoplay: autoplay, prefetchTrigger: .manualTrackSwitch)
                return true
            }
        }
        return false
    }

    // MARK: - DLNA cast integration

    /// Outcome of a renderer track-end, mirroring the local
    /// AVPlayerItemDidPlayToEndTime logic (sleep timer, repeat-one,
    /// queue end) but resolving the next song without local playback.
    enum CastAdvanceOutcome {
        /// Repeat-one: re-cast the same resolved stream from 0.
        case recastCurrent
        /// A successor is resolving; wait for this exact load generation.
        case resolvingTarget(UUID)
        /// FM refill pending; wait for any generation after this one.
        case resolvingAfter(UUID)
        /// Queue ended / sleep timer fired: casting should stop.
        case finished
    }

    func advanceAfterCastTrackEnd() -> CastAdvanceOutcome {
        persistStatsSnapshot(statsTracker.onTrackEnded())
        if checkDeadline() { return .finished }
        if let timer = sleepTimer {
            switch timer {
            case .tracks:
                sleepTimer = timer.afterNaturalEnd
                if sleepTimer == nil {
                    finishPaused()
                    return .finished
                }
            case .endOfQueue:
                let excluded = excludedDislikedIds
                if playMode == .shuffle {
                    let remaining = (endOfQueueRemainingInShuffle ?? max(1, queue.filter { !excluded.contains($0.id) }.count)) - 1
                    if remaining <= 0 {
                        setSleepTimer(nil)
                        finishPaused()
                        return .finished
                    }
                    endOfQueueRemainingInShuffle = remaining
                } else {
                    let hasNextInQueue = currentIndex.map { current in
                        hasPlayableAfter(in: queue, current: current, excluding: excluded)
                    } ?? false
                    if !hasNextInQueue {
                        setSleepTimer(nil)
                        finishPaused()
                        return .finished
                    }
                }
            case .deadline:
                break
            }
        }
        if playMode == .repeatOne, let song = currentSong,
           (!EchoPlayerStorageKeys.isSkipDislikedEnabled || libraryStore?.isDisliked(song) != true) {
            return .recastCurrent
        }
        let before = generation
        guard advance(natural: true, autoplay: false) else { return .finished }
        return generation == before ? .resolvingAfter(before) : .resolvingTarget(generation)
    }

    /// Manual next while casting: successor resolves, local stays paused.
    func advanceManuallyForCast() -> CastAdvanceOutcome {
        let before = generation
        guard advance(natural: false, autoplay: false) else { return .finished }
        return generation == before ? .resolvingAfter(before) : .resolvingTarget(generation)
    }

    /// Manual previous while casting: predecessor resolves, local paused.
    func retreatForCast() -> CastAdvanceOutcome {
        guard retreat(autoplay: false) else { return .finished }
        return .resolvingTarget(generation)
    }

    /// Pauses the local player before the renderer starts (no double
    /// audio), preserving the cast display state during a re-cast.
    func pauseLocalForCast() {
        pauseLocal()
    }

    /// Starts mirroring renderer state in the player UI.
    func beginCastDisplay(position: TimeInterval, duration: TimeInterval, playing: Bool) {
        removeAudioTap()
        backgroundMotionReady = false
        isCastDisplayActive = true
        isLoading = false
        if duration > 0, duration.isFinite { self.duration = duration }
        if position.isFinite { currentTime = max(0, position) }
        setCastDisplayPlaying(playing)
        lyricClock.anchorRenderer(currentTime, playing: playing)
        rebuildLyricObservers()
        if !recorded, let song = currentSong {
            recorded = true
            libraryStore?.recordRecentlyPlayed(song)
        }
        if let song = currentSong {
            persistStatsSnapshot(statsTracker.onSongChanged(song))
            persistStatsSnapshot(statsTracker.onEnginePlayingChanged(isPlaying: playing, progressConfirmed: true))
        }
        // DLNA 投屏期间不预取下一首，取消任何遗留预取任务。
        cancelActivePrefetch(reason: .trackAdvanced)
        updateNowPlayingPlaybackState()
    }

    /// Renderer poll feed: position/duration/state without touching the
    /// local AVPlayer. Lyrics follow the renderer clock at 1x.
    func updateCastDisplay(position: TimeInterval?, duration: TimeInterval, playing: Bool) {
        guard isCastDisplayActive else { return }
        if duration > 0, duration.isFinite, self.duration != duration {
            self.duration = duration
        }
        let changed = isPlaying != playing
        guard let position = lyricClock.rendererPosition(position, stateChanged: changed) else { return }
        if position != currentTime, (!playing || abs(position - currentTime) >= 0.2) {
            currentTime = max(0, position)
            if abs(position - checkpointTime) >= 30 { checkpoint() }
        }
        setCastDisplayPlaying(playing)
        persistStatsSnapshot(statsTracker.onPlaybackProgress(position: position, duration: self.duration > 0 ? self.duration : nil))
        if statsTracker.shouldFlushPeriodically() {
            persistStatsSnapshot(statsTracker.flushPeriodic())
        }
        lyricClock.anchorRenderer(position, playing: playing)
        if changed { rebuildLyricObservers() } else { sampleLyrics() }
        updateNowPlayingPlaybackState()
    }

    private func setCastDisplayPlaying(_ playing: Bool) {
        if isPlaying != playing { isPlaying = playing }
        persistStatsSnapshot(statsTracker.onEnginePlayingChanged(isPlaying: playing, progressConfirmed: true))
    }

    func endCastDisplay() {
        guard isCastDisplayActive else { return }
        isCastDisplayActive = false
        isLoading = false
        setCastDisplayPlaying(false)
        rebuildLyricObservers()
        updateNowPlayingPlaybackState()
    }

    /// Resumes local playback at the renderer position after stopCast.
    /// Handles a not-yet-ready local item (song resolved for casting only)
    /// via the pending-position path instead of playing from 0.
    func resumeLocalAfterCast(position: TimeInterval) {
        endCastDisplay()
        let target = position.isFinite ? max(0, position) : 0
        if canSeek {
            seekLocal(to: target)
            resumeLocal()
        } else if let item = player.currentItem {
            pendingPosition = target
            currentTime = target
            wantsPlayback = true
            isLoading = true
            sampleLyrics()
            // An already-ready cast-only item may still lack a duration.
            if item.status == .readyToPlay {
                seekPendingPosition(target, on: item)
            }
        } else {
            startCurrentSong(autoplay: true, position: target)
        }
    }

    /// Seeks; while casting this seeks the renderer.
    func seek(to time: TimeInterval) {
        if ListenTogetherCoordinator.shared.intercept(.seek(time)) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        if DlnaCastManager.shared.isCasting {
            guard time.isFinite else { return }
            statsTracker.onManualSeek(to: max(0, time))
            Task { await DlnaCastManager.shared.seek(to: time) }
            return
        }
        guard time.isFinite else { return }
        seekLocal(to: time)
        ListenTogetherCoordinator.shared.publish("SEEK", position: time)
    }

    func seekLocal(to time: TimeInterval) {
        guard !isCastDisplayActive, canSeek, time.isFinite, let item = player.currentItem else { return }
        seekReadyItem(item, to: max(0, min(time, duration)))
        checkpoint()
        updateNowPlayingPlaybackState()
    }

    private func seekPendingPosition(_ position: Double, on item: AVPlayerItem) {
        let length = item.duration.seconds
        let target = length.isFinite && length > 0 && position >= length ? 0 : position
        seekReadyItem(item, to: target, restoring: position)
    }

    // The item alone cannot distinguish two seeks on the same track.
    private func seekReadyItem(_ item: AVPlayerItem, to target: Double, restoring: Double? = nil,
                               repeatTrack: Bool = false) {
        let safeTarget = target.isFinite ? max(0, target) : 0
        if !repeatTrack {
            statsTracker.onManualSeek(to: safeTarget)
        }
        itemInitialObservedTime = nil
        let seekID = UUID()
        lyricSeekID = seekID
        if !isCastDisplayActive {
            currentTime = safeTarget
            lyricClock.anchor(safeTarget, rate: 0)
            updateCurrentLyricIndex(for: safeTarget)
        }
        let time = CMTime(seconds: safeTarget, preferredTimescale: LyricTimeline.timescale)
        item.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
            Task { @MainActor in
                guard let self, self.lyricSeekID == seekID, let item, self.player.currentItem === item else { return }
                self.lyricSeekID = nil
                self.pendingPosition = LTWSync.pendingAfterSeek(self.pendingPosition, completed: restoring)
                if let latest = self.pendingPosition, self.duration > 0, item.status == .readyToPlay {
                    self.seekPendingPosition(latest, on: item)
                    return
                }
                guard !self.isCastDisplayActive else { return }
                self.currentTime = self.livePlaybackTime()
                self.syncPlayback()
                if (restoring != nil || (repeatTrack && finished)), self.wantsPlayback, self.player.currentItem === item {
                    self.resumeLocal()
                }
            }
        }
    }

    func removeFromQueue(at offsets: IndexSet) {
        guard validSongListEdit(count: queue.count, offsets: offsets) else { return }
        if ListenTogetherCoordinator.shared.intercept(.remove(offsets)) { return }
        guard ListenTogetherCoordinator.shared.permitLocalAction() else { return }
        var replacingTrack = false
        defer {
            store.saveQueue(queue)
            if !replacingTrack { ListenTogetherCoordinator.shared.publish("SET_QUEUE") }
        }
        guard let currentId = currentSong?.id else {
            queue.remove(atOffsets: offsets)
            return
        }
        queue.remove(atOffsets: offsets)
        if let newIdx = queue.firstIndex(where: { $0.id == currentId }) {
            currentIndex = newIdx
            realignPrefetchIfNeeded(reason: .queueChanged)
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
            replacingTrack = true
            prefetchPlanner.invalidateShufflePlan()
            currentIndex = index
            if DlnaCastManager.shared.isCasting {
                startCurrentSong(autoplay: false, userInitiated: false, prefetchTrigger: .queueChanged)
                DlnaCastManager.shared.castResolvedCurrentSong(targetGeneration: generation)
            } else {
                startCurrentSong(autoplay: wantsPlayback, userInitiated: wantsPlayback, prefetchTrigger: .queueChanged)
            }
        }
    }

    private func clearPlayerItem() {
        lyricClock.reset()
        lyricSeekID = nil
        player.replaceCurrentItem(with: nil)
        if isCastDisplayActive { rebuildLyricObservers() } else { sampleLyrics() }
    }

    private func resetItem() {
        if !suppressResumeSaveForCurrentTrack, let prev = lastLoadedSong {
            recordXimalayaResumePositionIfNeeded(for: prev, time: currentTime, duration: duration)
        }
        suppressResumeSaveForCurrentTrack = false
        player.pause()
        removeAudioTap()
        moodTask?.cancel()
        moodChorusData = nil
        deferPlayUntilReadyForTap = false
        persistStatsSnapshot(statsTracker.onEnginePlayingChanged(isPlaying: false, progressConfirmed: false))
        localPlayingSince = nil
        statsProgressConfirmed = false
        pendingPosition = nil
        pendingSourceSwitch = nil
        probeRetry.reset()
        if awaitingProbe { skipNotice = nil }
        awaitingProbe = false
        generation = UUID()
        let nextEpoch = requestEpoch.advance()
        sawPreviewRejection = false
        itemPlaybackConfirmed = false
        itemReadyPreviewChecked = false
        itemPlaybackEpoch = nextEpoch
        itemInitialObservedTime = nil
        backgroundMotionReady = false
        endBackgroundTime()
        loadTask?.cancel()
        loadTask = nil
        cancelActivePrefetch(reason: nil)
        currentItemUsedPrefetchedDirectURL = false
        lyricsTask?.cancel()
        artworkTask?.cancel()
        cachedArtwork = nil
        itemObservations.removeAll()
        playingAudio = nil
        attempts = PlaybackAttempts()
        ximalayaRefreshPolicy.reset()
        lastLoadedSong = nil
        localOnly = false
        activeResourceLoader?.cancel()
        activeResourceLoader = nil
        clearPlayerItem()
        if !isCastDisplayActive { isPlaying = false }
        isLoading = false
        recorded = false
        errorMessage = nil
    }

    func stop() {
        if lanManaged { LanListenTogetherManager.shared.leave() }
        if DlnaCastManager.shared.isCasting {
            Task { await DlnaCastManager.shared.stopCast(resumeLocal: false) }
        }
        endCastDisplay()
        setSleepTimer(nil)
        isPrivateFMActive = false
        privateFMFetcher = nil
        pendingFMAdvance = false
        history = ShuffleHistory()
        prefetchPlanner.invalidateShufflePlan()
        failureRun.reset()
        tapCircuit.reset(for: nil)
        skipNoticeTask?.cancel()
        skipNoticeTask = nil
        skipNotice = nil
        playerToastTask?.cancel()
        playerToastTask = nil
        playerToast = nil
        resetItem()
        persistStatsSnapshot(statsTracker.onSongChanged(nil))
        wantsPlayback = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        currentIndex = nil
        checkpoint()
        currentTime = 0
        duration = 0
        originalLyrics = []
        manualLyricSourceOverride = nil
        lyricSourceKey = nil
        lyricSourceLabel = ""
        lyricSourceStatus = .idle(preferred: LyricSourcePreference.current)
        currentLyricIndex = nil
        resolvedSourceName = nil
        updateNowPlayingPlaybackState()
    }

    func roomStreamURLs(for song: Song) async -> [URL] {
        let quality = QualitySettings.effectivePlayQuality(isCellularOnly: NetworkPathObserver.shared.isCellularOnly)
        guard let audio = try? await resolver.resolve(song, quality: quality.rawValue, mode: .prefetch,
                                                      isListenTogetherActive: true) else { return [] }
        return LTWMedia.candidates([audio.url] + audio.backupURLs)
    }

    func clearRoomQueue() {
        queue = []
        store.saveQueue(queue)
        stop()
    }

    // Remote changes use local transport methods so asynchronous AVPlayer callbacks
    // cannot turn a received play/pause/seek back into a member request.
    func applyRoom(queue songs: [Song], index: Int, mode: PlayMode, links: [URL],
                   restart: Bool, target: Double, playing: Bool) {
        guard songs.indices.contains(index) else { return }
        cancelActivePrefetch(reason: nil)
        prefetchPlanner.invalidateShufflePlan()
        let changed = currentSong?.id != songs[index].id
        if playMode != mode { playMode = mode }
        if queue.map(\.id) != songs.map(\.id) {
            var existing: [String: Song] = [:]
            for song in queue { existing[song.id] = song }
            queue = songs.map { existing[$0.id] ?? $0 }
            history = ShuffleHistory()
            store.saveQueue(queue)
        }
        currentIndex = index
        if ListenTogetherCoordinator.shared.isListener {
            isPrivateFMActive = false
            privateFMFetcher = nil
            pendingFMAdvance = false
        }
        if restart || (player.currentItem == nil && loadTask == nil) {
            startCurrentSong(autoplay: playing, position: target, userInitiated: false,
                             preserveLyrics: !changed, roomLinks: links)
            return
        }
        if LTWSync.shouldSeek(pendingPosition ?? currentTime, target) {
            if canSeek { seekLocal(to: target) }
            else {
                pendingPosition = target
                if let item = player.currentItem, item.status == .readyToPlay, duration > 0 {
                    // Supersede the previous seek. Its completion is ignored via lyricSeekID.
                    seekPendingPosition(target, on: item)
                }
            }
        }
        if playing != wantsPlayback {
            if playing { resumeLocal() } else { pauseLocal() }
        }
    }

    // MARK: - Internal Loading

    private func startCurrentSong(autoplay: Bool = true, position: Double = 0, bypassCache: Bool = false,
                                  userInitiated: Bool = true, afterFailure: Bool = false,
                                  preserveLyrics: Bool = false, invalidateAudioCache: Bool = false,
                                  roomLinks: [URL] = [],
                                  prefetchTrigger: PrefetchTriggerReason? = nil) {
        guard !lanManaged, let song = currentSong else { return }
        let previousArtwork = preserveLyrics ? cachedArtwork : nil
        tapCircuit.reset(for: song.id)
        if !afterFailure {
            failureRun.reset()
            skipNoticeTask?.cancel()
            skipNoticeTask = nil
            skipNotice = nil
        }
        resetItem()
        persistStatsSnapshot(statsTracker.onSongChanged(song))
        lastLoadedSong = song
        if let previousArtwork {
            cachedArtwork = previousArtwork
        }
        let isXimalaya = song.platform == .ximalaya
        let effectivePosition: Double
        if position > 0 {
            effectivePosition = position
        } else if isXimalaya,
                  !afterFailure,
                  roomLinks.isEmpty,
                  !ListenTogetherCoordinator.shared.isInAnyRoom,
                  let savedPos = XimalayaResumePositionStore.shared.resumePosition(for: song.platformId, duration: song.duration) {
            effectivePosition = savedPos
        } else {
            effectivePosition = 0
        }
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
        currentTime = effectivePosition
        if isCastDisplayActive { lyricClock.anchorRenderer(effectivePosition, playing: false) }
        // 此刻 duration 仍是上一首的，不在此记录续播，避免用旧时长误判接近结尾。
        checkpoint(recordResume: false)
        loadOffset()
        if preserveLyrics { rebuildLyricObservers() }
        if !preserveLyrics {
            originalLyrics = []
            manualLyricSourceOverride = nil
            lyricSourceKey = nil
            lyricSourceLabel = ""
            lyricSourceStatus = .loading(preferred: LyricSourcePreference.current, isManualOverride: false)
            currentLyricIndex = nil
        }
        duration = song.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        resolvedSourceName = nil

        updateNowPlayingPlaybackState()
        if !preserveLyrics || cachedArtwork == nil {
            fetchArtwork(for: song)
        }
        if !preserveLyrics {
            fetchLyrics(for: song)
        } else if lyricSourceStatus.loadState == .loading {
            // resetItem cancels any pending lyric fetch, including on an audio retry.
            fetchLyrics(for: song, sourceOverride: manualLyricSourceOverride)
        }

        initiatedByUser = userInitiated
        attempts = PlaybackAttempts(scriptCount: LxScriptStore.shared.scripts.count)
        ximalayaRefreshPolicy.reset()
        if effectivePosition > 0 { pendingPosition = effectivePosition }
        if !preserveLyrics { ListenTogetherCoordinator.shared.publish("SET_TRACK") }
        if let first = roomLinks.first {
            let headers = (song.platform == .bilibili || BiliStreamPolicy.isBiliStreamURL(first)) ? ["Referer": "https://www.bilibili.com/"] : [:]
            let shared = ResolvedAudio(url: first, sourceName: "房间共享音频", headers: headers,
                                       backupURLs: Array(roomLinks.dropFirst()))
            loadAudio(song, backup: shared, bypassLoader: true)
            return
        }
        let localURL = localMusicStore?.localFileURL(for: song)
        localOnly = localURL != nil
        let hasManualPin = FixedAudioSourceStore.source(for: song) != .auto
        let download = (isXimalaya || bypassCache || hasManualPin) ? nil : downloadStore?.localFileURL(for: song.id)
        loadAudio(
            song,
            download: download,
            local: localURL,
            // 缓存键不区分音源：固定音源时必须绕过播放缓存；喜马拉雅全关本地缓存与下载。
            useCache: !isXimalaya && Self.shouldUsePlaybackCache(bypassCache: bypassCache, hasManualPin: hasManualPin),
            bypassNegativeCache: bypassCache,
            invalidateAudioCache: invalidateAudioCache,
            logSwitchHit: !preserveLyrics,
            allowPrefetchedDirectURL: !bypassCache
        )
        if let prefetchTrigger, autoplay {
            realignPrefetchIfNeeded(reason: prefetchTrigger)
        }
    }

    private func loadAudio(_ song: Song, download: URL? = nil, local: URL? = nil,
                           useCache: Bool = false, backup: ResolvedAudio? = nil,
                           bypassNegativeCache: Bool = false, bypassLoader: Bool = false,
                           invalidateAudioCache: Bool = false,
                           logSwitchHit: Bool = false,
                           fromPrefetchedDirectURL: Bool = false,
                           allowPrefetchedDirectURL: Bool = false) {
        let quality = QualitySettings.effectivePlayQuality(isCellularOnly: NetworkPathObserver.shared.isCellularOnly).rawValue
        let currentFixedSource = FixedAudioSourceStore.source(for: song)
        let token = generation
        let epoch = requestEpoch.current
        let isListenTogether = ListenTogetherCoordinator.shared.isInAnyRoom
        itemPlaybackConfirmed = false
        itemReadyPreviewChecked = false
        itemPlaybackEpoch = epoch
        itemInitialObservedTime = nil
        backgroundMotionReady = false
        currentItemUsedPrefetchedDirectURL = false
        loadTask?.cancel()
        loadTask = Task { [weak self, resolver, attempts, epochTracker = requestEpoch] in
            do {
                if invalidateAudioCache {
                    await CacheStore.shared.remove(for: song)
                    await PrefetchedAudioStore.shared.invalidate(for: song)
                }
                let audio: ResolvedAudio
                var usedPrefetchedDirect = fromPrefetchedDirectURL
                var switchHitToLog: PrefetchSwitchHitType?
                if let backup {
                    audio = backup
                } else if song.platform != .ximalaya, let download {
                    audio = ResolvedAudio(url: download, sourceName: "已下载")
                } else if let local {
                    audio = ResolvedAudio(url: local, sourceName: "本地音乐")
                } else if song.platform != .ximalaya, useCache, let cached = await CacheStore.shared.cachedFileURL(for: song) {
                    audio = ResolvedAudio(url: cached, sourceName: "本地缓存")
                    await PrefetchedAudioStore.shared.invalidate(for: song)
                    if logSwitchHit {
                        switchHitToLog = .fullCache
                    }
                } else {
                    let canConsumePrefetch = allowPrefetchedDirectURL
                        && song.platform != .ximalaya
                        && !isListenTogether
                        && attempts.candidates.isEmpty
                        && attempts.urls.isEmpty
                    var prefetchedAudio: ResolvedAudio?
                    if canConsumePrefetch {
                        let lookup = await PrefetchedAudioStore.shared.consume(
                            for: song,
                            quality: quality,
                            fixedSource: currentFixedSource
                        )
                        switch lookup {
                        case .hit(let record, let ageSeconds):
                            prefetchedAudio = record.audio
                            usedPrefetchedDirect = true
                            if logSwitchHit {
                                switchHitToLog = .directURL(
                                    sourceName: record.audio.sourceName,
                                    layer: record.resolvedLayer,
                                    ageSeconds: Self.safeNonNegativeRoundedSeconds(ageSeconds),
                                    host: PrefetchLogFormatter.safeHost(for: record.audio.url)
                                )
                            }
                        case .expired(let record, let ageSeconds):
                            await CacheStore.shared.discardPartialAudio(for: record.cacheKey, remoteURL: record.audio.url)
                            if logSwitchHit {
                                switchHitToLog = .miss(reason: "expired_\(Self.safeNonNegativeRoundedSeconds(ageSeconds))s")
                            }
                        case .qualityChanged(let record):
                            await CacheStore.shared.discardPartialAudio(for: record.cacheKey, remoteURL: record.audio.url)
                            if logSwitchHit {
                                switchHitToLog = .miss(reason: "quality_changed")
                            }
                        case .sourceChanged(let record):
                            await CacheStore.shared.discardPartialAudio(for: record.cacheKey, remoteURL: record.audio.url)
                            if logSwitchHit {
                                switchHitToLog = .miss(reason: "source_changed")
                            }
                        case .miss:
                            if logSwitchHit {
                                switchHitToLog = .miss(reason: "not_prefetched")
                            }
                        }
                    }

                    if let prefetchedAudio {
                        audio = prefetchedAudio
                    } else {
                        audio = try await resolver.resolve(
                            song,
                            quality: quality,
                            excluding: attempts,
                            mode: .normal,
                            bypassNegativeCache: bypassNegativeCache,
                            isListenTogetherActive: isListenTogether,
                            isEpochCurrent: { epochTracker.isCurrent(epoch) }
                        )
                    }
                }
                guard !Task.isCancelled, let self, self.generation == token,
                      self.requestEpoch.isCurrent(epoch) else { return }
                if let switchHitToLog {
                    LogStore.shared.log(
                        PrefetchLogFormatter.switchHit(song: song, hit: switchHitToLog),
                        level: .info,
                        category: PrefetchLogFormatter.category
                    )
                }
                let key = !bypassLoader && song.platform != .ximalaya && CacheBehaviorSettings.streamCacheEnabled && !audio.url.isFileURL && !audio.url.isAudioPlaylist
                    ? AudioCacheKey.identityKey(for: song) : nil
                let requireConfirmation = !audio.url.isFileURL && song.platform != .bilibili
                let maybeItem = await self.makePlayerItem(
                    for: audio.url,
                    headers: audio.headers,
                    cacheKey: key,
                    requireCacheConfirmation: requireConfirmation,
                    expectedGeneration: token,
                    expectedEpoch: epoch
                )
                guard !Task.isCancelled, self.generation == token, self.requestEpoch.isCurrent(epoch) else { return }
                guard let item = maybeItem else {
                    self.loadTask = nil
                    self.fail(URLError(.cannotOpenFile), stage: .item)
                    return
                }
                self.loadTask = nil
                self.playingAudio = audio
                self.currentItemUsedPrefetchedDirectURL = usedPrefetchedDirect
                ListenTogetherManager.shared.onResolvedAudio()
                self.resolvedSourceName = audio.sourceName
                if let pending = self.pendingSourceSwitch,
                   pending.generation == token,
                   pending.songId == song.id {
                    self.pendingSourceSwitch = nil
                    let outcome = SourceSwitchOutcome.evaluate(requested: pending.requested, resolved: audio)
                    self.showPlayerToast(outcome.toastMessage)
                }
                // 律动开启时等待 item 刚 readyToPlay 即预挂 Tap 再起播，避免起播后二次重建 audioMix。
                self.deferPlayUntilReadyForTap = self.shouldPreattachTap(for: audio)
                self.player.replaceCurrentItem(with: item)
                self.rebuildLyricObservers()
                self.observeItem(item)
                if self.deferPlayUntilReadyForTap {
                    // 某些流只有收到 play 请求才继续准备。超时后放行普通播放，不在起播后补挂混音。
                    self.scheduleTapReadinessFallback(for: item)
                } else if self.wantsPlayback && self.pendingPosition == nil {
                    self.resumeLocal()
                }
            } catch {
                guard !Task.isCancelled, let self, self.generation == token,
                      self.requestEpoch.isCurrent(epoch) else { return }
                if let resolverError = error as? ResolverError {
                    if resolverError == .staleRequest { return }
                    if resolverError == .previewOnly { self.sawPreviewRejection = true }
                }
                self.fail(error, stage: .resolution)
            }
        }
    }

    private func handleExternalSessionStateChanged(active: Bool) {
        if active {
            cancelActivePrefetch(reason: .sessionModeChanged)
        } else {
            realignPrefetchIfNeeded(reason: .sessionModeChanged)
        }
    }

    private func notifyPrefetchGenerationAdvanced() {
        let gen = prefetchTracker.generation
        Task { await PrefetchedAudioStore.shared.markGenerationActive(gen) }
    }

    private func cancelActivePrefetch(reason: PrefetchTriggerReason?) {
        prefetchTask?.cancel()
        prefetchTask = nil
        let cancelled = prefetchTracker.cancelAll()
        notifyPrefetchGenerationAdvanced()
        if let cancelled, let reason {
            LogStore.shared.log(
                PrefetchLogFormatter.cancelled(
                    songId: cancelled.songId,
                    songTitle: cancelled.title,
                    reason: reason
                ),
                level: .debug,
                category: PrefetchLogFormatter.category
            )
        }
    }

    private func isPrefetchEnvironmentAllowed(generation: UInt64, expectedSongId: String) -> Bool {
        guard prefetchTracker.generation == generation,
              prefetchTracker.currentTarget?.songId == expectedSongId else {
            return false
        }
        guard wantsPlayback else { return false }
        let isListenTogether = lanManaged
            || ListenTogetherCoordinator.shared.isInAnyRoom
            || ListenTogetherManager.shared.enteringRoom
        let isDlnaCasting = isCastDisplayActive || DlnaCastManager.shared.occupiesPlayback
        guard CacheBehaviorSettings.prefetchNextEnabled,
              NetworkPathObserver.shared.isConnected,
              !isListenTogether,
              !isDlnaCasting else {
            return false
        }
        if CacheBehaviorSettings.prefetchWifiOnly {
            guard NetworkPathObserver.shared.isOnWifi && !NetworkPathObserver.shared.isCellularOnly else {
                return false
            }
        }
        return true
    }

    /// 058 后台预取下一首直链并预下载到缓存（支持队列变更重对准、失败完整竞速重试一次、直链保留与安全片段续用）
    private func realignPrefetchIfNeeded(reason: PrefetchTriggerReason) {
        let isListenTogether = lanManaged
            || ListenTogetherCoordinator.shared.isInAnyRoom
            || ListenTogetherManager.shared.enteringRoom
        let isDlnaCasting = isCastDisplayActive || DlnaCastManager.shared.occupiesPlayback
        let candidateNextSong: Song?
        if let current = currentIndex, queue.indices.contains(current), playMode != .repeatOne {
            let excluded = excludedDislikedIds
            if let nextIdx = prefetchPlanner.nextIndexForPrefetch(
                in: queue,
                current: current,
                mode: playMode,
                excluding: excluded
            ), queue.indices.contains(nextIdx) {
                candidateNextSong = queue[nextIdx]
            } else {
                candidateNextSong = nil
            }
        } else {
            candidateNextSong = nil
        }

        let isDownloaded = candidateNextSong.flatMap { downloadStore?.localFileURL(for: $0.id) } != nil
        let isLocal = candidateNextSong.flatMap { localMusicStore?.localFileURL(for: $0) } != nil
        let gateInput = PrefetchGateInput(
            prefetchEnabled: CacheBehaviorSettings.prefetchNextEnabled,
            wantsPlayback: wantsPlayback,
            wifiOnly: CacheBehaviorSettings.prefetchWifiOnly,
            isOnWifi: NetworkPathObserver.shared.isOnWifi,
            isCellularOnly: NetworkPathObserver.shared.isCellularOnly,
            isConnected: NetworkPathObserver.shared.isConnected,
            isListenTogether: isListenTogether,
            isDlnaCasting: isDlnaCasting,
            playMode: playMode,
            currentSongId: currentSong?.id,
            nextSong: candidateNextSong,
            isNextSongDownloaded: isDownloaded,
            isNextSongLocal: isLocal
        )

        let gateDecision = PrefetchGate.evaluate(gateInput)
        switch gateDecision {
        case .skip(let skipReason):
            let action = prefetchTracker.realign(to: nil, reason: reason)
            if case .cancelOnly(let prevId, let prevTitle) = action {
                prefetchTask?.cancel()
                prefetchTask = nil
                notifyPrefetchGenerationAdvanced()
                LogStore.shared.log(
                    PrefetchLogFormatter.cancelled(songId: prevId, songTitle: prevTitle, reason: reason),
                    level: .debug,
                    category: PrefetchLogFormatter.category
                )
            }
            if currentSong != nil {
                LogStore.shared.log(
                    PrefetchLogFormatter.skipped(target: candidateNextSong, trigger: reason, reason: skipReason),
                    level: .debug,
                    category: PrefetchLogFormatter.category
                )
            }
            return

        case .allow(let nextSong):
            let quality = QualitySettings.effectivePlayQuality(
                isCellularOnly: NetworkPathObserver.shared.isCellularOnly
            ).rawValue
            let fixedSource = FixedAudioSourceStore.source(for: nextSong)
            let signature = PrefetchTargetSignature(
                songId: nextSong.id,
                songTitle: nextSong.title,
                quality: quality,
                fixedSource: fixedSource
            )
            let action = prefetchTracker.realign(to: signature, reason: reason)
            switch action {
            case .noop, .keepCurrent:
                return
            case .cancelOnly(let prevId, let prevTitle):
                prefetchTask?.cancel()
                prefetchTask = nil
                notifyPrefetchGenerationAdvanced()
                LogStore.shared.log(
                    PrefetchLogFormatter.cancelled(songId: prevId, songTitle: prevTitle, reason: reason),
                    level: .debug,
                    category: PrefetchLogFormatter.category
                )
                return
            case .start(let targetGeneration, let prevId, let prevTitle):
                prefetchTask?.cancel()
                prefetchTask = nil
                notifyPrefetchGenerationAdvanced()
                if let prevId, let prevTitle {
                    LogStore.shared.log(
                        PrefetchLogFormatter.cancelled(songId: prevId, songTitle: prevTitle, reason: reason),
                        level: .debug,
                        category: PrefetchLogFormatter.category
                    )
                }
                startPrefetchTask(
                    for: nextSong,
                    trigger: reason,
                    quality: quality,
                    fixedSource: fixedSource,
                    targetGeneration: targetGeneration
                )
            }
        }
    }

    private struct PrefetchTaskContext: Sendable {
        let nextSong: Song
        let trigger: PrefetchTriggerReason
        let quality: String
        let fixedSource: FixedAudioSource
        let targetGeneration: UInt64
        let cacheKey: String
        let biliCookie: String?
        let taskID: UUID
        let storeEpoch: UInt64
    }

    private func startPrefetchTask(
        for nextSong: Song,
        trigger: PrefetchTriggerReason,
        quality: String,
        fixedSource: FixedAudioSource,
        targetGeneration: UInt64
    ) {
        let biliCookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili)
        let cacheKey = AudioCacheKey.identityKey(for: nextSong)
        let scriptCount = LxScriptStore.shared.scripts.count
        let taskID = UUID()
        LogStore.shared.log(
            PrefetchLogFormatter.started(song: nextSong, trigger: trigger, quality: quality),
            level: .info,
            category: PrefetchLogFormatter.category
        )

        // 按用户要求：预取不降优先级（不使用 utility/background QoS）、不人为延时、不限速。
        prefetchTask = Task.detached { [weak self, resolver] in
            await PrefetchedAudioStore.shared.markGenerationActive(targetGeneration)
            let storeEpoch = await PrefetchedAudioStore.shared.currentEpoch()
            let context = PrefetchTaskContext(
                nextSong: nextSong,
                trigger: trigger,
                quality: quality,
                fixedSource: fixedSource,
                targetGeneration: targetGeneration,
                cacheKey: cacheKey,
                biliCookie: biliCookie,
                taskID: taskID,
                storeEpoch: storeEpoch
            )
            await PlaybackActivityGate.shared.waitUntilIdle()

            let isCurrentAllowed: @Sendable () async -> Bool = { [weak self] in
                guard !Task.isCancelled, let player = self else { return false }
                return await MainActor.run {
                    player.isPrefetchEnvironmentAllowed(
                        generation: targetGeneration,
                        expectedSongId: nextSong.id
                    )
                }
            }
            let currentAllowsCellular: @Sendable () async -> Bool = {
                await MainActor.run { !CacheBehaviorSettings.prefetchWifiOnly }
            }

            guard await isCurrentAllowed() else { return }

            if await CacheStore.shared.cachedFileURL(for: nextSong) != nil {
                await MainActor.run { [weak self] in
                    self?.finishPrefetchOutcome(
                        context: context,
                        pass: nil,
                        audio: nil,
                        outcome: .alreadyCached
                    )
                }
                return
            }
            guard await isCurrentAllowed() else { return }

            let executionOutcome = await PrefetchRetryRunner.execute(
                compactResolve: {
                    try await Self.resolvePrefetchPass(
                        resolver: resolver,
                        context: context,
                        mode: .prefetch,
                        excluding: PlaybackAttempts(),
                        bypassNegativeCache: false,
                        isCurrentAllowed: isCurrentAllowed,
                        currentAllowsCellular: currentAllowsCellular
                    )
                },
                fullRaceResolve: { excluding in
                    try await Self.resolvePrefetchPass(
                        resolver: resolver,
                        context: context,
                        mode: .prefetchFull,
                        excluding: excluding,
                        bypassNegativeCache: true,
                        isCurrentAllowed: isCurrentAllowed,
                        currentAllowsCellular: currentAllowsCellular
                    )
                },
                downloadAndValidate: { resolved, pass in
                    await Self.storeAndDownloadPrefetchAudio(
                        resolved: resolved,
                        pass: pass,
                        context: context,
                        isCurrentAllowed: isCurrentAllowed,
                        currentAllowsCellular: currentAllowsCellular
                    )
                },
                isCurrent: isCurrentAllowed,
                scriptCount: scriptCount,
                onCompactFailed: { failedLayer, summary in
                    await MainActor.run {
                        LogStore.shared.log(
                            PrefetchLogFormatter.compactFailedRetrying(
                                song: nextSong,
                                trigger: trigger,
                                failedLayer: failedLayer,
                                errorSummary: summary
                            ),
                            level: .warning,
                            category: PrefetchLogFormatter.category
                        )
                    }
                }
            )

            switch executionOutcome {
            case .cancelled:
                return

            case .failed(let failedLayer, let errorSummary):
                await MainActor.run { [weak self] in
                    guard let self, self.prefetchTracker.generation == targetGeneration else { return }
                    self.prefetchTracker.markFinished(generation: targetGeneration, succeeded: false)
                    LogStore.shared.log(
                        PrefetchLogFormatter.resolveFailed(
                            song: nextSong,
                            trigger: trigger,
                            failedLayer: failedLayer,
                            errorSummary: errorSummary
                        ),
                        level: .warning,
                        category: PrefetchLogFormatter.category
                    )
                }

            case .completed(let resolved, let pass, let downloadOutcome):
                await MainActor.run { [weak self] in
                    self?.finishPrefetchOutcome(
                        context: context,
                        pass: pass,
                        audio: resolved,
                        outcome: downloadOutcome
                    )
                }
            }
        }
    }

    private nonisolated static func resolvePrefetchPass(
        resolver: Resolver,
        context: PrefetchTaskContext,
        mode: ResolveMode,
        excluding: PlaybackAttempts,
        bypassNegativeCache: Bool,
        isCurrentAllowed: @Sendable () async -> Bool,
        currentAllowsCellular: @Sendable () async -> Bool
    ) async throws -> ResolvedAudio {
        guard await isCurrentAllowed() else { throw CancellationError() }
        let allowsCellular = await currentAllowsCellular()
        return try await PrefetchNetworkPolicy.$allowsCellularAccess.withValue(allowsCellular) {
            try await resolver.resolve(
                context.nextSong,
                quality: context.quality,
                excluding: excluding,
                mode: mode,
                bypassNegativeCache: bypassNegativeCache,
                isListenTogetherActive: false
            )
        }
    }

    private nonisolated static func storeAndDownloadPrefetchAudio(
        resolved: ResolvedAudio,
        pass: PrefetchResolvePass,
        context: PrefetchTaskContext,
        isCurrentAllowed: @Sendable () async -> Bool,
        currentAllowsCellular: @Sendable () async -> Bool
    ) async -> PrefetchDownloadOutcome {
        guard await isCurrentAllowed() else { return .cancelled }
        let resolvedLayer = PrefetchLogFormatter.sourceLayer(for: resolved, platform: context.nextSong.platform)
        let record = PrefetchedAudioRecord(
            songId: context.nextSong.id,
            cacheKey: context.cacheKey,
            quality: context.quality,
            fixedSource: context.fixedSource,
            audio: resolved,
            resolvedAt: Date(),
            resolvedPass: pass,
            resolvedLayer: resolvedLayer,
            taskID: context.taskID,
            generation: context.targetGeneration,
            storeEpoch: context.storeEpoch
        )
        let stored = await PrefetchedAudioStore.shared.store(
            record,
            expectedEpoch: context.storeEpoch,
            requireLatestGeneration: true
        )
        guard stored else { return .cancelled }
        await MainActor.run {
            LogStore.shared.log(
                PrefetchLogFormatter.resolveSucceeded(
                    song: context.nextSong,
                    trigger: context.trigger,
                    pass: pass,
                    audio: resolved
                ),
                level: .info,
                category: PrefetchLogFormatter.category
            )
        }
        guard await isCurrentAllowed() else { return .cancelled }
        let allowsCellular = await currentAllowsCellular()
        let downloadOutcome = await CacheStore.shared.cacheRemoteAudio(
            songId: context.cacheKey,
            remoteURL: resolved.url,
            headers: resolved.headers,
            biliCookie: context.biliCookie,
            expectedDuration: context.nextSong.duration,
            allowsCellularAccess: allowsCellular
        )
        if downloadOutcome.shouldInvalidateDirectURL {
            await PrefetchedAudioStore.shared.invalidate(taskID: context.taskID, songId: context.nextSong.id)
        }
        return downloadOutcome
    }

    private func finishPrefetchOutcome(
        context: PrefetchTaskContext,
        pass: PrefetchResolvePass?,
        audio: ResolvedAudio?,
        outcome: PrefetchDownloadOutcome
    ) {
        let succeeded: Bool
        let logLevel: AppLogLevel
        switch outcome {
        case .cached, .alreadyCached:
            succeeded = true
            logLevel = .info
        case .partialReusable:
            succeeded = false
            logLevel = .info
        case .cancelled:
            return
        case .partialDiscarded, .rejectedPreview, .failed:
            succeeded = false
            logLevel = .warning
        }
        if prefetchTracker.generation == context.targetGeneration {
            prefetchTracker.markFinished(generation: context.targetGeneration, succeeded: succeeded)
        }
        LogStore.shared.log(
            PrefetchLogFormatter.cacheOutcome(
                song: context.nextSong,
                trigger: context.trigger,
                pass: pass,
                audio: audio,
                outcome: outcome
            ),
            level: logLevel,
            category: PrefetchLogFormatter.category
        )
    }

    private func endBackgroundTime() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    private func makePlayerItem(
        for url: URL,
        headers: [String: String],
        cacheKey: String? = nil,
        requireCacheConfirmation: Bool = false,
        expectedGeneration: UUID? = nil,
        expectedEpoch: UInt64? = nil
    ) async -> AVPlayerItem? {
        activeResourceLoader?.cancel()
        activeResourceLoader = nil

        let biliCookie = BiliStreamPolicy.isBiliStreamURL(url)
            ? PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili)
            : nil

        if let cacheKey, !url.isFileURL, let customURL = CachingResourceLoaderDelegate.customURL(from: url) {
            let effectiveHeaders = CacheStore.effectiveDownloadHeaders(for: url, baseHeaders: headers, biliCookie: biliCookie)
            if let leaseBundle = await CacheStore.shared.acquirePlaybackPartLease(for: cacheKey, remoteURL: url) {
                let stillCurrent = !Task.isCancelled
                    && (expectedGeneration == nil || generation == expectedGeneration)
                    && (expectedEpoch.map { requestEpoch.isCurrent($0) } ?? true)
                guard stillCurrent else {
                    await CacheStore.shared.releasePlaybackLease(leaseBundle.lease, deleteFile: true)
                    return nil
                }
                let loader = CachingResourceLoaderDelegate(
                    originalURL: url,
                    cacheKey: cacheKey,
                    headers: effectiveHeaders,
                    partFileURL: leaseBundle.lease.workingURL,
                    requireCacheConfirmation: requireCacheConfirmation,
                    verifiedPartial: leaseBundle.verifiedPartial,
                    partLease: leaseBundle.lease
                )
                let asset = AVURLAsset(url: customURL)
                // 与 loader 内部串行队列共用同一队列，消除 didCancel 与 respond/finishLoading 跨队列竞态。
                asset.resourceLoader.setDelegate(loader, queue: loader.callbackQueue)
                activeResourceLoader = loader
                return AVPlayerItem(asset: asset)
            }
            let stillCurrent = !Task.isCancelled
                && (expectedGeneration == nil || generation == expectedGeneration)
                && (expectedEpoch.map { requestEpoch.isCurrent($0) } ?? true)
            guard stillCurrent else { return nil }
        }

        if let options = Self.assetOptions(for: url, headers: headers, biliCookie: biliCookie) {
            let asset = AVURLAsset(url: url, options: options)
            return AVPlayerItem(asset: asset)
        }
        return AVPlayerItem(url: url)
    }

    private func handleItemPlaybackFailure(_ error: Error?, invalidDuration: Bool = false) {
        guard let song = currentSong, let failed = playingAudio else { return }
        playingAudio = nil
        // If the item itself failed after installing a mix, give the identical
        // URL at most one clean attempt without a tap before consuming any backup.
        let retryWithoutTap = audioTap != nil && canMonitorMix && !invalidDuration
            && tapCircuit.tripOnce()
        deferPlayUntilReadyForTap = false
        let failedPrefetchedDirect = currentItemUsedPrefetchedDirectURL && !itemPlaybackConfirmed
        if !retryWithoutTap {
            if failedPrefetchedDirect && !invalidDuration {
                // 预取直链过期/失败不封禁原音源 candidateID，仅排除失效直链 URL。
                attempts.recordURLOnly(failed.url)
            } else {
                attempts.record(failed)
            }
        }
        itemObservations.removeAll()
        if failedPrefetchedDirect {
            activeResourceLoader?.discardCacheAndCancel()
        } else {
            activeResourceLoader?.cancel()
        }
        activeResourceLoader = nil
        cancelActivePrefetch(reason: nil)
        if pendingPosition == nil && currentTime > 0 { pendingPosition = currentTime }
        player.pause()
        removeAudioTap()
        clearPlayerItem()
        syncPlayback()

        if retryWithoutTap {
            LogStore.shared.log("律动混音后播放异常，本曲熔断关闭律动并重试原音源", level: .warning, category: "Player")
            loadAudio(song, backup: failed, bypassLoader: true, fromPrefetchedDirectURL: failedPrefetchedDirect)
            return
        }
        if failedPrefetchedDirect {
            currentItemUsedPrefetchedDirectURL = false
            let cacheKey = AudioCacheKey.identityKey(for: song)
            let failedURL = failed.url
            Task { await CacheStore.shared.discardPartialAudio(for: cacheKey, remoteURL: failedURL) }
            if !invalidDuration {
                let remainingBackups = failed.backupURLs.filter { !attempts.urls.contains($0) }
                if let nextBackup = remainingBackups.first {
                    loadAudio(
                        song,
                        backup: failed.replacingURL(nextBackup, backups: Array(remainingBackups.dropFirst())),
                        fromPrefetchedDirectURL: true
                    )
                    return
                }
            }
            LogStore.shared.log(
                PrefetchLogFormatter.directURLPlaybackFallback(
                    song: song,
                    audio: failed,
                    isInvalidDuration: invalidDuration
                ),
                level: .warning,
                category: PrefetchLogFormatter.category
            )
            if invalidDuration {
                if !localOnly && !attempts.exhausted {
                    loadAudio(song, useCache: false, bypassNegativeCache: true, allowPrefetchedDirectURL: false)
                    return
                }
            } else {
                // 所有预取主/备直链均失效后，保留已失败 URL 排除集合但不封禁原音源 candidateID，走完整竞速重解析。
                let failedURLs = attempts.urls
                attempts = PlaybackAttempts(scriptCount: LxScriptStore.shared.scripts.count)
                for url in failedURLs {
                    attempts.recordURLOnly(url)
                }
                loadAudio(song, useCache: false, bypassNegativeCache: true, allowPrefetchedDirectURL: false)
                return
            }
        }
        let remaining = failed.backupURLs.filter { !attempts.urls.contains($0) }
        if let next = remaining.first {
            loadAudio(song, backup: failed.replacingURL(next, backups: Array(remaining.dropFirst())),
                      bypassLoader: failed.sourceName == "房间共享音频")
            return
        }
        if failed.sourceName == "房间共享音频" {
            attempts = PlaybackAttempts(scriptCount: LxScriptStore.shared.scripts.count)
            ximalayaRefreshPolicy.reset()
            let isXimalaya = song.platform == .ximalaya
            loadAudio(song, download: isXimalaya ? nil : downloadStore?.localFileURL(for: song.id),
                      local: localMusicStore?.localFileURL(for: song), useCache: !isXimalaya, bypassNegativeCache: true)
            return
        }
        if !itemPlaybackConfirmed, let pin = failed.attemptedPin,
           requestEpoch.isCurrent(itemPlaybackEpoch), !ListenTogetherCoordinator.shared.isInAnyRoom {
            PlaybackSourceStore.shared.recordPinFailure(for: song, failedSource: pin)
        }
        // 喜马拉雅长音频直链过期允许受限多次重解析（上限 5 次），并从 pendingPosition 续播；
        // 成功播放确认后重置计数；一起听房间与本地文件不触发。
        if ximalayaRefreshPolicy.consumeRetryIfAllowed(
            platform: song.platform,
            isFileURL: failed.url.isFileURL,
            localOnly: localOnly,
            isInListenTogetherRoom: ListenTogetherCoordinator.shared.isInAnyRoom
        ) {
            attempts = PlaybackAttempts(scriptCount: LxScriptStore.shared.scripts.count)
            loadAudio(song, bypassNegativeCache: true)
            return
        }
        if localOnly || attempts.exhausted || (!failed.url.isFileURL &&
                    (song.platform == .bilibili || song.platform == .ximalaya || (!ListenTogetherCoordinator.shared.isInAnyRoom && FixedAudioSourceStore.source(for: song) == .direct))) {
            let terminalError: Error? = sawPreviewRejection ? ResolverError.previewOnly : error
            fail(terminalError, stage: .item)
        } else {
            loadAudio(song)
        }
    }

    private func probeAndRetry(_ song: Song) {
        let token = generation
        let epoch = requestEpoch.current
        loadTask?.cancel()
        skipNoticeTask?.cancel()
        skipNoticeTask = nil
        skipNotice = "播放失败，正在探活音源并重试…"
        awaitingProbe = true
        loadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await LxProbeCoordinator.shared.probeManually()
            guard !Task.isCancelled, let self, self.generation == token,
                  self.requestEpoch.isCurrent(epoch), self.currentSong?.id == song.id else { return }
            self.loadTask = nil
            self.skipNotice = nil
            self.retryAfterProbe(song)
        }
    }

    private func retryAfterProbe(_ song: Song) {
        guard wantsPlayback, !lanManaged, !ListenTogetherCoordinator.shared.isListener,
              !isCastDisplayActive, !DlnaCastManager.shared.isCasting else {
            pauseLocal()
            return
        }
        // 仅系统中断时保留播放意图，由中断结束的 shouldResume 决定续播或取消。
        guard !interrupted else {
            syncPlayback()
            return
        }
        awaitingProbe = false
        // 保留原进度、歌词、失败回合和手动选源，仅重新解析候选。
        attempts = PlaybackAttempts(scriptCount: LxScriptStore.shared.scripts.count)
        loadAudio(song, bypassNegativeCache: true)
        syncPlayback()
    }

    private enum FailureStage { case session, resolution, item }

    private func fail(_ error: Error?, stage: FailureStage) {
        let isResolutionFailure = stage == .resolution
        let songDesc = currentSong.map { "\($0.title) (\($0.platform.displayName))" } ?? "unknown"
        let techDetail: String
        if let xmError = error as? XimalayaError {
            techDetail = "\(xmError.technicalSummary): \(xmError.localizedDescription)"
        } else {
            techDetail = (error as NSError?).map { "\($0.domain)(\($0.code)): \($0.localizedDescription)" } ?? "unknown"
        }
        LogStore.shared.log(
            "播放失败: \(songDesc) [resolution=\(isResolutionFailure)] - \(techDetail)",
            level: .error,
            category: "Player"
        )
        let isPendingSourceSwitch = pendingSourceSwitch?.generation == generation
            && pendingSourceSwitch?.songId == currentSong?.id
        // 会话错误和原生直链不经过 LX。探活优先于跳歌，重试也失败才计入连续失败。
        if stage != .session, let song = currentSong,
           probeRetry.consume(
               songID: song.id, platform: song.platform, hasScripts: !LxScriptStore.shared.scripts.isEmpty,
               online: NetworkPathObserver.shared.isConnected && (error as? URLError)?.code != .notConnectedToInternet,
               wantsPlayback: wantsPlayback && !interrupted,
               listener: lanManaged || ListenTogetherCoordinator.shared.isListener,
               casting: isCastDisplayActive || DlnaCastManager.shared.isCasting,
               restricted: sawPreviewRejection || (error as? ResolverError) == .previewOnly || error is XimalayaError,
               canUseLX: !localOnly && song.raw["localFile"] == nil &&
                   (ListenTogetherCoordinator.shared.isInAnyRoom || FixedAudioSourceStore.source(for: song) != .direct)
           ) {
            probeAndRetry(song)
            return
        }
        var action = PlaybackFailureRun.Decision.stop
        if stage != .session && !isPendingSourceSwitch, let current = currentIndex {
            action = failureRun.exhaustedSource(
                in: queue, current: current, mode: playMode, excluding: excludedDislikedIds,
                enabled: EchoPlayerStorageKeys.isSkipFailedEnabled && !ListenTogetherCoordinator.shared.isListener, wantsPlayback: wantsPlayback && !interrupted,
                privateFM: isPrivateFMActive, casting: isCastDisplayActive || DlnaCastManager.shared.isCasting
            )
        }
        skipNoticeTask?.cancel()
        skipNoticeTask = nil
        if case .skip(let next) = action, let song = currentSong {
            skipNotice = "《\(song.title)》播放失败，已跳过"
            skipNoticeTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.skipNotice = nil
            }
            currentIndex = next
            startCurrentSong(userInitiated: false, afterFailure: true)
            return
        }
        failureRun.reset()
        skipNotice = nil
        pauseLocal()
        removeAudioTap()
        deferPlayUntilReadyForTap = false
        pendingPosition = nil
        loadTask = nil
        playingAudio = nil
        attempts = PlaybackAttempts()
        ximalayaRefreshPolicy.reset()
        localOnly = false
        activeResourceLoader?.cancel()
        activeResourceLoader = nil
        itemObservations.removeAll()
        clearPlayerItem()
        let effectiveError: Error? = (sawPreviewRejection || (error as? ResolverError) == .previewOnly)
            ? ResolverError.previewOnly
            : error
        var didShowSourceSwitchToast = false
        if let pending = pendingSourceSwitch,
           pending.generation == generation,
           let song = currentSong,
           pending.songId == song.id {
            pendingSourceSwitch = nil
            let outcome = SourceSwitchOutcome.failure(
                requested: pending.requested,
                error: effectiveError,
                songPlatform: song.platform
            )
            showPlayerToast(outcome.toastMessage)
            didShowSourceSwitchToast = true
        }
        let hasCustomSources = !LxScriptStore.shared.scripts.isEmpty
        let decision = Self.playbackFailureMessage(
            error: effectiveError,
            isResolutionFailure: isResolutionFailure,
            hasCustomSources: hasCustomSources
        )
        if action == .limitReached {
            errorMessage = "连续 \(PlaybackFailureRun.limit) 首歌曲播放失败，已停止播放。"
            playbackAlertMessage = errorMessage
        } else {
            errorMessage = decision.errorMessage
            let isPreviewOnly = (effectiveError as? ResolverError) == .previewOnly
            let isXimalayaError = effectiveError is XimalayaError
            if (decision.shouldPromptImportSource || isPreviewOnly || isXimalayaError) && initiatedByUser {
                playbackAlertMessage = decision.errorMessage
            } else if !didShowSourceSwitchToast {
                // 加载失败绝不静默：即使未展开播放页，也要通过顶部提示清晰告知失败原因。
                showPlayerToast(decision.errorMessage, duration: .seconds(3.2))
            }
        }
        if !isCastDisplayActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        updateNowPlayingPlaybackState()
    }

    private func refreshMoodChorus() {
        moodTask?.cancel()
        guard let song = currentSong, song.platform != .ximalaya, duration.isFinite, duration > 0 else {
            moodChorusData = nil
            return
        }
        let id = song.id
        let seconds = duration
        let cached = PlaybackMood.cached(songID: id, seconds: seconds)
        moodChorusData = cached
        guard !lyrics.isEmpty else { return }
        guard (45...600).contains(seconds) else {
            // Keep the pre-existing song tag for short tracks and long mixes.
            MoodChorusStore.recordLocalMoodIfNeeded(for: id, lyrics: lyrics)
            moodChorusData = PlaybackMood.cached(songID: id, seconds: seconds)
            return
        }
        let token = generation
        moodTask = Task.detached(priority: .utility) { [weak self, lyrics] in
            let data = PlaybackMood.analyze(songID: id, seconds: seconds, lyrics: lyrics, cached: cached)
            guard !Task.isCancelled, data != cached else { return }
            await self?.publishMood(data, replacing: cached, songID: id, generation: token)
        }
    }

    private func publishMood(_ data: MoodChorusData?, replacing prior: MoodChorusData?,
                             songID: String, generation token: UUID) {
        guard !Task.isCancelled, generation == token, currentSong?.id == songID else { return }
        // A source edit or import may have supplied better data during analysis.
        guard PlaybackMood.cached(songID: songID, seconds: duration) == prior else {
            refreshMoodChorus()
            return
        }
        if let data {
            MoodChorusStore.save(data)
        } else if prior?.estimatedSegments == true && prior?.estimatedChorus == true {
            MoodChorusStore.remove(for: songID)
        }
        moodChorusData = data
    }

    func refreshBiliSubtitles(resetSource: Bool = false) {
        BiliSubtitleLoader.shared.clear()
        guard let song = currentSong, song.isBiliSubtitleEligible else { return }
        if resetSource { manualLyricSourceOverride = nil }
        fetchLyrics(for: song, sourceOverride: manualLyricSourceOverride)
    }

    func reloadLyrics(
        sourceOverride: LyricSourcePreference? = nil,
        forSongID expectedSongID: String? = nil,
        userInitiated: Bool = false,
        forceRefresh: Bool = true
    ) {
        guard let song = currentSong else { return }
        if let expectedSongID, song.id != expectedSongID {
            if userInitiated {
                showPlayerToast("歌曲已切换，未修改当前歌词来源")
            }
            return
        }
        manualLyricSourceOverride = sourceOverride
        fetchLyrics(
            for: song,
            sourceOverride: sourceOverride,
            forceRefresh: forceRefresh,
            notifyResult: userInitiated
        )
    }

    private func fetchLyrics(
        for song: Song,
        sourceOverride: LyricSourcePreference? = nil,
        forceRefresh: Bool = false,
        notifyResult: Bool = false
    ) {
        guard !lanManaged || LanListenTogetherManager.shared.hosting else { return }
        lyricsTask?.cancel()
        let effectivePreferred = sourceOverride ?? LyricSourcePreference.current
        let isManualOverride = sourceOverride != nil

        let selection = LyricSelection(song: song, source: sourceOverride)
        if song.platform != .ximalaya, selection.subtitles == nil, let manual = selection.manualResult {
            let parsed = LyricsClient.filterCreditLines(manual.lines)
            originalLyrics = parsed
            lyricSourceKey = nil
            let status = LyricSourceStatus.resolved(
                preferred: effectivePreferred,
                isManualOverride: isManualOverride,
                actualSourceKey: nil,
                actualSourceLabel: "自定义歌词",
                lines: parsed
            )
            lyricSourceStatus = status
            lyricSourceLabel = status.actualHitDisplay
            sampleLyrics()
            if notifyResult {
                showPlayerToast(status.manualSwitchToastMessage())
            }
            return
        }
        let isLocal = song.platform != .ximalaya && localMusicStore?.localFileURL(for: song) != nil
        let embedded = song.platform != .ximalaya ? localMusicStore?.embeddedLyrics(for: song) : nil
        if isLocal && sourceOverride == nil {
            if let embedded, !embedded.isEmpty {
                let parsed = LyricsClient.filterCreditLines(LocalMusicStore.parseEmbeddedLyrics(embedded))
                originalLyrics = parsed
                lyricSourceKey = nil
                let status = LyricSourceStatus.resolved(
                    preferred: effectivePreferred,
                    isManualOverride: false,
                    actualSourceKey: nil,
                    actualSourceLabel: "内嵌歌词",
                    lines: parsed
                )
                lyricSourceStatus = status
                lyricSourceLabel = status.actualHitDisplay
                sampleLyrics()
            } else {
                originalLyrics = []
                lyricSourceKey = nil
                let status = LyricSourceStatus.resolved(
                    preferred: effectivePreferred,
                    isManualOverride: false,
                    actualSourceKey: nil,
                    actualSourceLabel: "无歌词",
                    lines: []
                )
                lyricSourceStatus = status
                lyricSourceLabel = status.actualHitDisplay
                currentLyricIndex = nil
            }
            return
        }

        if lyricSourceKey == .bilibili || selection.subtitles != nil {
            originalLyrics = []
            lyricSourceKey = nil
            currentLyricIndex = nil
        }
        lyricSourceStatus = .loading(preferred: effectivePreferred, isManualOverride: isManualOverride)
        lyricSourceLabel = ""
        let epoch = requestEpoch.current
        let downloadedAudio = song.isBiliSubtitleEligible ? downloadedFileURL(for: song.id) : nil
        let display: LyricsClient.LinePreview = { [weak self] result in
            guard !Task.isCancelled, let self, self.requestEpoch.isCurrent(epoch),
                  self.currentSong?.id == song.id else { return }
            let lines = (result.sourceKey == .bilibili || song.platform == .ximalaya)
                ? result.lines
                : LyricsClient.filterCreditLines(result.lines)
            let status = LyricSourceStatus.resolved(
                preferred: effectivePreferred, isManualOverride: isManualOverride,
                actualSourceKey: result.sourceKey, actualSourceLabel: result.sourceLabel, lines: lines
            )
            // An unsuccessful word search returns the same preview. Don't restart local alignment.
            guard self.lyricSourceStatus != status || self.originalLyrics != lines else { return }
            self.originalLyrics = lines
            self.lyricSourceKey = result.sourceKey
            self.lyricSourceStatus = status
            self.lyricSourceLabel = status.actualHitDisplay
            let live = self.livePlaybackTime()
            if live != self.currentTime { self.currentTime = live }
            self.sampleLyrics()
        }
        lyricsTask = Task { [weak self, lyricsClient, preferWordLyrics, epochTracker = requestEpoch] in
            let result: LyricFetchResult
            do {
                result = try await lyricsClient.fetchLyrics(
                    song,
                    preferWords: preferWordLyrics,
                    sourceOverride: sourceOverride,
                    forceRefresh: forceRefresh,
                    selection: selection,
                    downloadedAudio: downloadedAudio,
                    isCurrent: { epochTracker.isCurrent(epoch) },
                    onLineLyrics: display
                )
            } catch is CancellationError {
                return
            } catch {
                result = LyricFetchResult(lines: [], sourceKey: nil, sourceLabel: "无歌词")
            }
            guard !Task.isCancelled, let self, self.requestEpoch.isCurrent(epoch),
                  self.currentSong?.id == song.id else { return }
            if result.lines.isEmpty, selection.manual == nil, let embedded, !embedded.isEmpty {
                display(LyricFetchResult(lines: LocalMusicStore.parseEmbeddedLyrics(embedded),
                                         sourceKey: nil, sourceLabel: "内嵌歌词"))
            } else {
                display(result)
            }
            if notifyResult {
                self.showPlayerToast(self.lyricSourceStatus.manualSwitchToastMessage())
            }
        }
    }

    private func fetchArtwork(for song: Song) {
        guard let url = song.coverURL else { return }
        let token = generation
        let songId = song.id
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let image = await CoverImageCache.shared.image(for: url),
                  image.size.width > 0, image.size.height > 0,
                  !Task.isCancelled, let self,
                  self.generation == token,
                  self.currentSong?.id == songId else { return }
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
                    if self.lanManaged { LanListenTogetherManager.shared.interrupted(); return }
                    self.player.pause()
                    self.syncPlayback()
                } else {
                    self.interrupted = false
                    if self.lanManaged { LanListenTogetherManager.shared.sync(); return }
                    let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    if self.wantsPlayback && AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume) {
                        self.resumeLocal()
                    } else if !self.isCastDisplayActive {
                        // While casting an interruption must not pause the
                        // renderer; DlnaCastManager restarts its keep-alive.
                        self.pauseLocal()
                    }
                }
            }
            .store(in: &observations)
        center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
                    if self?.lanManaged == true { LanListenTogetherManager.shared.interrupted(); return }
                    // Headphones unplugged: pause local only, never the TV.
                    self?.pauseLocal()
                }
            }
            .store(in: &observations)
    }

    private func syncPlayback() {
        // While casting the display mirrors the renderer; the paused local
        // player's state must not overwrite it.
        guard !isCastDisplayActive else {
            audioTap?.samplingEnabled = false
            return
        }
        let wasPlaying = isPlaying
        let playing = wantsPlayback && !interrupted && player.timeControlStatus == .playing
        let loading = wantsPlayback && !interrupted && !playing
        if !playing {
            itemInitialObservedTime = nil
            if backgroundMotionReady { backgroundMotionReady = false }
            if !canMonitorMix {
                tapMonitor?.cancel()
                tapMonitor = nil
            }
        }
        if isPlaying != playing { isPlaying = playing }
        if isLoading != loading { isLoading = loading }
        audioTap?.samplingEnabled = effectiveReactiveSampling
        startTapWatchdogIfNeeded()
        if isPlaying {
            if !wasPlaying {
                localPlayingSince = Date()
            }
            if let song = currentSong {
                persistStatsSnapshot(statsTracker.onSongChanged(song))
                persistStatsSnapshot(statsTracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: statsProgressConfirmed))
            }
            if itemReadyPreviewChecked && !backgroundMotionReady {
                backgroundMotionReady = true
            }
            if !lanManaged, abs(player.rate - playbackRate) > 0.01 {
                player.rate = playbackRate
            }
            endBackgroundTime()
            if !lanManaged, !recorded, let song = currentSong {
                recorded = true
                libraryStore?.recordRecentlyPlayed(song)
                realignPrefetchIfNeeded(reason: .currentPlaybackStarted)
            } else if !lanManaged, !wasPlaying {
                realignPrefetchIfNeeded(reason: .currentPlaybackStarted)
            }
        } else if wasPlaying {
            localPlayingSince = nil
            persistStatsSnapshot(statsTracker.onEnginePlayingChanged(isPlaying: false, progressConfirmed: false))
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
        guard !isCastDisplayActive else { return }
        guard lyricSeekID == nil, pendingPosition == nil, let item = player.currentItem, item.status == .readyToPlay else { return }
        let seconds = item.currentTime().seconds
        if seconds.isFinite && seconds >= 0 {
            if isPlaying && itemInitialObservedTime == nil {
                itemInitialObservedTime = seconds
            }
            let elapsed = seconds - (itemInitialObservedTime ?? seconds)
            if isPlaying, player.timeControlStatus == .playing, itemReadyPreviewChecked {
                if !backgroundMotionReady { backgroundMotionReady = true }
                startTapWatchdogIfNeeded()
            }
            // 真实出声且进度推进后才启动本曲分段计时，避免起播缓冲/加载卡顿计入收听时长。
            if isPlaying, player.timeControlStatus == .playing, elapsed > 0.05 {
                if !statsProgressConfirmed {
                    statsProgressConfirmed = true
                    if let song = currentSong {
                        persistStatsSnapshot(statsTracker.onSongChanged(song))
                    }
                    persistStatsSnapshot(statsTracker.onEnginePlayingChanged(isPlaying: true, progressConfirmed: true))
                }
            }
            // A ready item or a momentary .playing before failure isn't proof of playback.
            if isPlaying, seconds > currentTime, let start = localPlayingSince, Date().timeIntervalSince(start) >= 1 {
                failureRun.reset()
                probeRetry.reset()
                currentItemUsedPrefetchedDirectURL = false
            }
            let effectiveDuration = item.duration.seconds.isFinite && item.duration.seconds > 0
                ? item.duration.seconds
                : (duration > 0 ? duration : nil)
            persistStatsSnapshot(statsTracker.onPlaybackProgress(position: seconds, duration: effectiveDuration))
            if statsTracker.shouldFlushPeriodically() {
                persistStatsSnapshot(statsTracker.flushPeriodic())
            }
            if !itemPlaybackConfirmed,
               isPlaying,
               player.timeControlStatus == .playing,
               elapsed >= 0.5,
               itemReadyPreviewChecked,
               requestEpoch.isCurrent(itemPlaybackEpoch),
               !ListenTogetherCoordinator.shared.isInAnyRoom,
               let song = currentSong,
               let audio = playingAudio,
               !audio.url.isFileURL,
               let source = audio.playbackSource,
               source.isPinnable {
                let actualDuration = item.duration.seconds
                if !isPreviewDuration(expected: song.duration, actual: actualDuration.isFinite ? actualDuration : nil) {
                    itemPlaybackConfirmed = true
                    ximalayaRefreshPolicy.reset()
                    PlaybackSourceStore.shared.recordAuto(
                        source,
                        for: song,
                        isListenTogetherActive: false,
                        isEpochCurrent: requestEpoch.isCurrent(itemPlaybackEpoch)
                    )
                    PlaybackSourceStore.shared.recordPinSuccess(for: song, source: source)
                }
            }
            if abs(seconds - currentTime) >= 0.2 { currentTime = seconds }
            if abs(seconds - checkpointTime) >= 30 { checkpoint() }
            sampleLyrics(localTime: seconds)
        }
        let length = item.duration.seconds
        if length.isFinite && length > 0 && duration != length {
            duration = length
            updateNowPlayingPlaybackState()
        }
    }

    // AVPlayerItem can become ready with an indefinite duration. Do not
    // promote a cache entry or pin a source until a useful duration arrives.
    private func validateDuration(of item: AVPlayerItem) -> Bool {
        // Either the status or duration notification may arrive first.
        let length = item.duration.seconds
        if length.isFinite, length > 0, duration != length {
            duration = length
            updateNowPlayingPlaybackState()
        }
        guard !itemReadyPreviewChecked else { return true }
        if playingAudio?.url.isFileURL == false, currentSong?.platform != .bilibili,
           let expected = currentSong?.duration, expected.isFinite, expected >= 60 {
            let seconds = item.duration.seconds
            guard seconds.isFinite, seconds > 0 else { return true }
            let verdict = evaluateReadyDuration(expected: expected, actual: seconds)
            if verdict != .acceptable {
                if verdict == .previewClip { sawPreviewRejection = true }
                activeResourceLoader?.discardCacheAndCancel()
                activeResourceLoader = nil
                let reason = verdict == .shortPrompt ? "短提示音" : "试听片段"
                LogStore.shared.log("播放器拦截\(reason)，切换候选 [actual=\(seconds)s]", level: .info, category: "Player")
                let error: Error = verdict == .previewClip ? ResolverError.previewOnly : URLError(.badServerResponse)
                handleItemPlaybackFailure(error, invalidDuration: true)
                return false
            }
        }
        itemReadyPreviewChecked = true
        activeResourceLoader?.confirmCacheEligible()
        return true
    }

    private func scheduleTapReadinessFallback(for item: AVPlayerItem) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak item] in
            guard let self, let item, self.player.currentItem === item,
                  self.deferPlayUntilReadyForTap, item.status == .unknown else { return }
            self.deferPlayUntilReadyForTap = false
            if self.canMonitorMix && self.pendingPosition == nil { self.resumeLocal() }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        item.publisher(for: \.duration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item, item.status == .readyToPlay else { return }
                guard self.validateDuration(of: item) else { return }
                if let position = self.pendingPosition, self.duration > 0, self.lyricSeekID == nil {
                    self.seekPendingPosition(position, on: item)
                }
            }
            .store(in: &itemObservations)
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item else { return }
                if item.status == .readyToPlay {
                    guard self.validateDuration(of: item) else { return }
                    let shouldStartAfterReady = self.deferPlayUntilReadyForTap
                    if (shouldStartAfterReady || self.pendingPosition != nil || !self.wantsPlayback),
                       self.shouldPreattachTap(for: self.playingAudio) {
                        self.attachAudioTapIfNeeded(to: item)
                    }
                    self.deferPlayUntilReadyForTap = false
                    if let position = self.pendingPosition {
                        if self.lyricSeekID == nil && (self.duration > 0 || !ListenTogetherCoordinator.shared.isInAnyRoom) {
                            self.seekPendingPosition(position, on: item)
                        }
                    } else if shouldStartAfterReady && self.wantsPlayback {
                        self.resumeLocal()
                    } else {
                        self.syncPlayback()
                    }
                } else if item.status == .failed {
                    self.handleItemPlaybackFailure(item.error)
                } else {
                    self.syncPlayback()
                }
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
                self.persistStatsSnapshot(self.statsTracker.onTrackEnded())
                if let finishedSong = self.currentSong, finishedSong.platform == .ximalaya {
                    XimalayaResumePositionStore.shared.clear(trackId: finishedSong.platformId)
                    self.suppressResumeSaveForCurrentTrack = true
                }
                if ListenTogetherCoordinator.shared.isListener {
                    self.pauseLocal()
                    return
                }
                guard !self.checkDeadline() else { self.seekLocal(to: 0); return }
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
                            let hasNextInQueue = self.currentIndex.map { current in
                                hasPlayableAfter(in: self.queue, current: current, excluding: excluded)
                            } ?? false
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
                    self.seekReadyItem(item, to: 0, repeatTrack: true)
                    // 单曲循环重新起播后恢复续播记录（播完清除只针对刚结束的这一遍）。
                    self.suppressResumeSaveForCurrentTrack = false
                    ListenTogetherCoordinator.shared.publish("SEEK", position: 0)
                } else {
                    self.advance(natural: true)
                }
            }
            .store(in: &itemObservations)
    }

    private func rebuildLyricObservers() {
        lyricClock.reset()
        observedLyricOffset = lyricOffset
        if currentSong?.platform == .ximalaya {
            currentLyricIndex = nil
            return
        }
        sampleLyrics()
        guard !lyrics.isEmpty else { return }
        let token = lyricClock.generation
        let tick: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.lyricClock.generation == token else { return }
            self.sampleLyrics()
        }
        if isCastDisplayActive {
            guard isPlaying else { return }
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated { tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            lyricClock.onReset { timer.invalidate() }
            return
        }
        guard player.currentItem != nil else { return }
        let times = LyricTimeline.boundaries(lyrics, offset: observedLyricOffset).compactMap { seconds -> NSValue? in
            let cm = CMTime(seconds: seconds, preferredTimescale: LyricTimeline.timescale)
            guard cm.isValid, cm.isNumeric else { return nil }
            return NSValue(time: cm)
        }
        if !times.isEmpty {
            let observer = player.addBoundaryTimeObserver(forTimes: times, queue: .main) {
                MainActor.assumeIsolated { tick() }
            }
            lyricClock.onReset { [player] in player.removeTimeObserver(observer) }
        }
        let check = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { _ in
            MainActor.assumeIsolated { tick() }
        }
        lyricClock.onReset { [player] in player.removeTimeObserver(check) }
    }

    private func sampleLyrics(localTime: Double? = nil) {
        if isCastDisplayActive || lyricSeekID != nil {
            updateCurrentLyricIndex(for: lyricClock.time())
            return
        }
        let time = localTime ?? livePlaybackTime()
        let running = pendingPosition == nil && player.currentItem?.status == .readyToPlay
            && player.timeControlStatus == .playing
        lyricClock.anchor(time, rate: running ? Double(player.rate) : 0)
        updateCurrentLyricIndex(for: time)
    }

    private func updateCurrentLyricIndex(for time: TimeInterval) {
        if currentSong?.platform == .ximalaya {
            if currentLyricIndex != nil { currentLyricIndex = nil }
            return
        }
        let active = LyricLine.activeIndex(in: lyrics, at: time, offset: observedLyricOffset)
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
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? displayPlaybackRate : 0.0
        if let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - LAN output. These methods never call public playback commands.
extension AudioPlayerManager {
    func beginLAN() {
        if let song = currentSong, let audio = playingAudio { lanInitialAudio = (song.id, audio) }
        lanManaged = true
        lanPreviousWait = player.automaticallyWaitsToMinimizeStalling
        isPrivateFMActive = false
        privateFMFetcher = nil
        pendingFMAdvance = false
        wantsPlayback = false
        prefetchPlanner.invalidateShufflePlan()
        resetItem()
        persistStatsSnapshot(statsTracker.onSongChanged(nil))
        player.automaticallyWaitsToMinimizeStalling = false
        setLANGain(1)
    }

    func endLAN(restore: ([Song], Int?, Double, PlayMode)?) {
        holdLAN()
        resetItem()
        if let restore {
            queue = restore.0
            currentIndex = restore.1
            currentTime = restore.2
            playMode = restore.3
        }
        lanManaged = false
        lanInitialAudio = nil
        lanTrackID = nil
        lanLyricOffset = nil
        player.automaticallyWaitsToMinimizeStalling = lanPreviousWait
        setLANGain(1)
        originalLyrics = []
        currentLyricIndex = nil
        lyricSourceKey = nil
        lyricSourceLabel = ""
        lyricSourceStatus = .idle()
        resolvedSourceName = nil
        duration = currentSong?.duration ?? 0
        if let song = currentSong {
            loadOffset()
            fetchArtwork(for: song)
            fetchLyrics(for: song)
        }
        updateNowPlayingPlaybackState()
    }

    func lanDisplaySong(_ song: Song) -> Song { libraryStore?.displaySong(song) ?? song }

    func resolveLAN(_ song: Song, allowLocal: Bool) async throws -> (ResolvedAudio, Bool) {
        let initial = lanInitialAudio
        lanInitialAudio = nil
        if allowLocal, let file = localMusicStore?.localFileURL(for: song) {
            return (ResolvedAudio(url: file, sourceName: "本地音乐"), false)
        }
        if allowLocal, song.platform != .ximalaya, FixedAudioSourceStore.source(for: song) == .auto {
            if let file = downloadStore?.localFileURL(for: song.id) {
                return (ResolvedAudio(url: file, sourceName: "已下载"), true)
            }
            if let file = await CacheStore.shared.cachedFileURL(for: song) {
                return (ResolvedAudio(url: file, sourceName: "本地缓存"), true)
            }
        }
        guard song.raw["ltwChannel"] != "local", song.raw["localFile"] == nil else { throw LanError.source }
        let audio: ResolvedAudio
        if allowLocal, let initial, initial.0 == song.id, !initial.1.url.isFileURL { audio = initial.1 }
        else {
            let quality = QualitySettings.effectivePlayQuality(isCellularOnly: NetworkPathObserver.shared.isCellularOnly)
            audio = try await resolver.resolve(song, quality: quality.rawValue, bypassNegativeCache: true, isListenTogetherActive: true)
        }
        let cookie = BiliStreamPolicy.isBiliStreamURL(audio.url) ? PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili) : nil
        let headers = CacheStore.effectiveDownloadHeaders(for: audio.url, baseHeaders: audio.headers, biliCookie: cookie)
        return (ResolvedAudio(url: audio.url, sourceName: audio.sourceName, headers: headers), false)
    }

    func setLANQueue(_ songs: [Song], index: Int?, mode: PlayMode, persist: Bool) {
        guard lanManaged else { return }
        queue = songs
        currentIndex = index
        if playMode != mode { playMode = mode }
        if persist { store.saveQueue(queue) }
        if songs.isEmpty {
            holdLAN()
            resetItem()
            lanTrackID = nil
            originalLyrics = []
            currentTime = 0
            duration = 0
        }
        updateNowPlayingPlaybackState()
    }

    func setLANGain(_ gain: Float) {
        lanGain = min(1, max(0, gain))
        player.volume = lanGain * (sleepTimer?.volume(at: Date()) ?? 1)
    }

    func applyLANPresentation(_ value: LanSharedPresentation, cover: URL?) {
        guard lanManaged, let index = currentIndex, let song = currentSong else { return }
        queue[index] = Song(platform: song.platform, platformId: song.platformId, title: value.name, artist: value.artist,
                            album: value.album, coverURL: cover, duration: song.duration, raw: song.raw)
        lanLyricOffset = Double(value.lyricOffsetMs) / 1000
        originalLyrics = value.lines
        lyricSourceLabel = "局域网房主"
        lyricSourceStatus = .resolved(preferred: .current, isManualOverride: false, actualSourceKey: nil,
                                      actualSourceLabel: lyricSourceLabel, lines: originalLyrics)
        artworkTask?.cancel()
        if let currentSong { fetchArtwork(for: currentSong) }
        updateNowPlayingPlaybackState()
    }

    func holdLAN(position: Double? = nil) {
        guard lanManaged else { return }
        wantsPlayback = false
        lanSeek = nil
        player.cancelPendingPrerolls()
        player.currentItem?.cancelPendingSeeks()
        player.pause()
        syncPlayback()
        if let position, position.isFinite, (0...86_400).contains(position) {
            currentTime = position
            if player.currentItem?.status == .readyToPlay {
                player.seek(to: CMTime(seconds: position, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    func prepareLAN(_ url: URL, position: Double, hosting: Bool, allowExtendedWait: Bool) async throws {
        guard lanManaged, let song = currentSong else { throw LanError.source }
        let changed = lanTrackID != song.id
        let previousArtwork = cachedArtwork
        resetItem()
        lanTrackID = song.id
        currentTime = position
        duration = song.duration ?? 0
        resolvedSourceName = "局域网一起听"
        if changed {
            lyricSourceKey = nil
            manualLyricSourceOverride = nil
            lyricSourceLabel = ""
            lyricSourceStatus = .idle()
            lanLyricOffset = hosting ? nil : 0
            lyricOffsetSteps = 0
            if hosting { loadOffset() }
            originalLyrics = []
        } else {
            cachedArtwork = previousArtwork
        }
        if hosting {
            if changed || lyricSourceStatus.loadState == .loading { fetchLyrics(for: song) }
            if cachedArtwork == nil { fetchArtwork(for: song) }
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: audioSessionCategoryOptions())
        try session.setActive(true)
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        rebuildLyricObservers()
        let center = NotificationCenter.default
        center.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item, self.wantsPlayback else { return }
                self.holdLAN()
                LanListenTogetherManager.shared.trackEnded()
            }.store(in: &itemObservations)
        center.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item else { return }
                LanListenTogetherManager.shared.failed("LOCAL_TRANSFER")
            }.store(in: &itemObservations)
        // 完整文件沿用房间的 5 分钟上限，房主另有 30 秒无进度超时。
        let deadline = LanClock.now + (allowExtendedWait ? 300_000 : 28_000)
        while item.status == .unknown, LanClock.now < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try Task.checkCancellation()
        guard player.currentItem === item else { throw LanError.network }
        if item.status == .unknown { throw LanError.remote("LOAD_TIMEOUT") }
        guard item.status == .readyToPlay else {
            if let error = item.error as? AVError,
               [.formatUnsupported, .fileFormatNotRecognized, .decoderNotFound].contains(error.code),
               ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.domain != NSURLErrorDomain,
               !(400...599).contains(item.errorLog()?.events.last?.errorStatusCode ?? 0) {
                throw LanError.format
            }
            throw LanError.network
        }
        if position > 0 {
            let time = CMTime(seconds: position, preferredTimescale: 48_000)
            let finished = await withCheckedContinuation { continuation in
                player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { done in
                    continuation.resume(returning: done)
                }
            }
            guard finished else { throw LanError.source }
        }
        try Task.checkCancellation()
        readTime()
        updateNowPlayingPlaybackState()
    }

    func prerollLAN() async -> Bool {
        guard lanManaged, player.status == .readyToPlay, player.currentItem?.status == .readyToPlay, !interrupted else { return false }
        return await withCheckedContinuation { continuation in
            player.preroll(atRate: 1) { success in continuation.resume(returning: success) }
        }
    }

    func scheduleLAN(at milliseconds: Double, position: Double, fallback: Bool) -> Bool {
        guard lanManaged, !interrupted, milliseconds.isFinite, position.isFinite, (0...172_800).contains(position),
              player.currentItem?.status == .readyToPlay else { return false }
        wantsPlayback = true
        let host = CMTime(seconds: milliseconds / 1000, preferredTimescale: 1_000_000_000)
        let media = CMTime(seconds: position, preferredTimescale: 48_000)
        if fallback {
            player.cancelPendingPrerolls()
            let token = UUID()
            lanSeek = token
            player.seek(to: media, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
                DispatchQueue.main.async {
                    guard let self, self.lanSeek == token, self.lanManaged, self.wantsPlayback else { return }
                    self.lanSeek = nil
                    if done { self.player.playImmediately(atRate: 1) }
                    else { LanListenTogetherManager.shared.failed("SYNC_FAILED", "FALLBACK_PLAY") }
                }
            }
        } else {
            player.setRate(1, time: media, atHostTime: host)
        }
        syncPlayback()
        return true
    }
}
