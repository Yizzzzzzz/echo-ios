import Foundation
import CryptoKit

enum CacheBehaviorSettings {
    static let prefetchNextEnabledKey = "echo.cache.prefetchNext"
    static let prefetchWifiOnlyKey = "echo.cache.prefetchWifiOnly"
    static let streamCacheEnabledKey = "echo.cache.streamCache"

    static var prefetchNextEnabled: Bool {
        get { UserDefaults.standard.object(forKey: prefetchNextEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: prefetchNextEnabledKey) }
    }

    static var prefetchWifiOnly: Bool {
        get { UserDefaults.standard.object(forKey: prefetchWifiOnlyKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: prefetchWifiOnlyKey) }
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

    init(directory: URL? = nil) {
        let fm = FileManager.default
        let base = directory ?? (fm.urls(for: .cachesDirectory, in: .userDomainMask).first
                                 ?? fm.temporaryDirectory).appendingPathComponent("EchoAudioCache", isDirectory: true)
        self.directory = base
        self.indexURL = base.appendingPathComponent("index.json")
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            self.index = decoded
        }
    }

    func cachedFileURL(for songId: String) -> URL? {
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

    func cacheRemoteAudio(songId: String, remoteURL: URL, headers: [String: String] = [:], capBytes: Int64? = nil) async {
        guard !remoteURL.isFileURL else { return }
        if cachedFileURL(for: songId) != nil { return }
        guard inFlight.insert(songId).inserted else { return }
        defer { inFlight.remove(songId) }

        do {
            let effectiveHeaders = headers.isEmpty
                ? BiliStreamPolicy.playbackHeaders(for: remoteURL)
                : BiliStreamPolicy.resolvedHeaders(for: remoteURL, baseHeaders: headers)
            let (tempURL, response): (URL, URLResponse)
            if effectiveHeaders.isEmpty {
                (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
            } else {
                var request = URLRequest(url: remoteURL)
                for (key, value) in effectiveHeaders {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                (tempURL, response) = try await URLSession.shared.download(for: request)
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }
            let tempSize = ((try? FileManager.default.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard tempSize > 0 else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }
            let ext = Self.fileExtension(for: remoteURL, response: response)
            let filename = Self.safeFilename(songId: songId, ext: ext)
            try storeFile(from: tempURL, songId: songId, filename: filename, capBytes: capBytes ?? CacheSizeCap.current.rawValue)
        } catch {
            // Caching is best-effort; ignore failures.
        }
    }

    func storeFile(from sourceURL: URL, songId: String, filename: String? = nil, capBytes: Int64 = CacheSizeCap.current.rawValue) throws {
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

    func clearAll() {
        let fm = FileManager.default
        for entry in index.values {
            try? fm.removeItem(at: directory.appendingPathComponent(entry.filename))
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

    private static func fileExtension(for url: URL, response: URLResponse) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "m4s" { return "m4a" }
        if ["mp3", "m4a", "flac", "wav", "aac", "ogg", "mp4"].contains(ext) { return ext }
        if let mime = response.mimeType?.lowercased() {
            if mime.contains("flac") { return "flac" }
            if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
            if mime.contains("wav") { return "wav" }
        }
        return "mp3"
    }
}
