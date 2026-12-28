import Foundation

// MARK: - Request Epoch (anti track-switch pollution across race / probe / pin / lyrics)

final class PlaybackRequestEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    var current: UInt64 {
        lock.withLock { value }
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.withLock {
            value &+= 1
            return value
        }
    }

    func isCurrent(_ epoch: UInt64) -> Bool {
        lock.withLock { value == epoch }
    }
}

// MARK: - Canonical Song Identity (aligns Android CanonicalSongIdentity.kt)

struct CanonicalSongDescriptor: Equatable, Hashable, Sendable {
    let normalizedTitle: String
    let normalizedArtists: String
    let versionTags: Set<String>
    let duration: TimeInterval?

    var baseKey: String {
        let tags = versionTags.sorted().joined(separator: ",")
        return "canonical:\(normalizedTitle)|\(normalizedArtists)|\(tags)"
    }

    func matches(_ other: CanonicalSongDescriptor) -> Bool {
        baseKey == other.baseKey && CanonicalSongIdentity.isDurationCompatible(duration, other.duration)
    }
}

enum CanonicalSongIdentity {
    static let minDurationToleranceSeconds: TimeInterval = 3.0
    static let durationToleranceRatio: Double = 0.02

    static func isDurationCompatible(_ first: TimeInterval?, _ second: TimeInterval?) -> Bool {
        guard let a = first, a.isFinite, a > 0,
              let b = second, b.isFinite, b > 0 else {
            return true
        }
        let diff = abs(a - b)
        let tolerance = max(minDurationToleranceSeconds, max(a, b) * durationToleranceRatio)
        return diff <= tolerance
    }

    static func descriptor(for song: Song) -> CanonicalSongDescriptor? {
        buildDescriptor(title: song.title, artist: song.artist, duration: song.duration)
    }

    static func baseKey(for song: Song) -> String? {
        descriptor(for: song)?.baseKey
    }

