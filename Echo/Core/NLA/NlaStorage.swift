import Foundation
import CryptoKit

private func nlaSHA256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct NlaArtifact: Sendable {
    let file: String
    let size: Int
    let sha256: String

    static let legacyPrimary = "https://gitee.com/a269180/echo-public/releases/download/v0.4.1"
    static let primary = "https://gitee.com/a269180/echo-public/raw/master/models/nla-v1"
    static let mirror = "http://43.226.36.54:18080/models/nla-v1"

    /// 自动将已失效的旧 v0.4.1 默认地址迁移至新 Gitee raw 主地址；备用源与自定义地址保持不变。
    static func migratedBase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalized.isEmpty || normalized == legacyPrimary {
            return primary
        }
        return trimmed
    }
    static let modelID = "nla-t-v1"
    static let model = NlaArtifact(file: "nla-t-v1.pte", size: 2_427_000,
        sha256: "3bcd668f11c152dd4aa02f4e1d1ef9a4cb164f80f189987c200a10d389106418")
    static let pronunciation = NlaArtifact(file: "nla-pron-v1.bin", size: 4_249_485,
        sha256: "abfd6ebf55ffe083e7ebd3e15e123df621db54eb2fb00c58a41130b38b97a5f5")
    static let required = [model, pronunciation]

    func url(base: String) throws -> URL {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = trimmed.contains("{file}") ? trimmed.replacingOccurrences(of: "{file}", with: file)
            : trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + file
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), url.host?.isEmpty == false else {
            throw NlaError("请先配置有效的模型下载地址")
        }
        return url
    }

    func verify(_ url: URL) throws {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
            throw NlaError("\(file) 大小校验失败，应为 \(size) 字节")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == size, nlaSHA256(data) == sha256 else { throw NlaError("\(file) SHA-256 校验失败") }
    }
}

struct NlaSource: Sendable {
    let key: String
    let hadOriginalWordTiming: Bool
    let original: [LyricLine]
    let lines: [NlaLine]
    let fingerprint: String

    static func load(key: String, original: [LyricLine], sidecar: URL?) throws -> NlaSource {
        if original.isEmpty, let sidecar, let text = try? String(contentsOf: sidecar, encoding: .utf8) {
            let lines = LyricsClient.filterCreditLines(LyricsClient.parseDualLRC(text))
            return try NlaSource(key: key, lyrics: lines)
        }
        return try NlaSource(key: key, lyrics: original)
    }

    init(key: String, lyrics: [LyricLine]) throws {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !self.key.isEmpty else { throw NlaError("缺少歌曲标识") }
        hadOriginalWordTiming = lyrics.contains(where: \.hasWordTiming)
        original = lyrics
        let rows = lyrics.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !rows.isEmpty else { throw NlaError("当前歌曲没有可对齐的歌词文本") }
        func ms(_ t: Double) throws -> Int {
            guard t.isFinite, t >= 0, t < 86_400 else { throw NlaError("歌词时间无效") }
            return Int((t * 1000).rounded())
        }
        let starts = try rows.map { try ms($0.time) / 10 * 10 }
        let texts = rows.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        lines = try rows.enumerated().map { i, row in
            let start = starts[i]
            let next = i + 1 < starts.count ? starts[i + 1] : start + 5000
            let end = try row.endTime.map(ms) ?? next
            guard next >= start else { throw NlaError("歌词行顺序无效") }
            // CC 一条字幕可含多行。YRC 内等长替换换行符，回读后按 UTF-16 区间还原。
            let text = texts[i].components(separatedBy: .newlines).joined(separator: " ")
            return NlaLine(text: text, start: start, end: max(start + 1, end))
        }
        let normalized = lines.map { "\($0.start)|\($0.end)|\($0.text)" }.joined(separator: "\n")
        fingerprint = nlaSHA256(Data(normalized.utf8))
    }

