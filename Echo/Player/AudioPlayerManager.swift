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

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: TimeInterval
    let text: String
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
    @Published var playMode: PlayMode = .sequence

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
    var canSeek: Bool { player.currentItem?.status == .readyToPlay && duration > 0 }
    private var loadTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var cachedArtwork: MPMediaItemArtwork?

    private weak var libraryStore: LibraryStore?
    private let resolver = Resolver()
    private let lyricsClient = LyricsClient()

    init() {
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        observeSession()
        configureRemoteCommands()
        observeTime()
        player.publisher(for: \.timeControlStatus)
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
        artworkTask?.cancel()
        lyricsTask?.cancel()
        let id = backgroundID
        if id != .invalid {
            Task { @MainActor in UIApplication.shared.endBackgroundTask(id) }
        }
    }

    func attachLibraryStore(_ store: LibraryStore) {
        self.libraryStore = store
    }

    // MARK: - Playback Controls

    func play(song: Song, in newQueue: [Song]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            queue = newQueue
            if let idx = newQueue.firstIndex(where: { $0.id == song.id }) {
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
        startCurrentSong()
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
    }

    func togglePlayPause() {
        guard currentSong != nil else { return }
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
    }

    func resume() {
        guard currentSong != nil else { return }
        wantsPlayback = true
        guard !interrupted else { return }
        if player.currentItem == nil {
            if loadTask == nil {
                startCurrentSong()
            } else {
                isLoading = true
            }
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            player.play()
            syncPlayback()
        } catch {
            fail(error)
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        switch playMode {
        case .shuffle:
            if queue.count == 1 {
                currentIndex = 0
            } else {
                var nextIdx = Int.random(in: 0..<queue.count)
                if nextIdx == currentIndex {
                    nextIdx = (nextIdx + 1) % queue.count
                }
                currentIndex = nextIdx
            }
        case .sequence, .repeatOne:
            let nextIdx = ((currentIndex ?? -1) + 1) % queue.count
            currentIndex = nextIdx
        }
        startCurrentSong()
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 && canSeek {
            seek(to: 0)
            return
        }
        let prevIdx = ((currentIndex ?? 0) - 1 + queue.count) % queue.count
        currentIndex = prevIdx
        startCurrentSong()
    }

    func seek(to time: TimeInterval) {
        guard canSeek, time.isFinite else { return }
        let clamped = max(0, min(time, max(duration, 0)))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime) { [weak self, weak item = player.currentItem] finished in
            Task { @MainActor in
                guard finished, let self, let item, self.player.currentItem === item else { return }
                self.readTime()
                self.updateNowPlayingPlaybackState()
            }
        }
        currentTime = clamped
        updateCurrentLyricIndex(for: clamped)
        updateNowPlayingPlaybackState()
    }

    func removeFromQueue(at offsets: IndexSet) {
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
            currentIndex = min(old - offsets.filter { $0 < old }.count, queue.count - 1)
            startCurrentSong(autoplay: wantsPlayback)
        }
    }

    private func resetItem() {
        generation = UUID()
        endBackgroundTime()
        loadTask?.cancel()
        loadTask = nil
        lyricsTask?.cancel()
        artworkTask?.cancel()
        cachedArtwork = nil
        itemObservations.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        isLoading = false
        recorded = false
        errorMessage = nil
    }

    func stop() {
        resetItem()
        wantsPlayback = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        currentIndex = nil
        currentTime = 0
        duration = 0
        lyrics = []
        currentLyricIndex = nil
        resolvedSourceName = nil
        updateNowPlayingPlaybackState()
    }

    // MARK: - Internal Loading

    private func startCurrentSong(autoplay: Bool = true) {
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
        currentTime = 0
        duration = song.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        lyrics = []
        currentLyricIndex = nil
        resolvedSourceName = nil

        updateNowPlayingPlaybackState()
        fetchArtwork(for: song)
        fetchLyrics(for: song)

        loadTask = Task { [weak self, resolver] in
            do {
                let resolved = try await resolver.resolve(song)
                guard !Task.isCancelled, let self else { return }
                self.loadTask = nil
                self.resolvedSourceName = resolved.sourceName
                let item = AVPlayerItem(url: resolved.url)
                self.player.replaceCurrentItem(with: item)
                self.observeItem(item)
                if self.wantsPlayback { self.resume() }
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    private func endBackgroundTime() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    private func fail(_ error: Error?) {
        pause()
        loadTask = nil
        itemObservations.removeAll()
        player.replaceCurrentItem(with: nil)
        errorMessage = error?.localizedDescription ?? "音频播放失败"
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateNowPlayingPlaybackState()
    }

    private func fetchLyrics(for song: Song) {
        lyricsTask = Task { [weak self, lyricsClient] in
            do {
                let rawLines = try await lyricsClient.lyrics(song)
                guard !Task.isCancelled, let self else { return }
                let mapped = rawLines
                    .sorted(by: { $0.0 < $1.0 })
                    .enumerated()
                    .map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
                self.lyrics = mapped
                self.updateCurrentLyricIndex(for: self.currentTime)
            } catch {
                if Task.isCancelled { return }
                self?.lyrics = []
            }
        }
    }

    private func fetchArtwork(for song: Song) {
        guard let url = song.coverURL else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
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
        isPlaying = wantsPlayback && !interrupted && player.timeControlStatus == .playing
        isLoading = wantsPlayback && !interrupted && !isPlaying
        if isPlaying {
            endBackgroundTime()
            if !recorded, let song = currentSong {
                recorded = true
                libraryStore?.recordPlayed(song)
            }
        }
        readTime()
        updateNowPlayingPlaybackState()
    }

    private func observeTime() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.readTime() }
        }
    }

    private func readTime() {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let seconds = item.currentTime().seconds
        if seconds.isFinite && seconds >= 0 {
            currentTime = seconds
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
                if item.status == .failed { self.fail(item.error) }
                else { self.syncPlayback() }
            }
            .store(in: &itemObservations)
        let center = NotificationCenter.default
        center.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] note in
                guard let self, let item, self.player.currentItem === item else { return }
                self.fail(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? item.error)
            }
            .store(in: &itemObservations)
        center.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item,
                      self.wantsPlayback, !self.interrupted else { return }
                if self.playMode == .repeatOne {
                    self.player.seek(to: .zero) { [weak self, weak item] finished in
                        Task { @MainActor in
                            guard finished, let self, let item, self.player.currentItem === item,
                                  self.wantsPlayback else { return }
                            self.resume()
                        }
                    }
                } else {
                    self.next()
                }
            }
            .store(in: &itemObservations)
    }

    private func updateCurrentLyricIndex(for time: TimeInterval) {
        guard !lyrics.isEmpty else {
            currentLyricIndex = nil
            return
        }
        var active: Int?
        for (idx, line) in lyrics.enumerated() {
            if line.time <= time + 0.15 {
                active = idx
            } else {
                break
            }
        }
        if currentLyricIndex != active {
            currentLyricIndex = active
        }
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
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = song.title
        info[MPMediaItemPropertyArtist] = song.artist
        if let album = song.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
