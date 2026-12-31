import CryptoKit
import Foundation

/// One file per song, so switching modes or providers doesn't consume extra LRU slots.
/// Only external matches go here. Manual lyrics, CC, filtering and playback offsets stay outside.
final class FinalLyricsCache: @unchecked Sendable {
    static let schemaVersion = 1
    static let defaultDirectory = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("EchoFinalLyrics", isDirectory: true)
    static let shared = FinalLyricsCache(directory: defaultDirectory)

    struct Key: Hashable, Sendable {
        let songID: String
        let preferWords: Bool
        let preferred: LyricSourcePreference
        let version: Int

        init(songID: String, preferWords: Bool, preferred: LyricSourcePreference,
             version: Int = FinalLyricsCache.schemaVersion) {
            self.songID = songID
            self.preferWords = preferWords
            self.preferred = preferred
            self.version = version
        }

        fileprivate var filename: String {
            SHA256.hash(data: Data(songID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        }

        fileprivate var variant: String { "\(version)|\(preferWords)|\(preferred.rawValue)" }

        func needsWordUpgrade(_ result: LyricFetchResult) -> Bool {
            preferWords && result.hasLyrics && !result.lines.contains(where: \.hasWordTiming)
        }
    }

    private typealias Variants = [String: LyricFetchResult]
    private let directory: URL
    private let capacity: Int
    // Serialize disk read/modify/write and LRU updates together, including settings cleanup.
    private let lock = NSLock()
    // First accessed under lock by the background fetch, never during player initialization.
    private lazy var order: [String] = loadOrder()

    init(directory: URL, capacity: Int = 500) {
        self.directory = directory
        self.capacity = max(1, capacity)
    }

    private func loadOrder() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return files.filter { $0.pathExtension == "json" }.map { file in
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            return (file.lastPathComponent, values?.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    func lookup(_ key: Key, forceRefresh: Bool = false) -> LyricFetchResult? {
        guard !forceRefresh else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let url = directory.appendingPathComponent(key.filename)
        guard let result = read(url)[key.variant], result.hasLyrics else { return nil }
        touch(url.lastPathComponent)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return result
    }

    func store(_ result: LyricFetchResult, for key: Key) {
        guard result.hasLyrics else { return }
        lock.lock()
        defer { lock.unlock() }
        let url = directory.appendingPathComponent(key.filename)
        var variants = read(url)
        variants[key.variant] = result
        do {
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var folder = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? folder.setResourceValues(values)
            }
            try JSONEncoder().encode(variants).write(to: url, options: .atomic)
            touch(url.lastPathComponent)
        } catch {
            // A disk error must not discard lyrics already available for playback.
        }
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
        order = []
    }

    private func read(_ url: URL) -> Variants {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode(Variants.self, from: data)) ?? [:]
    }

    private func touch(_ name: String) {
        order.removeAll { $0 == name }
        order.append(name)
        while order.count > capacity {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(order.removeFirst()))
        }
    }
}

extension LyricFetchResult {
    var hasLyrics: Bool {
        lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