    // YRC 不携带翻译、音译和字幕区间。只从回读结果取 words，保留源快照中的全部其他字段。
    func overlay(_ yrc: String) throws -> [LyricLine] {
        let parsed = LyricsClient.parseYRC(yrc)
        let invalid = NlaError("对齐结果回读校验失败，已保留原始歌词")
        guard parsed.count == lines.count, parsed.contains(where: \.hasWordTiming) else { throw invalid }
        var i = 0
        return try original.map { row in
            guard !row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return row }
            defer { i += 1 }
            let read = parsed[i], line = lines[i]
            guard read.text.utf16.elementsEqual(line.text.utf16), read.time == Double(line.start) / 1000 else { throw invalid }
            guard read.hasWordTiming else { return row }
            var cursor = read.time
            let raw = row.text as NSString
            let leading = raw.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted).location
            var offset = 0
            let words = try read.words.enumerated().map { index, word in
                guard word.time + 0.000001 >= cursor, word.duration > 0,
                      word.endTime <= Double(line.end) / 1000 + 0.000001 else { throw invalid }
                cursor = word.endTime
                let start = offset
                if index == 0 { offset += leading }
                offset += word.text.utf16.count
                guard offset <= raw.length else { throw invalid }
                if index == read.words.count - 1 { offset = raw.length }
                return LyricWord(time: word.time, duration: word.duration,
                                 text: raw.substring(with: NSRange(location: start, length: offset - start)))
            }
            return LyricLine(id: row.id, time: row.time, text: row.text, words: words,
                             translation: row.translation, romanization: row.romanization,
                             endTime: row.endTime, isSubtitle: row.isSubtitle)
        }
    }
}

struct NlaUsage {
    var installed = 0
    var models = 0
    var cache = 0
    var total: Int { models + cache }
}

struct NlaStorage: Sendable {
    let root: URL
    init(root: URL = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("nla-v1", isDirectory: true)) {
        self.root = root
    }

    private var models: URL { root.appendingPathComponent("models", isDirectory: true) }
    private var cache: URL { root.appendingPathComponent("cache", isDirectory: true) }
    func file(_ spec: NlaArtifact) -> URL { models.appendingPathComponent(spec.file) }
    func cacheFile(_ key: String) -> URL {
        let name = nlaSHA256(Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        return cache.appendingPathComponent(name + ".json")
    }

    private func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var location = root
        try location.setResourceValues(values)
    }

    func verify() throws {
        for spec in NlaArtifact.required {
            guard FileManager.default.fileExists(atPath: file(spec).path) else {
                throw NlaError("模型或发音表未下载，请先在设置中下载模型")
            }
            try spec.verify(file(spec))
        }
    }

    func install(_ temp: URL, spec: NlaArtifact) throws {
        try spec.verify(temp)
        try Task.checkCancellation()
        try prepare(models)
        // 原子写在目标目录另建临时文件，避免跨卷移动或先删除旧资源。
        try Data(contentsOf: temp, options: .mappedIfSafe).write(to: file(spec), options: .atomic)
    }

    func usage() -> NlaUsage {
        func bytes(_ dir: URL) -> Int {
            let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            return (files ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        let valid = NlaArtifact.required.filter { (try? $0.verify(file($0))) != nil }
        return NlaUsage(installed: valid.count, models: bytes(models), cache: bytes(cache))
    }

    private struct Record: Codable {
        let songKey: String
        let modelId: String
        let sourceLyricsHash: String
        let alignedLyrics: String
        let updatedAtMs: Int64
    }

    func cached(_ source: NlaSource) -> [LyricLine]? {
        guard let data = try? Data(contentsOf: cacheFile(source.key)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.songKey == source.key, record.modelId == NlaArtifact.modelID,
              record.sourceLyricsHash == source.fingerprint else { return nil }
        return try? source.overlay(record.alignedLyrics)
    }

    struct Pending: Sendable {
        let overlay: [LyricLine]
        let temporary: URL
        let destination: URL

        func discard() { try? FileManager.default.removeItem(at: temporary) }

        // 与目标在同一目录。代次校验后只需一次原子改名，不再重新解析或写入文件内容。
        func commit() throws -> [LyricLine] {
            try Task.checkCancellation()
            guard rename(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return overlay
        }
    }

    func stage(_ yrc: String, source: NlaSource) throws -> Pending {
        try Task.checkCancellation()
        let result = try source.overlay(yrc)
        let record = Record(songKey: source.key, modelId: NlaArtifact.modelID,
                            sourceLyricsHash: source.fingerprint, alignedLyrics: yrc,
                            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        let data = try JSONEncoder().encode(record)
        try prepare(cache)
        try Task.checkCancellation()
        let temp = cache.appendingPathComponent(UUID().uuidString + ".tmp")
        do { try data.write(to: temp) }
        catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        return Pending(overlay: result, temporary: temp, destination: cacheFile(source.key))
    }

    func save(_ yrc: String, source: NlaSource) throws -> [LyricLine] {
        let pending = try stage(yrc, source: source)
        do { return try pending.commit() }
        catch {
            pending.discard()
            throw error
        }
    }

    func remove(key: String? = nil) throws {
        let target = key.map(cacheFile) ?? root
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    }
}
