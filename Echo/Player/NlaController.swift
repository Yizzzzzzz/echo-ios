import Foundation
import Combine
import UIKit

/// 自动全局偏移抑制表（按 song.id 持久化，仅点击撤销时写入；不影响手动逐字对齐）。
struct NlaAutoOffsetSuppressionStore {
    static let defaultKey = "echo.nla.autoOffsetSuppressed"

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = Self.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    func contains(_ songID: String) -> Bool {
        let normalized = songID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        return allIDs().contains(normalized)
    }

    func suppress(_ songID: String) {
        let normalized = songID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        var ids = allIDs()
        if ids.insert(normalized).inserted {
            defaults.set(ids.sorted(), forKey: key)
        }
    }

    func remove(_ songID: String) {
        let normalized = songID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        var ids = allIDs()
        if ids.remove(normalized) != nil {
            defaults.set(ids.sorted(), forKey: key)
        }
    }

    func allIDs() -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }
}

struct NlaAutoOffsetUndoNotice: Equatable, Sendable {
    let id: UUID
    let songID: String
    let songTitle: String
    /// 本次自动应用的偏移（秒，正值表示歌词延后）。
    let offsetSeconds: Double
    /// 自动校准前的单曲 lyricOffsetSteps，用于撤销恢复。
    let previousSteps: Int
    /// 自动应用后的 lyricOffsetSteps；撤销时当前值已被手动改动则不覆盖。
    let appliedSteps: Int
}

