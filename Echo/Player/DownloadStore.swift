import Foundation
import Combine
import CryptoKit
import Network
import UserNotifications

enum DownloadStatus: String, Codable, Equatable, Sendable {
    case queued
    case resolving
    case downloading
    case paused
    case completed
    case failed
}

struct DownloadItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { song.id }
    let song: Song
    var status: DownloadStatus
    var progress: Double
    var fileSize: Int64
    var filename: String?
    var quality: String
    var errorMessage: String?
    var addedAt: Date
    var completedAt: Date?
}

/// Pure scheduling helper for unit testing max-concurrency queue decisions.
enum DownloadQueuePlanner {
    static func isDownloadAllowed(for platform: Platform) -> Bool {
        switch platform {
        case .ximalaya: return false
        case .kugou, .kuwo, .netease, .bilibili, .migu, .qq: return true
        }
    }

    static func isDownloadAllowed(forSongId songId: String) -> Bool {
        !songId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("ximalaya:")
    }

    static func filteringDisallowedItems(_ items: [DownloadItem]) -> (allowed: [DownloadItem], removed: [DownloadItem]) {
        var allowed: [DownloadItem] = []
        var removed: [DownloadItem] = []
        for item in items {
            if isDownloadAllowed(for: item.song.platform) && isDownloadAllowed(forSongId: item.id) {
                allowed.append(item)
            } else {
                removed.append(item)
            }
        }
        return (allowed, removed)
    }

    static func nextToStart(items: [DownloadItem], maxConcurrent: Int) -> [String] {
        let activeCount = items.filter { $0.status == .resolving || $0.status == .downloading }.count
        let available = max(0, maxConcurrent - activeCount)
        guard available > 0 else { return [] }
        return items
            .filter { $0.status == .queued && isDownloadAllowed(for: $0.song.platform) }
            .sorted { $0.addedAt < $1.addedAt }
            .prefix(available)
            .map(\.id)
    }
}

private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Int, Int64, Int64) -> Void)?
    var onFinished: ((Int, URL, URLResponse?) -> Void)?
    var onError: ((Int, Error) -> Void)?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress?(downloadTask.taskIdentifier, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // Move to a temporary file immediately because iOS deletes `location` once this delegate returns.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: temp)
            onFinished?(downloadTask.taskIdentifier, temp, downloadTask.response)
        } catch {
            onError?(downloadTask.taskIdentifier, error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onError?(task.taskIdentifier, error)
        }
    }
}

@MainActor
final class DownloadStore: ObservableObject {
    static let maxConcurrent = 3
    /// 098 下载完成/失败本地通知开关
    static let notifyEnabledKey = "echo.download.notifyEnabled"
    /// 123 仅 Wi-Fi 下载开关
    static let wifiOnlyKey = "echo.download.wifiOnly"
    private static let wifiBlockedErrorMessage = "当前为蜂窝网络，已开启仅 Wi-Fi 下载"

    @Published private(set) var items: [DownloadItem] = []

    let directory: URL
    private let resumeDir: URL
    private let indexURL: URL
    private let resolver = Resolver()
    private let delegate = DownloadSessionDelegate()
    private let pathMonitor = NWPathMonitor()
    private var isCellularWithoutWifi = false
    private lazy var defaultSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.allowsCellularAccess = true
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()
    private lazy var wifiOnlySession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.allowsCellularAccess = false
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()
    private var activeSession: URLSession {
        UserDefaults.standard.bool(forKey: Self.wifiOnlyKey) ? wifiOnlySession : defaultSession
    }

    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var taskIdToSongId: [Int: String] = [:]
    private var resolveTasks: [String: Task<Void, Never>] = [:]
    /// 121 记录单曲已自动换源/降质重试次数，避免无限循环
    private var autoRetryCount: [String: Int] = [:]

    init(directory: URL? = nil) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let base = directory ?? docs.appendingPathComponent("Downloads", isDirectory: true)
        self.directory = base
        self.resumeDir = base.appendingPathComponent("Resume", isDirectory: true)
        self.indexURL = base.appendingPathComponent("downloads.json")
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        try? fm.createDirectory(at: resumeDir, withIntermediateDirectories: true)

