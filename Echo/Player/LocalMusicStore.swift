import Foundation
import AVFoundation
import Combine
import CryptoKit
import UniformTypeIdentifiers

struct LocalTrack: Identifiable, Codable, Equatable, Sendable {
    var id: String { song.id }
    let sha256: String
    let filename: String
    let artworkFilename: String?
    let fileSize: Int64
    let embeddedLyrics: String?
    let importedAt: Date
    let song: Song
}

struct LocalImportReport: Equatable, Sendable {
    var imported: Int = 0
    var duplicates: Int = 0
    var failed: Int = 0
}

/// Pure deduplication logic extracted for unit testing.
enum LocalMusicDedupe {
    static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func isDuplicate(
        sha256: String,
        title: String,
        artist: String,
        duration: TimeInterval?,
        existing: [LocalTrack]
    ) -> Bool {
        if existing.contains(where: { $0.sha256 == sha256 }) {
            return true
        }
        let normTitle = normalize(title)
        let normArtist = normalize(artist)
        guard !normTitle.isEmpty else { return false }
        return existing.contains { track in
            guard normalize(track.song.title) == normTitle,
                  normalize(track.song.artist) == normArtist else { return false }
            if let d1 = duration, let d2 = track.song.duration, d1 > 0, d2 > 0 {
                return abs(d1 - d2) <= 2.0
            }
            return true
        }
    }
}

@MainActor
final class LocalMusicStore: ObservableObject {
    @Published private(set) var tracks: [LocalTrack] = []

    let directory: URL
    private let artworkDir: URL
    private let indexURL: URL

