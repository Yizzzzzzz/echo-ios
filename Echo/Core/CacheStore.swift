import AVFoundation
import Foundation
import CryptoKit

enum CacheBehaviorSettings {
    static let prefetchNextEnabledKey = "echo.cache.prefetchNext"
    static let prefetchWifiOnlyKey = "echo.cache.prefetchWifiOnly.v2"
    static let streamCacheEnabledKey = "echo.cache.streamCache"

    static var prefetchNextEnabled: Bool {
        get { UserDefaults.standard.object(forKey: prefetchNextEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: prefetchNextEnabledKey) }
    }

    static var prefetchWifiOnly: Bool {
        get { prefetchWifiOnly(in: .standard) }
        set { setPrefetchWifiOnly(newValue, in: .standard) }
    }

    static func prefetchWifiOnly(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: prefetchWifiOnlyKey) as? Bool ?? false
    }

    static func setPrefetchWifiOnly(_ value: Bool, in defaults: UserDefaults) {
        defaults.set(value, forKey: prefetchWifiOnlyKey)
    }

    static var streamCacheEnabled: Bool {
        get { UserDefaults.standard.object(forKey: streamCacheEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: streamCacheEnabledKey) }
    }
}

enum CacheSizeCap: Int64, CaseIterable, Identifiable, Sendable {
    case mb500 = 524_288_000        // 500 MB
    case gb1   = 1_073_741_824      // 1 GB
    case gb2   = 2_147_483_648      // 2 GB
    case unlimited = 0

    var id: Int64 { rawValue }

    var displayName: String {
        switch self {
        case .mb500: return "500 MB"
        case .gb1: return "1 GB"
        case .gb2: return "2 GB"
        case .unlimited: return "无限制"
        }
    }

    static let storageKey = "echo.cache.cap.bytes"

    static var current: CacheSizeCap {
        get {
            guard UserDefaults.standard.object(forKey: storageKey) != nil else { return .gb1 }
            let raw = Int64(UserDefaults.standard.integer(forKey: storageKey))
            return CacheSizeCap(rawValue: raw) ?? .gb1
        }
        set {
            UserDefaults.standard.set(Int(newValue.rawValue), forKey: storageKey)
        }
    }
}

struct CacheEntry: Codable, Equatable, Sendable {
    let songId: String
    let filename: String
    let size: Int64
    var lastAccessedAt: Date
}