/// 属于播放器，两个入口共享任务。面板消失不取消，换歌、换词、关闭功能使旧结果失效。
@MainActor
final class NlaController: ObservableObject {
    private static let enabledKey = "echo.nla.enabled"
    private static let autoOffsetEnabledKey = "echo.nla.autoOffset"
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: NlaController.enabledKey)
    @Published private(set) var autoOffsetEnabled = UserDefaults.standard.bool(forKey: NlaController.autoOffsetEnabledKey)
    @Published private(set) var undoNotice: NlaAutoOffsetUndoNotice?
    @Published private(set) var applied = false
    @Published private(set) var status = ""
    @Published private(set) var usage = NlaUsage()
    @Published private(set) var busy = false
    @Published private(set) var unavailable = ""
    @Published private(set) var source: NlaSource?
    var canCancel: Bool { job != nil }

    private let storage = NlaStorage()
    private let suppressionStore = NlaAutoOffsetSuppressionStore()
    private var job: Task<Void, Never>?
    private var restoring: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var operation = UUID()
    private var aligning = false

    // 自动全局偏移使用独立任务与代次，不占用手动入口 busy/job/status 状态。
    private var autoOffsetJob: Task<Void, Never>?
    private var autoOffsetToken = UUID()
    private var undoDismissTask: Task<Void, Never>?
    private var lastSongID: String?
    private var probedPlaybackKey: String?

    func refreshUsage() {
        checking?.cancel()
        checking = Task { [storage] in
            let value = await Task.detached(priority: .utility) { storage.usage() }.value
            if !Task.isCancelled { usage = value }
        }
    }

    func setEnabled(_ value: Bool, player: AudioPlayerManager) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        if !value {
            cancel()
            cancelAutoOffset()
            dismissUndoNotice()
            probedPlaybackKey = nil
        }
        player.displayAlignment(nil)
        sourceChanged(player)
        refreshUsage()
    }

    func setAutoOffsetEnabled(_ value: Bool, player: AudioPlayerManager) {
        autoOffsetEnabled = value
        UserDefaults.standard.set(value, forKey: Self.autoOffsetEnabledKey)
        if !value {
            cancelAutoOffset()
            dismissUndoNotice()
            probedPlaybackKey = nil
            return
        }
        probedPlaybackKey = nil
        guard enabled, !busy, !applied, let song = player.currentSong,
              let source, source.key == song.id else { return }
        scheduleAutoOffsetIfEligible(
            player: player,
            song: song,
            source: source,
            original: player.originalLyrics,
            sidecar: player.alignmentSidecar(for: song.id)
        )
    }

    func undoAutoOffset(_ player: AudioPlayerManager) {
        guard let notice = undoNotice else { return }
        dismissUndoNotice()
        suppressionStore.suppress(notice.songID)
        // 提示存续期间用户已手动微调时，撤销只记抑制表，不覆盖手动值。
        if player.currentSong?.id == notice.songID {
            if player.lyricOffsetSteps == notice.appliedSteps {
                player.setLyricOffset(notice.previousSteps)
            }
        } else if UserDefaults.standard.integer(forKey: "lyrics.offset." + notice.songID) == notice.appliedSteps {
            UserDefaults.standard.set(notice.previousSteps, forKey: "lyrics.offset." + notice.songID)
        }
    }

    func dismissUndoNotice() {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        undoNotice = nil
    }

    private func cancelAutoOffset() {
        autoOffsetJob?.cancel()
        autoOffsetJob = nil
        autoOffsetToken = UUID()
    }

    private func presentUndoNotice(_ notice: NlaAutoOffsetUndoNotice) {
        undoDismissTask?.cancel()
        undoNotice = notice
        let id = notice.id
        undoDismissTask = Task { [weak self] in
            let nanoseconds = UInt64(NlaAutoOffsetConfig.undoNoticeDurationSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self, self.undoNotice?.id == id else { return }
            self.undoNotice = nil
            self.undoDismissTask = nil
        }
    }

    private func autoOffsetEnvironmentEligible(player: AudioPlayerManager, song: Song) -> Bool {
        guard song.platform != .ximalaya else { return false }
        let songID = song.id
        guard enabled, autoOffsetEnabled, !busy, !applied else { return false }
        guard player.lyricSourceStatus.loadState != .loading else { return false }
        guard player.lyricOffsetSteps == 0 else { return false }
        guard !LyricsOverrideStore.hasOverride(for: songID) else { return false }
        // 云端与局域网房间内都不自动写偏移（房主偏移会广播，听众叠加会重复校准）。
        guard !ListenTogetherCoordinator.shared.isInAnyRoom else { return false }
        // 固定音源时本地/缓存文件可能与实际播放版本不一致，无法确认一致则跳过自动校准。
        guard FixedAudioSourceStore.source(for: song) == .auto else { return false }
        guard !DlnaCastManager.shared.isCasting else { return false }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        guard UIApplication.shared.applicationState == .active else { return false }
        guard !suppressionStore.contains(songID) else { return false }
        return true
    }

    private func scheduleAutoOffsetIfEligible(
        player: AudioPlayerManager,
        song: Song,
        source: NlaSource,
        original: [LyricLine],
        sidecar: URL?
    ) {
        // 仅有旁挂歌词而播放器未展示时不校准，避免无歌词却提示成功且偏移影响下次取词。
        guard !original.isEmpty else { return }
        guard autoOffsetEnvironmentEligible(player: player, song: song) else { return }
        guard source.lines.count >= NlaAutoOffsetConfig.minTotalValidLines else { return }

        let probeKey = "\(source.key)|\(source.fingerprint)"
        guard probedPlaybackKey != probeKey else { return }

        // 先快速判断模型与发音表文件是否都在本地（完整校验在后台 verify() 完成，绝不自动下载）。
        let fm = FileManager.default
        guard NlaArtifact.required.allSatisfy({ fm.fileExists(atPath: storage.file($0).path) }) else { return }

        probedPlaybackKey = probeKey
        cancelAutoOffset()
        let token = autoOffsetToken
        let audio = player.alignmentAudio(for: song)

        autoOffsetJob = Task(priority: .utility) { [weak self, weak player, storage] in
            defer {
                if let self, self.autoOffsetToken == token {
                    self.autoOffsetJob = nil
                }
            }
            guard let localURL = await audio.localReadyURL() else { return }
            guard !Task.isCancelled else { return }

            let estimate: NlaGlobalOffsetEstimate?
            do {
                estimate = try await NlaWorker.shared.estimateGlobalOffset(
                    source,
                    audio: audio,
                    localURL: localURL,
                    storage: storage
                )
            } catch {
                return
            }

            guard !Task.isCancelled, let estimate else { return }
            guard let self, let player,
                  self.autoOffsetToken == token,
                  self.autoOffsetEnvironmentEligible(player: player, song: song),
                  player.currentSong?.id == song.id,
                  player.originalLyrics == original,
                  player.alignmentSidecar(for: song.id) == sidecar,
                  self.source?.fingerprint == source.fingerprint else {
                return
            }
            let previousSteps = player.lyricOffsetSteps
            let netOffsetSeconds = estimate.offsetSeconds - player.lyricDefaultOffset
            guard abs(netOffsetSeconds) >= NlaAutoOffsetConfig.minOffsetSeconds,
                  abs(netOffsetSeconds) <= NlaAutoOffsetConfig.maxOffsetSeconds else {
                return
            }
            let deltaSteps = Int((netOffsetSeconds * 10.0).rounded())
            guard deltaSteps != 0 else { return }
            // 正 offset 表示歌词延后显示，与 AudioPlayerManager.setLyricOffset / LyricTimeline 语义一致。
            player.setLyricOffset(previousSteps + deltaSteps)
            let appliedDelta = Double(player.lyricOffsetSteps - previousSteps) / 10.0
            guard appliedDelta != 0 else { return }
            self.presentUndoNotice(NlaAutoOffsetUndoNotice(
                id: UUID(),
                songID: song.id,
                songTitle: song.title,
                offsetSeconds: appliedDelta,
                previousSteps: previousSteps,
                appliedSteps: player.lyricOffsetSteps
            ))
        }
    }

    func refreshSidecar(_ player: AudioPlayerManager) {
        // 下载可能晚于在线取词结束。重新打开面板时检查新增的旁挂歌词。
        if enabled, !busy, !applied, player.originalLyrics.isEmpty, player.lyricSourceStatus.loadState == .empty {
            sourceChanged(player)
        }
    }

    func sourceChanged(_ player: AudioPlayerManager) {
        let currentSongID = player.currentSong?.id
        if currentSongID != lastSongID {
            lastSongID = currentSongID
            probedPlaybackKey = nil
            dismissUndoNotice()
        }
        cancelAutoOffset()
        restoring?.cancel()
        if aligning {
            // forward 可能稍后才退出。立即作废旧代次，允许下一首歌独立恢复或排队对齐。
            job?.cancel()
            operation = UUID()
            job = nil
            busy = false
            aligning = false
        }
        if !busy { status = "" }
        applied = false
        source = nil
        unavailable = "当前没有正在播放的歌曲"
        guard enabled, let key = currentSongID else { return }
        if player.currentSong?.platform == .ximalaya {
            unavailable = "喜马拉雅有声内容不支持逐字对齐"
            return
        }
        let original = player.originalLyrics
        let sidecar = player.alignmentSidecar(for: key)
        unavailable = "正在检查歌词…"
        restoring = Task { [weak player, storage] in
            let result = await Task.detached(priority: .utility) {
                Result { () -> (NlaSource, [LyricLine]?) in
                    let source = try NlaSource.load(key: key, original: original, sidecar: sidecar)
                    return (source, storage.cached(source))
                }
            }.value
            guard !Task.isCancelled, enabled, let player, player.currentSong?.id == key,
                  original == player.originalLyrics, sidecar == player.alignmentSidecar(for: key) else { return }
            switch result {
            case .failure(let error):
                unavailable = error.localizedDescription
            case .success(let (input, overlay)):
                source = input
                unavailable = ""
                if let overlay {
                    player.displayAlignment(overlay)
                    applied = true
                } else if let song = player.currentSong, song.id == key {
                    // 若完整音频缓存在切歌/取词之后才落盘，当前 CacheStore 无落盘通知，待后续接入后再触发。
                    scheduleAutoOffsetIfEligible(
                        player: player,
                        song: song,
                        source: input,
                        original: original,
                        sidecar: sidecar
                    )
                }
            }
        }
    }

    func cancel() {
        guard let job else { return }
        status = "正在取消…"
        job.cancel()
    }

    private func begin() -> (UUID, NlaProgress) {
        let token = UUID()
        operation = token
        busy = true
        return (token, { [weak self] message in
            Task { @MainActor in
                guard let self, self.operation == token, self.job?.isCancelled == false else { return }
                self.status = message
            }
        })
    }

    private func finish(_ message: String, token: UUID) {
        guard operation == token else { return }
        operation = UUID()
        status = message
        busy = false
        aligning = false
        job = nil
        refreshUsage()
    }

    func download(base: String) {
        guard enabled, !busy else { return }
        cancelAutoOffset()
        let (token, update) = begin()
        status = "正在下载模型与发音表并校验 SHA-256…"
        job = Task { [storage] in
            do {
                try await NlaDownload.models(base: base, storage: storage, progress: update)
                try Task.checkCancellation()
                finish("模型与发音表下载并 SHA-256 校验通过", token: token)
            } catch {
                finish(Task.isCancelled ? "已取消下载" : "下载失败，\(error.localizedDescription)", token: token)
            }
        }
    }

    func align(_ player: AudioPlayerManager) {
        guard enabled, !busy, let song = player.currentSong, song.platform != .ximalaya, let source, source.key == song.id,
              player.lyricSourceStatus.loadState != .loading else { return }
        // 手动对齐无视自动开关与抑制表；若有在途自动探测则立即取消，让出 NlaWorker。
        cancelAutoOffset()
        let original = player.originalLyrics
        let sidecar = player.alignmentSidecar(for: song.id)
        let audio = player.alignmentAudio(for: song)
        aligning = true
        let (token, update) = begin()
        status = "正在对齐当前歌曲《\(song.title)》…"
        // 两个入口均在恢复缓存结束后才可点击。已显示缓存时，点击总是重新推理。
        job = Task { [weak player, storage] in
            var pending: NlaStorage.Pending?
            do {
                let yrc = try await NlaWorker.shared.align(source, audio: audio, storage: storage, progress: update)
                let staged = try await NlaWorker.shared.run { try storage.stage(yrc, source: source) }
                pending = staged
                try Task.checkCancellation()
                guard operation == token, enabled, let player, player.currentSong?.id == song.id,
                      player.originalLyrics == original, player.lyricSourceStatus.loadState != .loading,
                      player.alignmentSidecar(for: song.id) == sidecar else { throw CancellationError() }
                player.displayAlignment(try staged.commit())
                applied = true
                finish("逐字对齐完成", token: token)
                player.showPlayerToast(status)
            } catch {
                if let pending { Task.detached(priority: .utility) { pending.discard() } }
                finish(Task.isCancelled || error is CancellationError ? "已取消对齐" : "对齐失败，\(error.localizedDescription)",
                       token: token)
            }
        }
    }

    func remove(_ player: AudioPlayerManager, all: Bool) {
        guard !busy, all || player.currentSong != nil else { return }
        cancelAutoOffset()
        let key = all ? nil : player.currentSong?.id
        let (token, _) = begin()
        status = "正在清理…"
        Task { [weak player, storage] in
            do {
                try await NlaWorker.shared.run { try storage.remove(key: key) }
                if let player, all || player.currentSong?.id == key {
                    player.displayAlignment(nil)
                    sourceChanged(player)
                }
                finish(all ? "已清理模型文件与逐字对齐缓存" : (player?.currentSong?.id == key ? "已撤销逐字对齐，恢复原始歌词" : ""),
                       token: token)
            } catch { finish("清理失败，\(error.localizedDescription)", token: token) }
        }
    }
}