        delegate.onProgress = { [weak self] taskId, written, expected in
            Task { @MainActor [weak self] in
                self?.handleProgress(taskId: taskId, written: written, expected: expected)
            }
        }
        delegate.onFinished = { [weak self] taskId, tempURL, response in
            Task { @MainActor [weak self] in
                self?.handleFinished(taskId: taskId, tempURL: tempURL, response: response)
            }
        }
        delegate.onError = { [weak self] taskId, error in
            Task { @MainActor [weak self] in
                self?.handleError(taskId: taskId, error: error)
            }
        }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let cellularOnly = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            let onWifi = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCellularWithoutWifi = cellularOnly
                if onWifi {
                    self.resumeWifiBlockedItems()
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "echo.download.network"))

        restore()
    }

    deinit {
        pathMonitor.cancel()
    }

    static func requestNotificationPermissionIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private func postDownloadNotification(title: String, body: String, songId: String) {
        guard UserDefaults.standard.bool(forKey: Self.notifyEnabledKey) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "echo.download.\(songId).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    var downloadedItems: [DownloadItem] {
        items.filter { $0.status == .completed }
            .sorted { ($0.completedAt ?? $0.addedAt) > ($1.completedAt ?? $1.addedAt) }
    }

    var activeItems: [DownloadItem] {
        items.filter { $0.status != .completed }
            .sorted { $0.addedAt > $1.addedAt }
    }

    var totalDownloadedSize: Int64 {
        downloadedItems.reduce(0) { $0 + $1.fileSize }
    }

    func item(for songId: String) -> DownloadItem? {
        items.first { $0.id == songId }
    }

    func isDownloaded(_ songId: String) -> Bool {
        localFileURL(for: songId) != nil
    }

    // 只取下载记录中的路径，供后台读取旁挂歌词，避免在主线程访问文件系统。
    func completedFileURL(for songId: String) -> URL? {
        guard DownloadQueuePlanner.isDownloadAllowed(forSongId: songId) else { return nil }
        guard let item = items.first(where: { $0.id == songId && $0.status == .completed }),
              let filename = item.filename else { return nil }
        return directory.appendingPathComponent(filename)
    }

    func localFileURL(for songId: String) -> URL? {
        guard DownloadQueuePlanner.isDownloadAllowed(forSongId: songId) else { return nil }
        guard let url = completedFileURL(for: songId) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func isDownloadAllowed(for song: Song) -> Bool {
        DownloadQueuePlanner.isDownloadAllowed(for: song.platform)
    }

    @discardableResult
    func enqueue(_ song: Song, quality: String = AudioQuality.high.rawValue) -> Bool {
        guard Self.isDownloadAllowed(for: song) else {
            return false
        }
        if let existing = items.firstIndex(where: { $0.id == song.id }) {
            if items[existing].status == .failed || items[existing].status == .paused {
                items[existing].status = .queued
                items[existing].errorMessage = nil
                items[existing].quality = quality
                persist()
                pumpQueue()
                return true
            }
            return false
        }
        items.append(DownloadItem(
            song: song,
            status: .queued,
            progress: 0,
            fileSize: 0,
            filename: nil,
            quality: quality,
            errorMessage: nil,
            addedAt: Date(),
            completedAt: nil
        ))
        persist()
        pumpQueue()
        return true
    }

    func pause(songId: String) {
        guard let idx = items.firstIndex(where: { $0.id == songId }) else { return }
        resolveTasks[songId]?.cancel()
        resolveTasks.removeValue(forKey: songId)

        if let task = activeTasks.removeValue(forKey: songId) {
            taskIdToSongId.removeValue(forKey: task.taskIdentifier)
            let resumeFile = resumeURL(for: songId)
            task.cancel { [weak self] data in
                guard let data else { return }
                Task { @MainActor in
                    guard let self,
                          self.items.first(where: { $0.id == songId })?.status == .paused else { return }
                    try? data.write(to: resumeFile, options: .atomic)
                }
            }
        }
        if items[idx].status != .completed {
            items[idx].status = .paused
            items[idx].errorMessage = nil
            persist()
            pumpQueue()
        }
    }

    func cancel(songId: String) {
        resolveTasks[songId]?.cancel()
        resolveTasks.removeValue(forKey: songId)
        if let task = activeTasks.removeValue(forKey: songId) {
            taskIdToSongId.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        try? FileManager.default.removeItem(at: resumeURL(for: songId))
        if let idx = items.firstIndex(where: { $0.id == songId }) {
            if let filename = items[idx].filename {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename))
            }
            items.remove(at: idx)
            persist()
            pumpQueue()
        }
    }

    func deleteDownloaded(songId: String) {
        cancel(songId: songId)
    }

    /// 仅删除确认时冻结的已完成下载 ID 集合，确认等待期间新完成的下载不受影响。
    func clearDownloaded(ids: Set<String>) {
        let completedIds = downloadedItems.map(\.id).filter { ids.contains($0) }
        for id in completedIds {
            if let idx = items.firstIndex(where: { $0.id == id }) {
                if let filename = items[idx].filename {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename))
                }
                items.remove(at: idx)
            }
        }
        persist()
    }

    @discardableResult
    func sweepOrphans() -> Int64 {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        let known = Set(items.compactMap(\.filename)).union(["downloads.json", "Resume"])
        var freed: Int64 = 0
        for url in contents where !known.contains(url.lastPathComponent) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            if (try? fm.removeItem(at: url)) != nil {
                freed += size
            }
        }
        return freed
    }

    // MARK: - Queue Execution

    private func pumpQueue() {
        let toStart = DownloadQueuePlanner.nextToStart(items: items, maxConcurrent: Self.maxConcurrent)
        for songId in toStart {
            startDownload(songId: songId)
        }
    }

    private func resumeWifiBlockedItems() {
        var changed = false
        for idx in items.indices where items[idx].status == .paused && items[idx].errorMessage == Self.wifiBlockedErrorMessage {
            items[idx].status = .queued
            items[idx].errorMessage = nil
            changed = true
        }
        if changed {
            persist()
            pumpQueue()
        }
    }

    private func startDownload(songId: String) {
        guard let idx = items.firstIndex(where: { $0.id == songId }) else { return }
        guard Self.isDownloadAllowed(for: items[idx].song) else {
            cancel(songId: songId)
            return
        }

        if UserDefaults.standard.bool(forKey: Self.wifiOnlyKey) && isCellularWithoutWifi {
            items[idx].status = .paused
            items[idx].errorMessage = Self.wifiBlockedErrorMessage
            persist()
            return
        }

        // If resume data exists, resume directly without re-resolving.
        let rURL = resumeURL(for: songId)
        if let resumeData = try? Data(contentsOf: rURL), !resumeData.isEmpty {
            try? FileManager.default.removeItem(at: rURL)
            let task = activeSession.downloadTask(withResumeData: resumeData)
            items[idx].status = .downloading
            activeTasks[songId] = task
            taskIdToSongId[task.taskIdentifier] = songId
            persist()
            task.resume()
            return
        }

        let song = items[idx].song
        let quality = items[idx].quality
        items[idx].status = .resolving
        persist()

        resolveTasks[songId] = Task { [weak self, resolver] in
            // 121 解析失败时自动降质重试（flac -> 320k -> 128k），复用 Resolver 竞速
            let initialQuality = AudioQuality.from(raw: quality)
            var candidates: [AudioQuality] = [initialQuality]
            var q = initialQuality
            while q.downgraded != q {
                q = q.downgraded
                candidates.append(q)
            }
            var resolvedAudio: ResolvedAudio?
            var usedQuality = initialQuality
            var lastError: Error?
            for candidate in candidates {
                if Task.isCancelled { return }
                do {
                    resolvedAudio = try await resolver.resolve(song, quality: candidate.rawValue, mode: .download)
                    usedQuality = candidate
                    break
                } catch {
                    lastError = error
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.resolveTasks.removeValue(forKey: songId)
            guard let i = self.items.firstIndex(where: { $0.id == songId }),
                  self.items[i].status == .resolving else { return }
            if let resolved = resolvedAudio {
                let cookie = BiliStreamPolicy.isBiliStreamURL(resolved.url)
                    ? PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .bilibili)
                    : nil
                let headers = BiliStreamPolicy.resolvedHeaders(
                    for: resolved.url,
                    baseHeaders: resolved.headers,
                    biliCookie: cookie
                )
                let task: URLSessionDownloadTask
                if headers.isEmpty {
                    task = self.activeSession.downloadTask(with: resolved.url)
                } else {
                    var request = URLRequest(url: resolved.url)
                    for (key, value) in headers {
                        request.setValue(value, forHTTPHeaderField: key)
                    }
                    task = self.activeSession.downloadTask(with: request)
                }
                self.items[i].status = .downloading
                self.items[i].quality = usedQuality.rawValue
                self.activeTasks[songId] = task
                self.taskIdToSongId[task.taskIdentifier] = songId
                self.persist()
                task.resume()
            } else {
                let reason = lastError?.localizedDescription ?? "所有音源与音质均解析失败"
                self.items[i].status = .failed
                self.items[i].errorMessage = "解析失败（已尝试降质）：\(reason)"
                self.postDownloadNotification(
                    title: "下载失败",
                    body: "\(self.items[i].song.title)：\(reason)",
                    songId: songId
                )
                self.persist()
                self.pumpQueue()
            }
        }
    }

    private func handleProgress(taskId: Int, written: Int64, expected: Int64) {
        guard let songId = taskIdToSongId[taskId],
              let idx = items.firstIndex(where: { $0.id == songId }) else { return }
        if expected > 0 {
            items[idx].progress = min(1, max(0, Double(written) / Double(expected)))
            items[idx].fileSize = expected
        }
    }

    private func handleFinished(taskId: Int, tempURL: URL, response: URLResponse?) {
        guard let songId = taskIdToSongId.removeValue(forKey: taskId) else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }
        activeTasks.removeValue(forKey: songId)
        guard let idx = items.firstIndex(where: { $0.id == songId }) else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            // 121 直链过期（403/404/410）时自动降质重解析重试一次
            let retries = autoRetryCount[songId, default: 0]
            if [403, 404, 410].contains(http.statusCode) && retries < 1 {
                autoRetryCount[songId] = retries + 1
                try? FileManager.default.removeItem(at: resumeURL(for: songId))
                let downgraded = AudioQuality.from(raw: items[idx].quality).downgraded
                items[idx].quality = downgraded.rawValue
                items[idx].status = .queued
                items[idx].errorMessage = nil
                persist()
                pumpQueue()
                return
            }
            items[idx].status = .failed
            let msg = "下载失败（HTTP \(http.statusCode)）"
            items[idx].errorMessage = msg
            postDownloadNotification(
                title: "下载失败",
                body: "\(items[idx].song.title)：\(msg)",
                songId: songId
            )
            persist()
            pumpQueue()
            return
        }
        let ext = Self.fileExtension(response: response, quality: items[idx].quality)
        let baseName = DownloadNamingSettings.renderBaseFilename(song: items[idx].song)
        let candidateFilename = "\(baseName).\(ext)"
        let filename: String
        if items.contains(where: { $0.id != songId && $0.filename == candidateFilename }) {
            filename = CacheStore.safeFilename(songId: songId, ext: ext)
        } else {
            filename = candidateFilename
        }
        let dest = directory.appendingPathComponent(filename)
        let fm = FileManager.default
        do {
            let tempSize = ((try? fm.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard tempSize > 0 else {
                try? fm.removeItem(at: tempURL)
                items[idx].status = .failed
                items[idx].errorMessage = "下载文件为空（0 字节）"
                persist()
                pumpQueue()
                return
            }
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: tempURL, to: dest)
            let size = ((try? fm.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? tempSize
            autoRetryCount.removeValue(forKey: songId)
            items[idx].status = .completed
            items[idx].progress = 1
            items[idx].fileSize = size
            items[idx].filename = filename
            items[idx].completedAt = Date()
            items[idx].errorMessage = nil
            postDownloadNotification(
                title: "下载完成",
                body: "\(items[idx].song.title) - \(items[idx].song.artist)",
                songId: songId
            )
            // 125 旁挂歌词（嵌入歌词开关在无标签写入器时降级为旁挂 .lrc）
            if DownloadNamingSettings.saveSidecarLyrics || DownloadNamingSettings.embedLyrics {
                let completedSong = items[idx].song
                let lrcURL = dest.deletingPathExtension().appendingPathExtension("lrc")
                Task {
                    let client = LyricsClient()
                    if let lines = try? await client.lyrics(completedSong, preferWords: false), !lines.isEmpty {
                        let lrcText = LyricsClient.formatLRC(lines)
                        try? lrcText.write(to: lrcURL, atomically: true, encoding: .utf8)
                    }
                }
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            items[idx].status = .failed
            items[idx].errorMessage = error.localizedDescription
            postDownloadNotification(
                title: "下载失败",
                body: "\(items[idx].song.title)：\(error.localizedDescription)",
                songId: songId
            )
        }
        persist()
        pumpQueue()
    }

    private func handleError(taskId: Int, error: Error) {
        guard let songId = taskIdToSongId.removeValue(forKey: taskId) else { return }
        activeTasks.removeValue(forKey: songId)
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? resumeData.write(to: resumeURL(for: songId), options: .atomic)
        }
        if let idx = items.firstIndex(where: { $0.id == songId }) {
            items[idx].status = .failed
            items[idx].errorMessage = error.localizedDescription
            postDownloadNotification(
                title: "下载失败",
                body: "\(items[idx].song.title)：\(error.localizedDescription)",
                songId: songId
            )
            persist()
            pumpQueue()
        }
    }

    // MARK: - Persistence

    private func resumeURL(for songId: String) -> URL {
        let hash = SHA256.hash(data: Data(songId.utf8)).map { String(format: "%02x", $0) }.joined()
        return resumeDir.appendingPathComponent("\(hash).resume")
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: indexURL),
              let rawDecoded = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        let fm = FileManager.default
        let filtered = DownloadQueuePlanner.filteringDisallowedItems(rawDecoded)
        for removed in filtered.removed {
            try? fm.removeItem(at: resumeURL(for: removed.id))
            if let name = removed.filename {
                let fileURL = directory.appendingPathComponent(name)
                try? fm.removeItem(at: fileURL)
                try? fm.removeItem(at: fileURL.deletingPathExtension().appendingPathExtension("lrc"))
            }
        }
        var decoded = filtered.allowed
        for i in decoded.indices {
            if decoded[i].status == .downloading || decoded[i].status == .resolving {
                // 122 App 重启后自动恢复上次未完成的下载任务
                decoded[i].status = .queued
            } else if decoded[i].status == .completed {
                if let name = decoded[i].filename,
                   !fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
                    decoded[i].status = .failed
                    decoded[i].errorMessage = "本地文件已丢失"
                }
            }
        }
        items = decoded
        if !filtered.removed.isEmpty {
            persist()
        }
        pumpQueue()
    }

    private static func fileExtension(response: URLResponse?, quality: String) -> String {
        if let url = response?.url {
            let ext = url.pathExtension.lowercased()
            if ext == "m4s" { return "m4a" }
            if ["mp3", "m4a", "flac", "wav", "aac", "ogg", "mp4"].contains(ext) { return ext }
        }
        if let mime = response?.mimeType?.lowercased() {
            if mime.contains("flac") { return "flac" }
            if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
            if mime.contains("wav") { return "wav" }
        }
        return quality == "flac" ? "flac" : "mp3"
    }
}
