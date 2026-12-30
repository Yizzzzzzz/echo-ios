import AVFoundation
import Foundation
import CryptoKit

enum CacheBehaviorSettings {
    static let prefetchNextEnabledKey = "echo.cache.prefetchNext"
    static let prefetchWifiOnlyKey = "echo.cache.prefetchWifiOnly.v2"
    static let streamCacheEnabledKey = "echo.cache.streamCache"
    static let settingsChangedNotification = Notification.Name("echo.cache.prefetchSettingsChanged")

    static var prefetchNextEnabled: Bool {
        get { prefetchNextEnabled(in: .standard) }
        set { setPrefetchNextEnabled(newValue, in: .standard) }
    }

    static func prefetchNextEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: prefetchNextEnabledKey) as? Bool ?? true
    }

    static func setPrefetchNextEnabled(_ value: Bool, in defaults: UserDefaults) {
        defaults.set(value, forKey: prefetchNextEnabledKey)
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

enum PartWriterRole: String, Equatable, Sendable {
    case prefetch
    case playback
}

struct PartFileLease: Equatable, Sendable {
    let id: UUID
    let cacheKey: String
    let remoteURL: URL
    let role: PartWriterRole
    let workingURL: URL
    let generation: UInt64
}

actor CacheStore {
    static let shared = CacheStore()
    static let maxVerifiedPartials = 8
    static let maxVerifiedPartialBytes: Int64 = 64 * 1024 * 1024
    static let verifiedPartialTTL: TimeInterval = 15 * 60

    private struct PartSlotKey: Hashable, Sendable {
        let cacheKey: String
        let remoteURL: URL
    }

    private struct PartReleaseWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Never>
    }

    let directory: URL
    private let indexURL: URL
    private var index: [String: CacheEntry] = [:]
    private var inFlight: Set<String> = []
    /// Per-key invalidation generation so an in-flight prefetch or playback lease cannot commit stale audio.
    private var generations: [String: UInt64] = [:]
    /// Verified partial `.part` files at rest (each at a unique path), indexed by `(cacheKey, remoteURL)`.
    private var verifiedPartials: [PartSlotKey: VerifiedPartialAudio] = [:]
    /// Unified writer leases for both prefetch downloads and playback streaming loaders.
    private var activeLeases: [UUID: PartFileLease] = [:]
    private var activeSlotLeases: [PartSlotKey: Set<UUID>] = [:]
    /// Staged files undergoing AVFoundation validation, excluded from orphan sweeps.
    private var activeStagedFiles: Set<URL> = []
    private var partReleaseWaiters: [PartSlotKey: [PartReleaseWaiter]] = [:]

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

    func sharedPartFileURL(cacheKey: String, remoteURL: URL) -> URL {
        partFileURL(for: cacheKey + "|" + remoteURL.absoluteString)
    }

    private func makeWorkingPartURL(leaseID: UUID) -> URL {
        directory.appendingPathComponent("work-\(leaseID.uuidString).part")
    }

    private func makeStoredPartialURL() -> URL {
        directory.appendingPathComponent("partial-\(UUID().uuidString).part")
    }

    func activeWriterCount(for cacheKey: String? = nil) -> Int {
        guard let cacheKey else { return activeLeases.count }
        return activeLeases.values.filter { $0.cacheKey == cacheKey }.count
    }

    func verifiedPartialCount() -> Int {
        verifiedPartials.count
    }

    func verifiedPartialTotalBytes() -> Int64 {
        verifiedPartials.values.reduce(0) { $0 + $1.writtenBytes }
    }

    func registerVerifiedPartial(_ partial: VerifiedPartialAudio, now: Date = Date()) {
        let slotKey = PartSlotKey(cacheKey: partial.cacheKey, remoteURL: partial.remoteURL)
        if let existing = verifiedPartials[slotKey], existing.partURL != partial.partURL {
            try? FileManager.default.removeItem(at: existing.partURL)
        }
        verifiedPartials[slotKey] = partial
        pruneVerifiedPartials(now: now)
    }

    func takeVerifiedPartialAudio(
        for cacheKey: String,
        remoteURL: URL,
        now: Date = Date()
    ) async -> VerifiedPartialAudio? {
        let slotKey = PartSlotKey(cacheKey: cacheKey, remoteURL: remoteURL)
        await waitForWriters(for: slotKey, matching: .prefetch)
        guard !Task.isCancelled else { return nil }
        pruneVerifiedPartials(now: now)
        guard let partial = verifiedPartials.removeValue(forKey: slotKey) else {
            return nil
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: partial.partURL.path),
              let attrs = try? fm.attributesOfItem(atPath: partial.partURL.path),
              let actualSize = (attrs[.size] as? NSNumber)?.int64Value,
              PartialAudioResumePolicy.isSafeToResume(
                  partial: partial,
                  actualFileSize: actualSize,
                  requestedURL: remoteURL,
                  requestedCacheKey: cacheKey
              ) else {
            try? fm.removeItem(at: partial.partURL)
            return nil
        }
        return partial
    }

    /// 为边播边存申请独占写入租约（使用独立临时文件），并原子接管已校验的可续传片段。
    func acquirePlaybackPartLease(
        for cacheKey: String,
        remoteURL: URL,
        now: Date = Date()
    ) async -> (lease: PartFileLease, verifiedPartial: VerifiedPartialAudio?)? {
        let slotKey = PartSlotKey(cacheKey: cacheKey, remoteURL: remoteURL)
        await waitForWriters(for: slotKey, matching: .prefetch)
        guard !Task.isCancelled else { return nil }

        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        pruneVerifiedPartials(now: now)

        let leaseID = UUID()
        let workingURL = makeWorkingPartURL(leaseID: leaseID)
        let lease = PartFileLease(
            id: leaseID,
            cacheKey: cacheKey,
            remoteURL: remoteURL,
            role: .playback,
            workingURL: workingURL,
            generation: generations[cacheKey] ?? 0
        )
        registerLease(lease, slotKey: slotKey)

        var handedPartial: VerifiedPartialAudio?
        if let partial = verifiedPartials.removeValue(forKey: slotKey) {
            let age = now.timeIntervalSince(partial.createdAt)
            let isFresh = age.isFinite && age >= 0 && age < Self.verifiedPartialTTL
            if isFresh,
               fm.fileExists(atPath: partial.partURL.path),
               let attrs = try? fm.attributesOfItem(atPath: partial.partURL.path),
               let actualSize = (attrs[.size] as? NSNumber)?.int64Value,
               PartialAudioResumePolicy.isSafeToResume(
                   partial: partial,
                   actualFileSize: actualSize,
                   requestedURL: remoteURL,
                   requestedCacheKey: cacheKey
               ) {
                try? fm.removeItem(at: workingURL)
                if (try? fm.moveItem(at: partial.partURL, to: workingURL)) != nil {
                    handedPartial = partial.withPartURL(workingURL)
                } else {
                    try? fm.removeItem(at: partial.partURL)
                }
            } else {
                try? fm.removeItem(at: partial.partURL)
            }
        }
        return (lease, handedPartial)
    }

    @discardableResult
    func commitPlaybackLease(
        _ lease: PartFileLease,
        ext: String,
        capBytes: Int64? = nil
    ) throws -> Bool {
        let slotKey = PartSlotKey(cacheKey: lease.cacheKey, remoteURL: lease.remoteURL)
        let owned = activeLeases[lease.id] == lease
        defer {
            unregisterLease(lease.id, slotKey: slotKey)
        }
        guard owned, (generations[lease.cacheKey] ?? 0) == lease.generation else {
            try? FileManager.default.removeItem(at: lease.workingURL)
            return false
        }
        let filename = Self.safeFilename(songId: lease.cacheKey, ext: ext)
        try storeFile(
            from: lease.workingURL,
            songId: lease.cacheKey,
            filename: filename,
            capBytes: capBytes ?? CacheSizeCap.current.rawValue
        )
        return true
    }

    func releasePlaybackLease(_ lease: PartFileLease, deleteFile: Bool = true) {
        let slotKey = PartSlotKey(cacheKey: lease.cacheKey, remoteURL: lease.remoteURL)
        let owned = activeLeases[lease.id] == lease
        unregisterLease(lease.id, slotKey: slotKey)
        if owned && deleteFile {
            try? FileManager.default.removeItem(at: lease.workingURL)
        }
    }

    func discardPartialAudio(for cacheKey: String, remoteURL: URL) async {
        let slotKey = PartSlotKey(cacheKey: cacheKey, remoteURL: remoteURL)
        await waitForWriters(for: slotKey, matching: .prefetch)
        if let partial = verifiedPartials.removeValue(forKey: slotKey) {
            try? FileManager.default.removeItem(at: partial.partURL)
        }
        let legacyPart = sharedPartFileURL(cacheKey: cacheKey, remoteURL: remoteURL)
        try? FileManager.default.removeItem(at: legacyPart)
    }

    func pruneVerifiedPartials(
        now: Date = Date(),
        maxCount: Int = CacheStore.maxVerifiedPartials,
        maxBytes: Int64 = CacheStore.maxVerifiedPartialBytes,
        ttl: TimeInterval = CacheStore.verifiedPartialTTL
    ) {
        let fm = FileManager.default
        var expiredKeys: [PartSlotKey] = []
        for (slotKey, partial) in verifiedPartials {
            let age = now.timeIntervalSince(partial.createdAt)
            let isExpired = !age.isFinite || age < 0 || age >= ttl
            let missing = !fm.fileExists(atPath: partial.partURL.path)
            if isExpired || missing {
                expiredKeys.append(slotKey)
            }
        }
        for key in expiredKeys {
            if let removed = verifiedPartials.removeValue(forKey: key) {
                try? fm.removeItem(at: removed.partURL)
            }
        }

        let countLimit = max(0, maxCount)
        let byteLimit = max(Int64(0), maxBytes)
        var totalBytes = verifiedPartials.values.reduce(Int64(0)) { $0 + $1.writtenBytes }
        guard verifiedPartials.count > countLimit || (byteLimit > 0 && totalBytes > byteLimit) else {
            return
        }
        let sorted = verifiedPartials.sorted { $0.value.createdAt < $1.value.createdAt }
        for (slotKey, partial) in sorted {
            if verifiedPartials.count <= countLimit && (byteLimit == 0 || totalBytes <= byteLimit) {
                break
            }
            verifiedPartials.removeValue(forKey: slotKey)
            totalBytes = max(0, totalBytes - partial.writtenBytes)
            try? fm.removeItem(at: partial.partURL)
        }
    }

    private func hasActiveWriter(for slotKey: PartSlotKey, role: PartWriterRole? = nil) -> Bool {
        guard let ids = activeSlotLeases[slotKey], !ids.isEmpty else { return false }
        guard let role else { return true }
        return ids.contains { activeLeases[$0]?.role == role }
    }

    private func hasActiveWriter(forCacheKey cacheKey: String, role: PartWriterRole? = nil) -> Bool {
        activeLeases.values.contains { lease in
            lease.cacheKey == cacheKey && (role == nil || lease.role == role)
        }
    }

    private func registerLease(_ lease: PartFileLease, slotKey: PartSlotKey) {
        activeLeases[lease.id] = lease
        activeSlotLeases[slotKey, default: []].insert(lease.id)
    }

    private func unregisterLease(_ leaseID: UUID, slotKey: PartSlotKey) {
        activeLeases.removeValue(forKey: leaseID)
        if var ids = activeSlotLeases[slotKey] {
            ids.remove(leaseID)
            if ids.isEmpty {
                activeSlotLeases.removeValue(forKey: slotKey)
            } else {
                activeSlotLeases[slotKey] = ids
            }
        }
        if !hasActiveWriter(for: slotKey, role: .prefetch),
           let waiters = partReleaseWaiters.removeValue(forKey: slotKey) {
            for waiter in waiters {
                waiter.continuation.resume()
            }
        }
    }

    private func waitForWriters(for slotKey: PartSlotKey, matching role: PartWriterRole? = nil) async {
        while hasActiveWriter(for: slotKey, role: role), !Task.isCancelled {
            let waiterID = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if !hasActiveWriter(for: slotKey, role: role) || Task.isCancelled {
                        continuation.resume()
                    } else {
                        partReleaseWaiters[slotKey, default: []].append(
                            PartReleaseWaiter(id: waiterID, continuation: continuation)
                        )
                    }
                }
            } onCancel: {
                Task { await self.cancelPartReleaseWaiter(waiterID, slotKey: slotKey) }
            }
        }
    }

    private func cancelPartReleaseWaiter(_ id: UUID, slotKey: PartSlotKey) {
        guard var list = partReleaseWaiters[slotKey],
              let idx = list.firstIndex(where: { $0.id == id }) else {
            return
        }
        let waiter = list.remove(at: idx)
        if list.isEmpty {
            partReleaseWaiters.removeValue(forKey: slotKey)
        } else {
            partReleaseWaiters[slotKey] = list
        }
        waiter.continuation.resume()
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

    @discardableResult
    func cacheRemoteAudio(
        songId: String,
        remoteURL: URL,
        headers: [String: String] = [:],
        biliCookie: String? = nil,
        capBytes: Int64? = nil,
        expectedDuration: TimeInterval? = nil,
        allowsCellularAccess: Bool = true,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) async -> PrefetchDownloadOutcome {
        guard Self.isAudioCachingAllowed(for: songId) else {
            return .failed(reason: "caching_not_allowed")
        }
        guard !remoteURL.isFileURL, !remoteURL.isAudioPlaylist else {
            return .failed(reason: "non_cacheable_url")
        }
        if cachedFileURL(for: songId) != nil {
            return .alreadyCached
        }
        if hasActiveWriter(forCacheKey: songId, role: .playback) {
            return .failed(reason: "part_writer_busy")
        }
        guard inFlight.insert(songId).inserted else {
            return .failed(reason: "already_in_flight")
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            inFlight.remove(songId)
            return .failed(reason: "create_dir_failed")
        }

        let startGeneration = generations[songId] ?? 0
        let slotKey = PartSlotKey(cacheKey: songId, remoteURL: remoteURL)
        let leaseID = UUID()
        let workingURL = makeWorkingPartURL(leaseID: leaseID)
        let lease = PartFileLease(
            id: leaseID,
            cacheKey: songId,
            remoteURL: remoteURL,
            role: .prefetch,
            workingURL: workingURL,
            generation: startGeneration
        )
        registerLease(lease, slotKey: slotKey)

        pruneVerifiedPartials()
        var existingPartial: VerifiedPartialAudio?
        if let stored = verifiedPartials.removeValue(forKey: slotKey) {
            if fm.fileExists(atPath: stored.partURL.path),
               let attrs = try? fm.attributesOfItem(atPath: stored.partURL.path),
               let diskSize = (attrs[.size] as? NSNumber)?.int64Value,
               PartialAudioResumePolicy.isSafeToResume(
                   partial: stored,
                   actualFileSize: diskSize,
                   requestedURL: remoteURL,
                   requestedCacheKey: songId
               ),
               (try? fm.moveItem(at: stored.partURL, to: workingURL)) != nil {
                existingPartial = stored.withPartURL(workingURL)
            } else {
                try? fm.removeItem(at: stored.partURL)
            }
        }

        defer {
            inFlight.remove(songId)
            unregisterLease(leaseID, slotKey: slotKey)
        }

        let effectiveHeaders = Self.effectiveDownloadHeaders(for: remoteURL, baseHeaders: headers, biliCookie: biliCookie)
        let downloader = PrefetchStreamDownloader(
            remoteURL: remoteURL,
            cacheKey: songId,
            headers: effectiveHeaders,
            partURL: workingURL,
            resumePartial: existingPartial,
            allowsCellularAccess: allowsCellularAccess,
            sessionConfiguration: sessionConfiguration
        )
        let streamResult = await downloader.run()

        func persistVerifiedPartial(_ partial: VerifiedPartialAudio) -> Bool {
            guard (generations[songId] ?? 0) == startGeneration,
                  activeLeases[leaseID] == lease else {
                return false
            }
            let storedURL = makeStoredPartialURL()
            try? fm.removeItem(at: storedURL)
            guard (try? fm.moveItem(at: workingURL, to: storedURL)) != nil else {
                return false
            }
            registerVerifiedPartial(partial.withPartURL(storedURL))
            return true
        }

        switch streamResult {
        case .cancelled(let partial):
            if let partial, persistVerifiedPartial(partial) {
                return .partialReusable(writtenBytes: partial.writtenBytes, expectedLength: partial.expectedLength)
            }
            try? fm.removeItem(at: workingURL)
            return .cancelled

        case .failed(let reason, let partial):
            if let partial, persistVerifiedPartial(partial) {
                return .partialReusable(writtenBytes: partial.writtenBytes, expectedLength: partial.expectedLength)
            }
            try? fm.removeItem(at: workingURL)
            let host = remoteURL.host ?? "unknown"
            let safeReason = LogSanitizer.sanitize(reason)
            await MainActor.run {
                LogStore.shared.log(
                    "音频缓存失败 [host=\(host)]: \(safeReason)",
                    level: .warning,
                    category: "Cache"
                )
            }
            return .failed(reason: safeReason)

        case .completed(let mimeType):
            // AVFoundation needs the media extension for local files. Keep
            // completed bytes out of the resumable path while awaiting validation.
            let ext = Self.fileExtension(for: remoteURL, mimeType: mimeType)
            let staged = workingURL.appendingPathExtension(ext)
            try? fm.removeItem(at: staged)
            do {
                try fm.moveItem(at: workingURL, to: staged)
            } catch {
                try? fm.removeItem(at: workingURL)
                return .failed(reason: "stage_move_failed")
            }
            activeStagedFiles.insert(staged)
            defer {
                activeStagedFiles.remove(staged)
                try? fm.removeItem(at: staged)
            }

            if let expected = expectedDuration, expected.isFinite, expected >= 60 {
                guard !Task.isCancelled, (generations[songId] ?? 0) == startGeneration else {
                    return .cancelled
                }
                let asset = AVURLAsset(url: staged, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
                do {
                    let duration = try await withTaskCancellationHandler {
                        try await asset.load(.duration)
                    } onCancel: {
                        asset.cancelLoading()
                    }
                    guard !Task.isCancelled, (generations[songId] ?? 0) == startGeneration else {
                        return .cancelled
                    }
                    guard duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 else {
                        return .failed(reason: "unplayable_audio")
                    }
                    if isPreviewDuration(expected: expected, actual: duration.seconds) {
                        return .rejectedPreview
                    }
                } catch {
                    if Task.isCancelled || error is CancellationError || (generations[songId] ?? 0) != startGeneration {
                        return .cancelled
                    }
                    return .failed(reason: "unplayable_audio")
                }
            }
            guard !Task.isCancelled,
                  (generations[songId] ?? 0) == startGeneration,
                  activeLeases[leaseID] == lease else {
                return .cancelled
            }
            if index[songId] != nil {
                return .alreadyCached
            }
            let filename = Self.safeFilename(songId: songId, ext: ext)
            do {
                try storeFile(from: staged, songId: songId, filename: filename, capBytes: capBytes ?? CacheSizeCap.current.rawValue)
                return .cached
            } catch {
                let host = remoteURL.host ?? "unknown"
                let summary = LogSanitizer.errorSummary(error)
                await MainActor.run {
                    LogStore.shared.log(
                        "音频缓存落盘失败 [host=\(host)]: \(summary)",
                        level: .warning,
                        category: "Cache"
                    )
                }
                return .failed(reason: "store_file_failed")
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
        let matchingKeys = verifiedPartials.filter { $0.key.cacheKey == songId }.map(\.key)
        for slotKey in matchingKeys {
            if let removed = verifiedPartials.removeValue(forKey: slotKey) {
                try? FileManager.default.removeItem(at: removed.partURL)
            }
        }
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
        // 在途预取与播放写入的 key 可能尚未进入 index/generations，必须一并提升代次，
        // 否则清理完成后旧任务仍会把音频提交回缓存。
        let activeKeys = Set(activeLeases.values.map(\.cacheKey))
        for key in Set(index.keys).union(generations.keys).union(inFlight).union(activeKeys) {
            generations[key] = (generations[key] ?? 0) &+ 1
        }
        for partial in verifiedPartials.values {
            try? FileManager.default.removeItem(at: partial.partURL)
        }
        verifiedPartials.removeAll()
        let activeFilenames = Set(activeLeases.values.map { $0.workingURL.lastPathComponent })
            .union(activeStagedFiles.map(\.lastPathComponent))
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent != "index.json" && !activeFilenames.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
            }
        }
        index.removeAll()
        persistIndex()
    }

    /// Removes any files in `directory` that are not referenced by `index`, active leases/staging, or valid partials.
    @discardableResult
    func sweepOrphans(now: Date = Date()) -> Int64 {
        pruneVerifiedPartials(now: now)
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var known = Set(index.values.map(\.filename))
        known.insert("index.json")
        for lease in activeLeases.values {
            known.insert(lease.workingURL.lastPathComponent)
        }
        for staged in activeStagedFiles {
            known.insert(staged.lastPathComponent)
        }
        for partial in verifiedPartials.values {
            known.insert(partial.partURL.lastPathComponent)
        }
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

// MARK: - Progressive Normal-Priority Prefetch Downloader

private enum PrefetchStreamResult: Sendable {
    case completed(mimeType: String?)
    case cancelled(partial: VerifiedPartialAudio?)
    case failed(reason: String, partial: VerifiedPartialAudio?)
}

/// Streams prefetched audio sequentially into an isolated `.part` file at normal priority (no rate limit, no low-QoS throttling),
/// enforcing strict Range validator consistency and closing handles deterministically on cancel so verified partial bytes can be safely resumed.
private final class PrefetchStreamDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let remoteURL: URL
    private let cacheKey: String
    private let headers: [String: String]
    private let partURL: URL
    private let resumePartial: VerifiedPartialAudio?
    private let allowsCellularAccess: Bool
    private let sessionConfiguration: URLSessionConfiguration?
    private let queue = DispatchQueue(label: "echo.cache.prefetch.stream")

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var writeHandle: FileHandle?
    private var continuation: CheckedContinuation<PrefetchStreamResult, Never>?
    private var isCancelledFlag = false
    private var finished = false

    private var activePartial: VerifiedPartialAudio?
    private var currentRequestUsedRange = false
    private var retriedFromZeroAfterRangeFailure = false
    private var resumeOffset: Int64 = 0
    private var writtenBytes: Int64 = 0
    private var expectedLength: Int64 = 0
    private var eTag: String?
    private var lastModified: String?
    private var mimeType: String?
    private var contentEncoding: String?
    private var acceptsByteRanges = false
    private var headerValidated = false
    private var firstChunkBuffer = Data()

    init(
        remoteURL: URL,
        cacheKey: String,
        headers: [String: String],
        partURL: URL,
        resumePartial: VerifiedPartialAudio?,
        allowsCellularAccess: Bool = true,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.remoteURL = remoteURL
        self.cacheKey = cacheKey
        self.headers = headers
        self.partURL = partURL
        self.resumePartial = resumePartial
        self.allowsCellularAccess = allowsCellularAccess
        self.sessionConfiguration = sessionConfiguration
        super.init()
    }

    func run() async -> PrefetchStreamResult {
        let initiallyCancelled = Task.isCancelled
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<PrefetchStreamResult, Never>) in
                queue.async {
                    self.continuation = continuation
                    if initiallyCancelled || self.isCancelledFlag {
                        self.finishOnQueue(.cancelled(partial: nil))
                        return
                    }
                    self.startOnQueue()
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        queue.async {
            self.isCancelledFlag = true
            guard !self.finished, self.continuation != nil else { return }
            self.dataTask?.cancel()
            self.dataTask = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            let partial = self.closeHandleAndBuildVerifiedPartial()
            if partial == nil {
                try? FileManager.default.removeItem(at: self.partURL)
            }
            self.finishOnQueue(.cancelled(partial: partial))
        }
    }

    private func startOnQueue() {
        let fm = FileManager.default
        if let partial = resumePartial,
           fm.fileExists(atPath: partURL.path),
           let attrs = try? fm.attributesOfItem(atPath: partURL.path),
           let diskSize = (attrs[.size] as? NSNumber)?.int64Value,
           PartialAudioResumePolicy.isSafeToResume(
               partial: partial,
               actualFileSize: diskSize,
               requestedURL: remoteURL,
               requestedCacheKey: cacheKey
           ) {
            activePartial = partial
            resumeOffset = partial.writtenBytes
            writtenBytes = partial.writtenBytes
            expectedLength = partial.expectedLength
            eTag = partial.eTag
            lastModified = partial.lastModified
            mimeType = partial.mimeType
            contentEncoding = partial.contentEncoding
            acceptsByteRanges = true
            headerValidated = true
        } else {
            try? fm.removeItem(at: partURL)
            resetStateForFullDownload()
        }

        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        let config = (sessionConfiguration?.copy() as? URLSessionConfiguration) ?? URLSessionConfiguration.default
        config.allowsCellularAccess = allowsCellularAccess
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        self.session = urlSession
        startRequestOnQueue(useRange: resumeOffset > 0, ifRangeValue: activePartial?.ifRangeValue)
    }

    private func resetStateForFullDownload() {
        activePartial = nil
        resumeOffset = 0
        writtenBytes = 0
        expectedLength = 0
        eTag = nil
        lastModified = nil
        mimeType = nil
        contentEncoding = nil
        acceptsByteRanges = false
        headerValidated = false
        firstChunkBuffer = Data()
    }

    private func startRequestOnQueue(useRange: Bool, ifRangeValue: String?) {
        guard !finished, let urlSession = session else { return }
        var request = URLRequest(url: remoteURL, timeoutInterval: 30)
        request.allowsCellularAccess = allowsCellularAccess
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        currentRequestUsedRange = useRange && resumeOffset > 0
        if currentRequestUsedRange {
            request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
            if let ifRangeValue {
                request.setValue(ifRangeValue, forHTTPHeaderField: "If-Range")
            }
        }
        let task = urlSession.dataTask(with: request)
        task.priority = URLSessionTask.defaultPriority
        self.dataTask = task
        task.resume()
    }

    private func retryFromZeroOnQueue() {
        retriedFromZeroAfterRangeFailure = true
        try? writeHandle?.close()
        writeHandle = nil
        try? FileManager.default.removeItem(at: partURL)
        resetStateForFullDownload()
        startRequestOnQueue(useRange: false, ifRangeValue: nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !finished, dataTask === self.dataTask else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            cleanupAndFail(reason: "invalid_response", keepPartial: false)
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 416 && currentRequestUsedRange && !retriedFromZeroAfterRangeFailure {
            retryFromZeroOnQueue()
            completionHandler(.cancel)
            return
        }
        guard (200...299).contains(http.statusCode) else {
            cleanupAndFail(reason: "HTTP \(http.statusCode)", keepPartial: false)
            completionHandler(.cancel)
            return
        }

        let decision = PartialAudioResumePolicy.validateResumeResponse(
            httpResponse: http,
            expectedOffset: currentRequestUsedRange ? resumeOffset : 0,
            expectedPartial: currentRequestUsedRange ? activePartial : nil
        )

        switch decision {
        case .rejectAndDiscard:
            if currentRequestUsedRange && !retriedFromZeroAfterRangeFailure
                && !PartialAudioResumePolicy.isErrorMIMEType(response.mimeType) {
                retryFromZeroOnQueue()
                completionHandler(.cancel)
                return
            }
            cleanupAndFail(reason: "unsafe_http_response", keepPartial: false)
            completionHandler(.cancel)
            return

        case .append(let totalLength):
            expectedLength = totalLength
            writtenBytes = resumeOffset
            acceptsByteRanges = true
            if let newMime = response.mimeType, !newMime.isEmpty {
                mimeType = newMime
            }
            guard let handle = try? FileHandle(forWritingTo: partURL) else {
                cleanupAndFail(reason: "file_open_failed", keepPartial: false)
                completionHandler(.cancel)
                return
            }
            do {
                _ = try handle.seekToEnd()
                writeHandle = handle
            } catch {
                try? handle.close()
                cleanupAndFail(reason: "file_seek_failed", keepPartial: false)
                completionHandler(.cancel)
                return
            }

        case .restartFromZero:
            resumeOffset = 0
            writtenBytes = 0
            activePartial = nil
            headerValidated = false
            firstChunkBuffer = Data()
            expectedLength = max(0, response.expectedContentLength)
            acceptsByteRanges = PartialAudioResumePolicy.supportsByteRanges(response: http)
            mimeType = response.mimeType
            eTag = http.value(forHTTPHeaderField: "ETag")
            lastModified = http.value(forHTTPHeaderField: "Last-Modified")
            contentEncoding = http.value(forHTTPHeaderField: "Content-Encoding")
            _ = FileManager.default.createFile(atPath: partURL.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: partURL) else {
                cleanupAndFail(reason: "file_create_failed", keepPartial: false)
                completionHandler(.cancel)
                return
            }
            writeHandle = handle
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished, dataTask === self.dataTask, !data.isEmpty else { return }
        if !headerValidated {
            let needed = max(0, 256 - firstChunkBuffer.count)
            if needed > 0 {
                firstChunkBuffer.append(data.prefix(needed))
            }
            if PartialAudioResumePolicy.looksLikeErrorPayload(firstChunkBuffer, mimeType: mimeType) {
                cleanupAndFail(reason: "error_payload", keepPartial: false)
                return
            }
            if firstChunkBuffer.count >= 64 {
                headerValidated = true
            }
        }
        guard let nextTotal = CachingResourceLoaderDelegate.combinedLength(offset: writtenBytes, count: Int64(data.count)) else {
            cleanupAndFail(reason: "length_overflow", keepPartial: false)
            return
        }
        do {
            try writeHandle?.write(contentsOf: data)
            writtenBytes = nextTotal
        } catch {
            cleanupAndFail(reason: "write_failed", keepPartial: false)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished, task === self.dataTask else { return }
        self.session?.finishTasksAndInvalidate()
        self.session = nil
        self.dataTask = nil

        if let error {
            let partial = closeHandleAndBuildVerifiedPartial()
            if partial == nil {
                try? FileManager.default.removeItem(at: partURL)
            }
            let reason: String
            if !allowsCellularAccess, let urlError = error as? URLError, urlError.code == .notConnectedToInternet {
                reason = "wifi_only_blocked"
            } else {
                reason = LogSanitizer.errorSummary(error)
            }
            finishOnQueue(.failed(reason: reason, partial: partial))
            return
        }

        try? writeHandle?.close()
        writeHandle = nil

        if !headerValidated, PartialAudioResumePolicy.looksLikeErrorPayload(firstChunkBuffer, mimeType: mimeType) {
            try? FileManager.default.removeItem(at: partURL)
            finishOnQueue(.failed(reason: "error_payload", partial: nil))
            return
        }
        guard writtenBytes > 0, expectedLength <= 0 || writtenBytes == expectedLength else {
            try? FileManager.default.removeItem(at: partURL)
            finishOnQueue(.failed(reason: "incomplete_transfer", partial: nil))
            return
        }
        finishOnQueue(.completed(mimeType: mimeType))
    }

    private func cleanupAndFail(reason: String, keepPartial: Bool) {
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        let partial: VerifiedPartialAudio?
        if keepPartial {
            partial = closeHandleAndBuildVerifiedPartial()
        } else {
            try? writeHandle?.close()
            writeHandle = nil
            partial = nil
        }
        if partial == nil {
            try? FileManager.default.removeItem(at: partURL)
        }
        finishOnQueue(.failed(reason: reason, partial: partial))
    }

    private func closeHandleAndBuildVerifiedPartial() -> VerifiedPartialAudio? {
        try? writeHandle?.close()
        writeHandle = nil
        guard headerValidated,
              acceptsByteRanges,
              expectedLength > 0,
              writtenBytes >= PartialAudioResumePolicy.minimumReusableBytes,
              writtenBytes < expectedLength else {
            return nil
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: partURL.path),
              let attrs = try? fm.attributesOfItem(atPath: partURL.path),
              let actualSize = (attrs[.size] as? NSNumber)?.int64Value,
              actualSize == writtenBytes else {
            return nil
        }
        let candidate = VerifiedPartialAudio(
            partURL: partURL,
            remoteURL: remoteURL,
            cacheKey: cacheKey,
            writtenBytes: writtenBytes,
            expectedLength: expectedLength,
            eTag: eTag,
            lastModified: lastModified,
            mimeType: mimeType,
            acceptsByteRanges: acceptsByteRanges,
            contentEncoding: contentEncoding,
            createdAt: Date()
        )
        guard PartialAudioResumePolicy.isSafeToResume(
            partial: candidate,
            actualFileSize: actualSize,
            requestedURL: remoteURL,
            requestedCacheKey: cacheKey
        ) else {
            return nil
        }
        return candidate
    }

    private func finishOnQueue(_ result: PrefetchStreamResult) {
        guard !finished else { return }
        finished = true
        let cont = continuation
        continuation = nil
        cont?.resume(returning: result)
    }
}