    static func buildDescriptor(title: String, artist: String, duration: TimeInterval?) -> CanonicalSongDescriptor? {
        let halfWidthTitle = normalizeWidthAndBrackets(title).lowercased()
        guard !halfWidthTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var versionTags = Set<String>()
        var featArtists: [String] = []

        // 1. Extract parenthesized version tags and feat. artists while preserving normal subtitles.
        let titleAfterParens = replaceMatches(in: halfWidthTitle, regex: parenSegmentRegex) { match, ns in
            let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let innerNS = inner as NSString
            if let featMatch = featPrefixRegex.firstMatch(in: inner, range: NSRange(location: 0, length: innerNS.length)) {
                let rest = innerNS.substring(from: NSMaxRange(featMatch.range)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { featArtists.append(rest) }
                return " "
            }
            let detected = detectVersionTags(inner)
            if !detected.isEmpty {
                versionTags.formUnion(detected)
                return " "
            }
            return " \(inner) "
        }

        // 2. Inline feat./ft./featuring outside parentheses.
        let titleWithoutFeat = replaceMatches(in: titleAfterParens, regex: featInlineRegex) { match, ns in
            let rest = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { featArtists.append(rest) }
            return " "
        }

        // 3. Trailing version markers outside parentheses (e.g. "Song - Live", "Song 伴奏").
        let titleWithoutTrailing = replaceMatches(in: titleWithoutFeat, regex: trailingVersionRegex) { match, ns in
            let seg = ns.substring(with: match.range(at: 1))
            let detected = detectVersionTags(seg)
            if !detected.isEmpty {
                versionTags.formUnion(detected)
                return " "
            }
            return ns.substring(with: match.range)
        }

        let normalizedTitle = stripPunctuationAndWhitespace(titleWithoutTrailing)
        guard !normalizedTitle.isEmpty else { return nil }

        var rawArtists = splitArtists(artist)
        for feat in featArtists {
            rawArtists.append(contentsOf: splitArtists(feat))
        }
        var seenArtists = Set<String>()
        let normalizedArtists = rawArtists
            .map { stripPunctuationAndWhitespace(normalizeWidthAndBrackets($0).lowercased()) }
            .filter { !$0.isEmpty && seenArtists.insert($0).inserted }
            .sorted()

        guard !normalizedArtists.isEmpty else { return nil }

        return CanonicalSongDescriptor(
            normalizedTitle: normalizedTitle,
            normalizedArtists: normalizedArtists.joined(separator: "/"),
            versionTags: versionTags,
            duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        )
    }

    private static func normalizeWidthAndBrackets(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            switch scalar.value {
            case 0x3000:
                result.append(" ")
            case 0xFF01...0xFF5E:
                if let ascii = UnicodeScalar(scalar.value - 0xFEE0) {
                    result.unicodeScalars.append(ascii)
                }
            case 0x3010, 0x300C, 0x300E, 0x3014, 0x300A, 0x005B:
                // （ 【 「 『 〔 《 [
                result.append("(")
            case 0x3011, 0x300D, 0x300F, 0x3015, 0x300B, 0x005D:
                // ） 】 」 』 〕 》 ]
                result.append(")")
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func stripPunctuationAndWhitespace(_ input: String) -> String {
        input.filter { $0.isLetter || $0.isNumber }
    }

    private static func splitArtists(_ raw: String) -> [String] {
        let normalized = normalizeWidthAndBrackets(raw).lowercased()
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let ns = normalized as NSString
        let matches = artistSplitRegex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
        var parts: [String] = []
        var cursor = 0
        for match in matches {
            let chunk = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { parts.append(chunk) }
            cursor = NSMaxRange(match.range)
        }
        let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    private static func detectVersionTags(_ segment: String) -> Set<String> {
        let cleaned = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let range = NSRange(location: 0, length: (cleaned as NSString).length)
        var tags = Set<String>()
        for (tag, regex) in versionTagRules {
            if regex.firstMatch(in: cleaned, range: range) != nil {
                tags.insert(tag)
            }
        }
        return tags
    }

    private static func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var output = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            output += transform(match, ns)
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            output += ns.substring(from: cursor)
        }
        return output
    }

    private static let parenSegmentRegex = try! NSRegularExpression(pattern: #"\(([^()]+)\)"#)
    private static let featPrefixRegex = try! NSRegularExpression(
        pattern: #"^(?:feat\.?|ft\.?|featuring)\s+"#,
        options: .caseInsensitive
    )
    private static let featInlineRegex = try! NSRegularExpression(
        pattern: #"\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#,
        options: .caseInsensitive
    )
    private static let trailingVersionRegex = try! NSRegularExpression(
        pattern: #"(?:\s*[-~—]\s*|\s+)(live|现场版?|演唱会|remix|混音版?|dj版?|伴奏|纯音乐|instrumental|off\s*vocal|inst\.?|翻唱版?|cover|acoustic|demo|acapella|a\s*cappella|sped\s*up|slowed|nightcore|tv\s*size|extended)$"#,
        options: .caseInsensitive
    )
    private static let artistSplitRegex = try! NSRegularExpression(
        pattern: #"\s*(?:/|、|,|&|×|;|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#,
        options: .caseInsensitive
    )

    private static let versionTagRules: [(String, NSRegularExpression)] = [
        ("live", try! NSRegularExpression(pattern: #"(?:\blive\b|现场|演唱会|\bconcert\b|\bunplugged\b|不插电)"#, options: .caseInsensitive)),
        ("remix", try! NSRegularExpression(pattern: #"(?:\bremix\b|混音|电音|\bdj\b|dj版|\bclub\b|\bmashup\b|\bbootleg\b)"#, options: .caseInsensitive)),
        ("instrumental", try! NSRegularExpression(pattern: #"(?:\binstrumental\b|伴奏|纯音乐|卡拉ok|\bkaraoke\b|\boff\s*vocal\b|\binst\.?\b|\bminus\s*one\b|消音)"#, options: .caseInsensitive)),
        ("cover", try! NSRegularExpression(pattern: #"(?:\bcover\b|翻唱)"#, options: .caseInsensitive)),
        ("acoustic", try! NSRegularExpression(pattern: #"(?:\bacoustic\b|木吉他|原声版)"#, options: .caseInsensitive)),
        ("demo", try! NSRegularExpression(pattern: #"(?:\bdemo\b|小样|试听版)"#, options: .caseInsensitive)),
        ("acapella", try! NSRegularExpression(pattern: #"(?:\bacapella\b|\ba\s*cappella\b|阿卡贝拉|纯人声)"#, options: .caseInsensitive)),
        ("sped_up", try! NSRegularExpression(pattern: #"(?:\bsped\s*up\b|\bspeed\s*up\b|加速版|\bnightcore\b)"#, options: .caseInsensitive)),
        ("slowed", try! NSRegularExpression(pattern: #"(?:\bslowed\b|\breverb\b|降调|慢放)"#, options: .caseInsensitive)),
        ("tv_size", try! NSRegularExpression(pattern: #"(?:\btv\s*size\b|tv版|短版|\bshort\s*ver\b)"#, options: .caseInsensitive)),
        ("extended", try! NSRegularExpression(pattern: #"(?:\bextended\b|加长版|\bfull\s*ver\b)"#, options: .caseInsensitive))
    ]
}

extension Song {
    func pinKey() -> String? {
        guard platform != .bilibili && platform != .ximalaya else { return nil }
        let idTrimmed = platformId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !idTrimmed.isEmpty {
            return "\(platform.rawValue):\(idTrimmed)"
        }
        if let hash = raw["hash"]?.trimmingCharacters(in: .whitespacesAndNewlines), !hash.isEmpty {
            return "\(platform.rawValue):hash:\(hash)"
        }
        return nil
    }

    func canonicalBaseKey() -> String? {
        CanonicalSongIdentity.baseKey(for: self)
    }

    var preferredTrackKey: String {
        let idTrimmed = platformId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !idTrimmed.isEmpty { return idTrimmed }
        return raw["hash"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

// MARK: - PlaybackSourceStore (aligns Android PlaybackSources.kt)

struct SourcePinEntry: Codable, Equatable, Sendable {
    let source: PlaybackSource
    let manual: Bool
    var duration: TimeInterval?
    var consecutiveFailures: Int
    var lastAccessedAt: Date

    init(
        source: PlaybackSource,
        manual: Bool,
        duration: TimeInterval? = nil,
        consecutiveFailures: Int = 0,
        lastAccessedAt: Date = Date()
    ) {
        self.source = source
        self.manual = manual
        self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.consecutiveFailures = max(0, consecutiveFailures)
        self.lastAccessedAt = lastAccessedAt
    }

    /// Aligns Android `mergePin`: auto-records never overwrite a manual fixed source.
    static func merge(
        existing: SourcePinEntry?,
        source: PlaybackSource,
        manual: Bool,
        duration: TimeInterval?,
        now: Date = Date()
    ) -> SourcePinEntry {
        let validDuration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let effectiveDuration = validDuration ?? existing?.duration
        if !manual, let existing, existing.manual {
            return SourcePinEntry(
                source: existing.source,
                manual: true,
                duration: effectiveDuration,
                consecutiveFailures: existing.consecutiveFailures,
                lastAccessedAt: now
            )
        }
        return SourcePinEntry(
            source: source,
            manual: manual,
            duration: effectiveDuration,
            consecutiveFailures: 0,
            lastAccessedAt: now
        )
    }
}

private struct PlaybackSourcesDiskSnapshot: Codable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let pins: [String: SourcePinEntry]
    let legacyFixedSources: [String: String]
}

final class PlaybackSourceStore: @unchecked Sendable {
    static let shared = PlaybackSourceStore()

    static let defaultCapacity = 1000
    static let defaultFailureInvalidationThreshold = 2
    static let legacyFixedSourcePrefix = "echo.resolver.fixedSource."

    private let lock = NSLock()
    private let fileURL: URL?
    private let userDefaults: UserDefaults
    private let capacity: Int
    private let failureThreshold: Int
    private let synchronousPersistence: Bool
    private let ioQueue = DispatchQueue(label: "echo.playback.sources.io", qos: .utility)

    private var pins: [String: SourcePinEntry] = [:]
    private var legacyFixedSources: [String: String] = [:]

    static var defaultFileURL: URL {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return support.appendingPathComponent("Echo", isDirectory: true)
            .appendingPathComponent("playback-sources.json")
    }

    init(
        fileURL: URL? = PlaybackSourceStore.defaultFileURL,
        userDefaults: UserDefaults = .standard,
        capacity: Int = PlaybackSourceStore.defaultCapacity,
        failureThreshold: Int = PlaybackSourceStore.defaultFailureInvalidationThreshold,
        synchronousPersistence: Bool = false
    ) {
        self.fileURL = fileURL
        self.userDefaults = userDefaults
        self.capacity = max(1, capacity)
        self.failureThreshold = max(1, failureThreshold)
        self.synchronousPersistence = synchronousPersistence
        loadFromDiskAndMigrateLegacy()
    }

    func readEntry(for song: Song, now: Date = Date()) -> SourcePinEntry? {
        guard song.platform != .bilibili && song.platform != .ximalaya else { return nil }
        let result: SourcePinEntry? = lock.withLock {
            let primary = song.pinKey()
            let canonical = song.canonicalBaseKey()
            let keys = [primary, canonical].compactMap { $0 }
            let matches = keys.filter { key in
                guard let entry = pins[key] else { return false }
                return key == primary || CanonicalSongIdentity.isDurationCompatible(entry.duration, song.duration)
            }
            if let key = matches.first(where: { pins[$0]?.manual == true }) ?? matches.first,
               var entry = pins[key] {
                entry.lastAccessedAt = now
                pins[key] = entry
                return entry
            }
            // Promote any legacy title|artist manual fixed source on read.
            let legacyKey = legacyIdentityKey(for: song)
            if let raw = legacyFixedSources.removeValue(forKey: legacyKey)
                ?? consumeLegacyUserDefaultsRaw(for: legacyKey),
               let fixed = FixedAudioSource(rawValue: raw),
               let migrated = playbackSource(from: fixed, for: song) {
                let entry = SourcePinEntry(
                    source: migrated,
                    manual: true,
                    duration: song.duration,
                    consecutiveFailures: 0,
                    lastAccessedAt: now
                )
                storeUnderSongKeys(song: song, entry: entry)
                trimLocked()
                persistLocked()
                return entry
            }
            return nil
        }
        return result
    }

    func read(for song: Song, now: Date = Date()) -> PlaybackSource? {
        readEntry(for: song, now: now)?.source
    }

    /// Records an automatically confirmed playback source. Never overwrites manual pins,
    /// ignores GD fallback, ignores listen-together sessions, and ignores stale epochs.
    @discardableResult
    func recordAuto(
        _ source: PlaybackSource,
        for song: Song,
        isListenTogetherActive: Bool = false,
        isEpochCurrent: Bool = true,
        now: Date = Date()
    ) -> Bool {
        guard !isListenTogetherActive, isEpochCurrent, source.isPinnable,
              song.platform != .bilibili && song.platform != .ximalaya else {
            return false
        }
        let primary = song.pinKey()
        let canonical = song.canonicalBaseKey()
        guard primary != nil || canonical != nil else { return false }

        let changed: Bool = lock.withLock {
            // Migrate any pending legacy manual fixed source first so auto never overwrites it.
            if promoteLegacyIfPresentLocked(for: song, now: now) {
                trimLocked()
                persistLocked()
                return false
            }

            // A canonical manual choice also protects aliases on other platforms.
            // Never retime that choice to fit a different cut of the song.
            if let primary, pins[primary]?.manual == true { return false }
            if let canonical, let fixed = pins[canonical], fixed.manual,
               CanonicalSongIdentity.isDurationCompatible(fixed.duration, song.duration) { return false }
            var didChange = false
            for key in [primary, canonical].compactMap({ $0 }) {
                let existing = pins[key]
                guard existing?.manual != true else { continue }
                let merged = SourcePinEntry.merge(
                    existing: existing, source: source, manual: false, duration: song.duration, now: now
                )
                if existing?.source != merged.source || existing?.duration != merged.duration
                    || existing?.consecutiveFailures != merged.consecutiveFailures {
                    didChange = true
                }
                pins[key] = merged
            }
            if didChange {
                trimLocked()
                persistLocked()
            }
            return didChange
        }
        return changed
    }

    /// Sets or clears a manual fixed source for the given song.
    func setManual(_ source: PlaybackSource?, for song: Song, now: Date = Date()) {
        let legacyKey = legacyIdentityKey(for: song)
        lock.withLock {
            legacyFixedSources.removeValue(forKey: legacyKey)
            userDefaults.removeObject(forKey: Self.legacyFixedSourcePrefix + legacyKey)

            let primary = song.pinKey()
            let canonical = song.canonicalBaseKey()
            if let source, source.isPinnable {
                let entry = SourcePinEntry(
                    source: source,
                    manual: true,
                    duration: song.duration,
                    consecutiveFailures: 0,
                    lastAccessedAt: now
                )
                if let primary { pins[primary] = entry }
                if let canonical, canonical != primary { pins[canonical] = entry }
                trimLocked()
            } else {
                if let primary { pins.removeValue(forKey: primary) }
                if let canonical, CanonicalSongIdentity.isDurationCompatible(pins[canonical]?.duration, song.duration) {
                    pins.removeValue(forKey: canonical)
                }
            }
            persistLocked()
        }
    }

    /// Convenience bridge for UI (`SourceSwitchSheet` / `FixedAudioSourceStore`).
    func setManualFixed(_ fixed: FixedAudioSource, for song: Song, now: Date = Date()) {
        if fixed == .auto {
            setManual(nil, for: song, now: now)
        } else if let source = playbackSource(from: fixed, for: song) {
            setManual(source, for: song, now: now)
        }
    }

    func manualFixedSource(for song: Song) -> FixedAudioSource {
        guard let entry = readEntry(for: song), entry.manual else { return .auto }
        return fixedAudioSource(from: entry.source)
    }

    /// Records a failure when trying the pinned source alone. Auto pins are invalidated once
    /// `consecutiveFailures >= failureThreshold`. Manual pins are never auto-invalidated.
    /// Returns `true` if an auto pin was invalidated.
    @discardableResult
    func recordPinFailure(
        for song: Song,
        failedSource: PlaybackSource,
        isEpochCurrent: Bool = true,
        now: Date = Date()
    ) -> Bool {
        guard isEpochCurrent else { return false }
        let keys = [song.pinKey(), song.canonicalBaseKey()].compactMap { $0 }
        guard !keys.isEmpty else { return false }

        var invalidated = false
        lock.withLock {
            var changed = false
            for key in keys {
                guard var entry = pins[key], entry.source == failedSource else { continue }
                guard !entry.manual, CanonicalSongIdentity.isDurationCompatible(entry.duration, song.duration) else { continue }
                entry.consecutiveFailures += 1
                entry.lastAccessedAt = now
                if entry.consecutiveFailures >= failureThreshold {
                    pins.removeValue(forKey: key)
                    invalidated = true
                } else {
                    pins[key] = entry
                }
                changed = true
            }
            if changed {
                persistLocked()
            }
        }
        return invalidated
    }

    func recordPinSuccess(for song: Song, source: PlaybackSource, now: Date = Date()) {
        let keys = [song.pinKey(), song.canonicalBaseKey()].compactMap { $0 }
        guard !keys.isEmpty else { return }
        lock.withLock {
            var changed = false
            for key in keys {
                guard var entry = pins[key], entry.source == source,
                      CanonicalSongIdentity.isDurationCompatible(entry.duration, song.duration) else { continue }
                if entry.consecutiveFailures != 0 {
                    entry.consecutiveFailures = 0
                    entry.lastAccessedAt = now
                    pins[key] = entry
                    changed = true
                }
            }
            if changed {
                persistLocked()
            }
        }
    }

    func entryCount() -> Int {
        lock.withLock { pins.count }
    }

    func clearAll() {
        lock.withLock {
            pins.removeAll()
            legacyFixedSources.removeAll()
            persistLocked()
        }
    }

    func flush() {
        ioQueue.sync {}
    }

    // MARK: - Helpers & Migration

    private func legacyIdentityKey(for song: Song) -> String {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(title)|\(artist)"
    }

    private func playbackSource(from fixed: FixedAudioSource, for song: Song) -> PlaybackSource? {
        switch fixed {
        case .auto:
            return nil
        case .direct:
            return PlaybackSource(kind: .direct, platform: song.platform.sourceCode)
        case .kugou, .kuwo, .netease, .migu, .qq:
            guard let target = fixed.targetPlatform else { return nil }
            return PlaybackSource(kind: .cross, platform: target.sourceCode, trackId: "")
        }
    }

    private func fixedAudioSource(from source: PlaybackSource) -> FixedAudioSource {
        switch source.kind {
        case .direct:
            return .direct
        case .cross, .imported:
            switch source.targetPlatform {
            case .kugou: return .kugou
            case .kuwo: return .kuwo
            case .netease: return .netease
            case .migu: return .migu
            case .qq: return .qq
            default: return .auto
            }
        case .gd:
            return .auto
        }
    }

    private func consumeLegacyUserDefaultsRaw(for legacyKey: String) -> String? {
        let fullKey = Self.legacyFixedSourcePrefix + legacyKey
        guard let raw = userDefaults.string(forKey: fullKey) else { return nil }
        userDefaults.removeObject(forKey: fullKey)
        return raw
    }

    private func promoteLegacyIfPresentLocked(for song: Song, now: Date) -> Bool {
        let legacyKey = legacyIdentityKey(for: song)
        guard let raw = legacyFixedSources.removeValue(forKey: legacyKey)
            ?? consumeLegacyUserDefaultsRaw(for: legacyKey),
              let fixed = FixedAudioSource(rawValue: raw),
              let migrated = playbackSource(from: fixed, for: song) else {
            return false
        }
        let entry = SourcePinEntry(
            source: migrated,
            manual: true,
            duration: song.duration,
            consecutiveFailures: 0,
            lastAccessedAt: now
        )
        storeUnderSongKeys(song: song, entry: entry)
        return true
    }

    private func storeUnderSongKeys(song: Song, entry: SourcePinEntry) {
        if let primary = song.pinKey() {
            pins[primary] = entry
        }
        if let canonical = song.canonicalBaseKey() {
            pins[canonical] = entry
        }
    }

    private func trimLocked() {
        guard pins.count > capacity else { return }
        let overflow = pins.count - capacity
        let victims = pins.sorted { $0.value.lastAccessedAt < $1.value.lastAccessedAt }.prefix(overflow)
        for (key, _) in victims {
            pins.removeValue(forKey: key)
        }
    }

    private func makeSnapshotLocked() -> PlaybackSourcesDiskSnapshot {
        PlaybackSourcesDiskSnapshot(
            schemaVersion: PlaybackSourcesDiskSnapshot.currentSchemaVersion,
            pins: pins,
            legacyFixedSources: legacyFixedSources
        )
    }

    private func loadFromDiskAndMigrateLegacy() {
        var migratedAny = false
        lock.withLock {
            if let fileURL,
               let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode(PlaybackSourcesDiskSnapshot.self, from: data),
               decoded.schemaVersion == PlaybackSourcesDiskSnapshot.currentSchemaVersion {
                pins = decoded.pins.filter { $0.value.source.isPinnable }
                legacyFixedSources = decoded.legacyFixedSources
            }
            // Scan legacy UserDefaults keys written by old FixedAudioSourceStore.
            let dict = userDefaults.dictionaryRepresentation()
            for (key, value) in dict where key.hasPrefix(Self.legacyFixedSourcePrefix) {
                let identity = String(key.dropFirst(Self.legacyFixedSourcePrefix.count))
                if let raw = value as? String,
                   let parsed = FixedAudioSource(rawValue: raw),
                   parsed != .auto,
                   !identity.isEmpty {
                    if legacyFixedSources[identity] == nil {
                        legacyFixedSources[identity] = parsed.rawValue
                    }
                    migratedAny = true
                }
                userDefaults.removeObject(forKey: key)
            }
            trimLocked()
            if migratedAny {
                persistLocked()
            }
        }
    }

    private static func writeSnapshot(_ snapshot: PlaybackSourcesDiskSnapshot, to fileURL: URL) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Best-effort persistence; failures do not block playback.
        }
    }

    // Enqueue in mutation order so a slower writer cannot resurrect an old pin.
    private func persistLocked() {
        guard let fileURL else { return }
        let snapshot = makeSnapshotLocked()
        if synchronousPersistence {
            ioQueue.sync {
                Self.writeSnapshot(snapshot, to: fileURL)
            }
        } else {
            ioQueue.async {
                Self.writeSnapshot(snapshot, to: fileURL)
            }
        }
    }
}
