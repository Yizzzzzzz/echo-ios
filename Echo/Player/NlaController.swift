import Foundation
import Combine

/// 属于播放器，两个入口共享任务。面板消失不取消，换歌、换词、关闭功能使旧结果失效。
@MainActor
final class NlaController: ObservableObject {
    private static let enabledKey = "echo.nla.enabled"
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: NlaController.enabledKey)
    @Published private(set) var applied = false
    @Published private(set) var status = ""
    @Published private(set) var usage = NlaUsage()
    @Published private(set) var busy = false
    @Published private(set) var unavailable = ""
    @Published private(set) var source: NlaSource?
    var canCancel: Bool { job != nil }

    private let storage = NlaStorage()
    private var job: Task<Void, Never>?
    private var restoring: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var operation = UUID()
    private var aligning = false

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
        if !value { cancel() }
        player.displayAlignment(nil)
        sourceChanged(player)
        refreshUsage()
    }

    func refreshSidecar(_ player: AudioPlayerManager) {
        // 下载可能晚于在线取词结束。重新打开面板时检查新增的旁挂歌词。
        if enabled, !busy, !applied, player.originalLyrics.isEmpty, player.lyricSourceStatus.loadState == .empty {
            sourceChanged(player)
        }
    }

    func sourceChanged(_ player: AudioPlayerManager) {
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
        guard enabled, let key = player.currentSong?.id else { return }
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
        guard enabled, !busy, let song = player.currentSong, let source, source.key == song.id,
              player.lyricSourceStatus.loadState != .loading else { return }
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