    static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.mp3, .mpeg4Audio, .wav, .audio]
        if let flac = UTType(filenameExtension: "flac") { types.append(flac) }
        if let aac = UTType(filenameExtension: "aac") { types.append(aac) }
        if let m4a = UTType(filenameExtension: "m4a") { types.append(m4a) }
        return types
    }

    init(directory: URL? = nil) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let base = directory ?? docs.appendingPathComponent("LocalMusic", isDirectory: true)
        self.directory = base
        self.artworkDir = base.appendingPathComponent("Artwork", isDirectory: true)
        self.indexURL = base.appendingPathComponent("local_index.json")
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        try? fm.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        restore()
    }

    var songs: [Song] { tracks.map(\.song) }

    var totalSize: Int64 {
        tracks.reduce(0) { $0 + $1.fileSize }
    }

    func localFileURL(for song: Song) -> URL? {
        if let track = tracks.first(where: { $0.id == song.id }) {
            let url = directory.appendingPathComponent(track.filename)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let filename = song.raw["localFile"], !filename.isEmpty {
            let url = directory.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    func embeddedLyrics(for song: Song) -> String? {
        tracks.first(where: { $0.id == song.id })?.embeddedLyrics
    }

    func importFiles(_ urls: [URL]) async -> LocalImportReport {
        var report = LocalImportReport()
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let imported = try await importSingleFile(url)
                if imported { report.imported += 1 }
                else { report.duplicates += 1 }
            } catch {
                report.failed += 1
            }
        }
        return report
    }

    private func importSingleFile(_ sourceURL: URL) async throws -> Bool {
        let data = try Data(contentsOf: sourceURL)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let meta = await Self.extractMetadata(from: sourceURL)

        if LocalMusicDedupe.isDuplicate(
            sha256: hash,
            title: meta.title,
            artist: meta.artist,
            duration: meta.duration,
            existing: tracks
        ) {
            return false
        }

        let ext = sourceURL.pathExtension.isEmpty ? "mp3" : sourceURL.pathExtension.lowercased()
        let filename = "\(hash).\(ext)"
        let dest = directory.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: dest, options: .atomic)

        var artworkFilename: String?
        var coverURL: URL?
        let sidecarCover = Self.loadSidecarArtwork(for: sourceURL)
        let resolvedArtworkData = (meta.artworkData?.isEmpty == false) ? meta.artworkData : sidecarCover?.data
        let resolvedArtworkExt = (meta.artworkData?.isEmpty == false) ? "jpg" : (sidecarCover?.ext ?? "jpg")

        if let artworkData = resolvedArtworkData, !artworkData.isEmpty {
            try FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
            let artName = "\(hash).\(resolvedArtworkExt)"
            let artURL = artworkDir.appendingPathComponent(artName)
            try artworkData.write(to: artURL, options: .atomic)
            artworkFilename = artName
            coverURL = artURL
        }

        let resolvedLyrics: String?
        if let embedded = meta.lyrics, !embedded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedLyrics = embedded
        } else {
            resolvedLyrics = Self.loadSidecarLyrics(for: sourceURL)
        }

        let song = Song(
            platform: .netease,
            platformId: "local-\(hash.prefix(16))",
            title: meta.title,
            artist: meta.artist,
            album: meta.album,
            coverURL: coverURL,
            duration: meta.duration,
            raw: ["localFile": filename, "localHash": hash]
        )

        let track = LocalTrack(
            sha256: hash,
            filename: filename,
            artworkFilename: artworkFilename,
            fileSize: Int64(data.count),
            embeddedLyrics: resolvedLyrics,
            importedAt: Date(),
            song: song
        )
        tracks.insert(track, at: 0)
        persist()
        return true
    }

    func delete(trackId: String) {
        guard let idx = tracks.firstIndex(where: { $0.id == trackId }) else { return }
        let track = tracks.remove(at: idx)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(track.filename))
        if let art = track.artworkFilename {
            try? FileManager.default.removeItem(at: artworkDir.appendingPathComponent(art))
        }
        persist()
    }

    func clearAll() {
        let fm = FileManager.default
        for track in tracks {
            try? fm.removeItem(at: directory.appendingPathComponent(track.filename))
            if let art = track.artworkFilename {
                try? fm.removeItem(at: artworkDir.appendingPathComponent(art))
            }
        }
        tracks.removeAll()
        persist()
    }

    @discardableResult
    func sweepOrphans() -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        if let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
            let known = Set(tracks.map(\.filename)).union(["local_index.json", "Artwork"])
            for url in contents where !known.contains(url.lastPathComponent) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                if (try? fm.removeItem(at: url)) != nil { freed += size }
            }
        }
        if let artContents = try? fm.contentsOfDirectory(at: artworkDir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
            let knownArt = Set(tracks.compactMap(\.artworkFilename))
            for url in artContents where !knownArt.contains(url.lastPathComponent) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                if (try? fm.removeItem(at: url)) != nil { freed += size }
            }
        }
        return freed
    }

    // MARK: - Persistence

    private func persist() {
        if let data = try? JSONEncoder().encode(tracks) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([LocalTrack].self, from: data) else { return }
        let fm = FileManager.default
        // Rebind artwork to the current container path (UUID changes on update).
        tracks = decoded.filter { fm.fileExists(atPath: directory.appendingPathComponent($0.filename).path) }
            .map { track in
                guard let art = track.artworkFilename else { return track }
                let s = track.song
                let song = Song(platform: s.platform, platformId: s.platformId, title: s.title,
                                artist: s.artist, album: s.album,
                                coverURL: artworkDir.appendingPathComponent(art),
                                duration: s.duration, raw: s.raw)
                return LocalTrack(sha256: track.sha256, filename: track.filename,
                                  artworkFilename: track.artworkFilename, fileSize: track.fileSize,
                                  embeddedLyrics: track.embeddedLyrics, importedAt: track.importedAt,
                                  song: song)
            }
    }

    // MARK: - AVAsset Metadata Extraction

    struct ExtractedMetadata: Sendable {
        let title: String
        let artist: String
        let album: String?
        let duration: TimeInterval?
        let artworkData: Data?
        let lyrics: String?
    }

    static func extractMetadata(from url: URL) async -> ExtractedMetadata {
        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "未知歌手"
        var album: String?
        var artworkData: Data?
        var lyrics: String?

        let durationSeconds: TimeInterval?
        if let cmDuration = try? await asset.load(.duration), cmDuration.seconds.isFinite, cmDuration.seconds > 0 {
            durationSeconds = cmDuration.seconds
        } else {
            durationSeconds = nil
        }

        if let common = try? await asset.load(.commonMetadata) {
            for item in common {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        title = val
                    }
                case .commonKeyArtist:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        artist = val
                    }
                case .commonKeyAlbumName:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        album = val
                    }
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue), !data.isEmpty {
                        artworkData = data
                    }
                default:
                    break
                }
            }
        }

        if let allMeta = try? await asset.load(.metadata) {
            for item in allMeta {
                let idStr = (item.identifier?.rawValue ?? "").lowercased()
                let keyStr = (item.key as? String ?? "").lowercased()
                if idStr.contains("lyric") || idStr.contains("uslt") || keyStr == "uslt" || keyStr == "lyrics" || keyStr == "©lyr" {
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lyrics = val
                        break
                    }
                }
            }
        }

        return ExtractedMetadata(
            title: title,
            artist: artist,
            album: album,
            duration: durationSeconds,
            artworkData: artworkData,
            lyrics: lyrics
        )
    }

    /// 130 读取同目录同名 .lrc 侧车歌词文件
    nonisolated static func loadSidecarLyrics(for audioURL: URL) -> String? {
        let dir = audioURL.deletingLastPathComponent()
        let base = audioURL.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        for ext in ["lrc", "LRC"] {
            let candidate = dir.appendingPathComponent("\(base).\(ext)")
            guard fm.fileExists(atPath: candidate.path),
                  let data = try? Data(contentsOf: candidate),
                  !data.isEmpty else { continue }
            if let text = String(data: data, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    /// 130 读取同目录同名封面（.jpg/.jpeg/.png）或同目录 cover.jpg/png
    nonisolated static func loadSidecarArtwork(for audioURL: URL) -> (data: Data, ext: String)? {
        let dir = audioURL.deletingLastPathComponent()
        let base = audioURL.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        let candidates: [(String, String)] = [
            ("\(base).jpg", "jpg"),
            ("\(base).jpeg", "jpg"),
            ("\(base).png", "png"),
            ("\(base).JPG", "jpg"),
            ("\(base).PNG", "png"),
            ("cover.jpg", "jpg"),
            ("cover.png", "png")
        ]
        for (name, ext) in candidates {
            let candidate = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: candidate.path),
                  let data = try? Data(contentsOf: candidate),
                  !data.isEmpty else { continue }
            return (data, ext)
        }
        return nil
    }

    /// Parses embedded lyrics: LRC timestamps if present, otherwise plain lines.
    nonisolated static func parseEmbeddedLyrics(_ raw: String) -> [LyricLine] {
        let parsed = LyricsClient.parse(raw)
        if !parsed.isEmpty {
            return parsed.enumerated().map {
                LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text, words: [])
            }
        }
        return raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: 0, text: $0.element, words: []) }
    }
}