/// Cross-platform unified identity key for audio caching so the same song
/// resolved from different platforms shares one cache entry.
enum AudioCacheKey {
    static func identityKey(for song: Song) -> String {
        if song.platform == .bilibili || song.platform == .ximalaya { return song.id }
        let title = normalize(song.title)
        let artist = normalize(song.artist)
        guard !title.isEmpty, !artist.isEmpty else {
            return song.id
        }
        return "song:\(title)|\(artist)"
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Pure LRU eviction logic extracted for unit testing.
enum CacheEviction {
    /// Returns the entries to evict (oldest `lastAccessedAt` first) so total size <= `capBytes`.
    /// When `capBytes <= 0`, nothing is evicted (unlimited).
    static func entriesToEvict(entries: [CacheEntry], capBytes: Int64) -> [CacheEntry] {
        guard capBytes > 0 else { return [] }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > capBytes else { return [] }
        let sorted = entries.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
        var evicted: [CacheEntry] = []
        for entry in sorted {
            if total <= capBytes { break }
            evicted.append(entry)
            total -= entry.size
        }
        return evicted
    }
}

actor CacheStore {
    static let shared = CacheStore()

    let directory: URL
    private let indexURL: URL
    private var index: [String: CacheEntry] = [:]
    private var inFlight: Set<String> = []
    /// Per-key invalidation generation so an in-flight prefetch cannot commit stale audio after a manual source switch.
    private var generations: [String: UInt64] = [:]

    static func isAudioCachingAllowed(for songId: String) -> Bool {
        !songId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("ximalaya:")
    }

    static func isAudioCachingAllowed(for song: Song) -> Bool {
        switch song.platform {
        case .ximalaya: return false
        case .kugou, .kuwo, .netease, .bilibili, .migu, .qq: return true
        }
    }

    init(directory: URL? = nil) {
        let fm = FileManager.default
        let base = directory ?? (fm.urls(for: .cachesDirectory, in: .userDomainMask).first
                                 ?? fm.temporaryDirectory).appendingPathComponent("EchoAudioCache", isDirectory: true)
        self.directory = base
        self.indexURL = base.appendingPathComponent("index.json")
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           var decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            var purged = false
            for (key, entry) in decoded where !Self.isAudioCachingAllowed(for: key) {
                try? fm.removeItem(at: base.appendingPathComponent(entry.filename))
                decoded.removeValue(forKey: key)
                purged = true
            }
            self.index = decoded
            if purged, let encoded = try? JSONEncoder().encode(decoded) {
                try? encoded.write(to: indexURL, options: .atomic)
            }
        }
    }

    func cachedFileURL(for songId: String) -> URL? {
        guard Self.isAudioCachingAllowed(for: songId) else { return nil }
        guard var entry = index[songId] else { return nil }
        let url = directory.appendingPathComponent(entry.filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            index.removeValue(forKey: songId)
            persistIndex()
            return nil
        }
        entry.lastAccessedAt = Date()
        index[songId] = entry
        persistIndex()
        return url
    }

    func cachedFileURL(for song: Song) -> URL? {
        guard Self.isAudioCachingAllowed(for: song) else { return nil }
        let unifiedKey = AudioCacheKey.identityKey(for: song)
        if let hit = cachedFileURL(for: unifiedKey) {
            return hit
        }
        if unifiedKey != song.id, let legacyHit = cachedFileURL(for: song.id) {
            return legacyHit
        }
        return nil
    }

    func partFileURL(for songId: String) -> URL {
        let digest = SHA256.hash(data: Data(songId.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).part")
    }

    static func effectiveDownloadHeaders(
        for url: URL,
        baseHeaders: [String: String] = [:],
        biliCookie: String? = nil
    ) -> [String: String] {
        var merged = baseHeaders
        if BiliStreamPolicy.isBiliStreamURL(url) {
            let biliHeaders = BiliStreamPolicy.playbackHeaders(for: url, cookie: biliCookie)
            for (key, value) in biliHeaders {
                merged[key] = value
            }
        }
        return merged
    }

    func cacheRemoteAudio(
        songId: String,
        remoteURL: URL,
        headers: [String: String] = [:],
        biliCookie: String? = nil,
        capBytes: Int64? = nil,
        expectedDuration: TimeInterval? = nil
    ) async {
        guard Self.isAudioCachingAllowed(for: songId) else { return }
        guard !remoteURL.isFileURL, !remoteURL.isAudioPlaylist else { return }
        if cachedFileURL(for: songId) != nil { return }
        guard inFlight.insert(songId).inserted else { return }
        let startGeneration = generations[songId] ?? 0
        defer { inFlight.remove(songId) }

        let fm = FileManager.default
        let partURL = partFileURL(for: "prefetch|" + songId + "|" + remoteURL.absoluteString)
        let existingSize = ((try? fm.attributesOfItem(atPath: partURL.path))?[.size] as? NSNumber)?.int64Value ?? 0

        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let effectiveHeaders = Self.effectiveDownloadHeaders(for: remoteURL, baseHeaders: headers, biliCookie: biliCookie)
            var request = URLRequest(url: remoteURL, timeoutInterval: 30)
            for (key, value) in effectiveHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if existingSize > 0 {
                request.setValue("bytes=\(existingSize)-", forHTTPHeaderField: "Range")
            }

            let (tempURL, response) = try await URLSession.shared.download(for: request)
            defer { try? fm.removeItem(at: tempURL) }

            guard let http = response as? HTTPURLResponse else {
                await MainActor.run {
                    LogStore.shared.log("音频缓存失败：无效响应 [host=\(remoteURL.host ?? "unknown")]", level: .warning, category: "Cache")
                }
                return
            }

            if !(200...299).contains(http.statusCode) {
                if http.statusCode == 416 {
                    try? fm.removeItem(at: partURL)
                }
                await MainActor.run {
                    LogStore.shared.log(
                        "音频缓存失败：HTTP \(http.statusCode) [host=\(remoteURL.host ?? "unknown")]",
                        level: .warning,
                        category: "Cache"
                    )
                }
                return
            }

            let tempSize = ((try? fm.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard tempSize > 0 else {
                await MainActor.run {
                    LogStore.shared.log("音频缓存失败：返回空文件 [host=\(remoteURL.host ?? "unknown")]", level: .warning, category: "Cache")
                }
                return
            }

            if http.statusCode == 206 && existingSize > 0 && fm.fileExists(atPath: partURL.path) {
                let data = try Data(contentsOf: tempURL)
                let handle = try FileHandle(forWritingTo: partURL)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                if fm.fileExists(atPath: partURL.path) {
                    try fm.removeItem(at: partURL)
                }
                try fm.moveItem(at: tempURL, to: partURL)
            }

            // AVFoundation needs the media extension for local files. Keep
            // completed bytes out of the resumable path while awaiting validation.
            let ext = Self.fileExtension(for: remoteURL, mimeType: response.mimeType)
            let staged = partURL.appendingPathExtension(ext)
            try? fm.removeItem(at: staged)
            try fm.moveItem(at: partURL, to: staged)
            defer { try? fm.removeItem(at: staged) }
            if let expected = expectedDuration, expected.isFinite, expected >= 60 {
                let asset = AVURLAsset(url: staged, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
                guard let duration = try? await asset.load(.duration),
                      duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0,
                      !isPreviewDuration(expected: expected, actual: duration.seconds) else { return }
            }
            guard !Task.isCancelled,
                  (generations[songId] ?? 0) == startGeneration,
                  index[songId] == nil else { return }
            let filename = Self.safeFilename(songId: songId, ext: ext)
            try storeFile(from: staged, songId: songId, filename: filename, capBytes: capBytes ?? CacheSizeCap.current.rawValue)
        } catch {
            let host = remoteURL.host ?? "unknown"
            await MainActor.run {
                LogStore.shared.log(
                    "音频缓存失败 [host=\(host)]: \(error.localizedDescription)",
                    level: .warning,
                    category: "Cache"
                )
            }
        }
    }

    func storeFile(from sourceURL: URL, songId: String, filename: String? = nil, capBytes: Int64 = CacheSizeCap.current.rawValue) throws {
        guard Self.isAudioCachingAllowed(for: songId) else {
            throw XimalayaError.downloadDisabled
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = filename ?? Self.safeFilename(songId: songId, ext: sourceURL.pathExtension.isEmpty ? "mp3" : sourceURL.pathExtension)
        let dest = directory.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.moveItem(at: sourceURL, to: dest)
        let attrs = try fm.attributesOfItem(atPath: dest.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        index[songId] = CacheEntry(songId: songId, filename: name, size: size, lastAccessedAt: Date())
        evictIfNeeded(capBytes: capBytes)
        persistIndex()
    }

    func enforceCap(_ capBytes: Int64) {
        evictIfNeeded(capBytes: capBytes)
        persistIndex()
    }

    func totalSize() -> Int64 {
        index.values.reduce(0) { $0 + $1.size }
    }

    func entryCount() -> Int {
        index.count
    }

    func remove(songId: String) {
        generations[songId] = (generations[songId] ?? 0) &+ 1
        if let entry = index.removeValue(forKey: songId) {
            let fileURL = directory.appendingPathComponent(entry.filename)
            try? FileManager.default.removeItem(at: fileURL)
            persistIndex()
        }
    }

    func remove(for song: Song) {
        let unifiedKey = AudioCacheKey.identityKey(for: song)
        remove(songId: unifiedKey)
        if unifiedKey != song.id {
            remove(songId: song.id)
        }
    }

    func clearAll() {
        // 在途预取的 key 可能尚未进入 index/generations，必须一并提升代次，
        // 否则清理完成后旧预取仍会把音频提交回缓存。
        for key in Set(index.keys).union(generations.keys).union(inFlight) {
            generations[key] = (generations[key] ?? 0) &+ 1
        }
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent != "index.json" {
                try? fm.removeItem(at: file)
            }
        }
        index.removeAll()
        persistIndex()
    }

    /// Removes any files in `directory` that are not referenced by `index` (excluding `index.json`).
    @discardableResult
    func sweepOrphans() -> Int64 {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        let known = Set(index.values.map(\.filename)).union(["index.json"])
        var freed: Int64 = 0
        for url in contents where !known.contains(url.lastPathComponent) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            if (try? fm.removeItem(at: url)) != nil {
                freed += size
            }
        }
        return freed
    }

    private func evictIfNeeded(capBytes: Int64) {
        let victims = CacheEviction.entriesToEvict(entries: Array(index.values), capBytes: capBytes)
        let fm = FileManager.default
        for victim in victims {
            try? fm.removeItem(at: directory.appendingPathComponent(victim.filename))
            index.removeValue(forKey: victim.songId)
        }
    }

    private func persistIndex() {
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    static func safeFilename(songId: String, ext: String) -> String {
        let digest = SHA256.hash(data: Data(songId.utf8)).map { String(format: "%02x", $0) }.joined()
        let cleanExt = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        return "\(digest).\(cleanExt.isEmpty ? "mp3" : cleanExt)"
    }

    static func fileExtension(for url: URL, mimeType: String?) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "m4s" { return "m4a" }
        if ["mp3", "m4a", "flac", "wav", "aac", "ogg", "mp4"].contains(ext) { return ext }
        if let mime = mimeType?.lowercased() {
            if mime.contains("flac") { return "flac" }
            if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
            if mime.contains("wav") { return "wav" }
        }
        return "mp3"
    }
}
