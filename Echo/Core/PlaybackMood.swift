import Foundation

extension MoodChorusData {
    /// Legacy records lack a duration. New ones follow PlaybackChorus's 6 s / 3% tolerance.
    func matches(songID: String, seconds: Double) -> Bool {
        guard songId == songID, seconds.isFinite, seconds > 0 else { return false }
        guard let duration else { return true }
        return duration > 0 && abs(duration - seconds) <= max(6, seconds * 0.03)
    }
}

enum PlaybackMood {
    static func cached(songID: String, seconds: Double) -> MoodChorusData? {
        guard let data = MoodChorusStore.load(for: songID), data.matches(songID: songID, seconds: seconds) else {
            return nil
        }
        // A bad imported range must not reach the renderer or hide the other layer.
        let segments = data.segments.filter {
            $0.start >= 0 && $0.start < $0.end && $0.end <= 1 && !$0.mood.isEmpty
        }
        let ranges = data.chorusRanges.filter {
            $0.start >= 0 && $0.start < $0.end && $0.end <= 1 && (0...1).contains($0.intensity)
        }
        return MoodChorusData(songId: data.songId, segments: segments, chorusRanges: ranges,
                              updatedAt: data.updatedAt, duration: data.duration,
                              estimatedSegments: data.estimatedSegments, estimatedChorus: data.estimatedChorus)
    }

    /// Run off the main actor. Preserve supplied mood and chorus independently.
    /// The old local analyzer emitted a single whole-track label without a duration.
    static func analyze(songID: String, seconds: Double, lyrics: [LyricLine],
                        cached: MoodChorusData?) -> MoodChorusData? {
        let prior = cached?.matches(songID: songID, seconds: seconds) == true ? cached : nil
        guard (45...600).contains(seconds), (1...500).contains(lyrics.count) else { return prior }
        let oldSegments = prior?.segments ?? []
        let oldRanges = prior?.chorusRanges ?? []
        let legacyLabel = prior?.duration == nil && prior?.estimatedSegments == nil
            && oldRanges.isEmpty && oldSegments.count == 1
            && oldSegments[0].start == 0 && oldSegments[0].end == 1
            && ["warm", "energetic", "melancholy", "calm"].contains(oldSegments[0].mood)
        let needsMood = oldSegments.isEmpty || legacyLabel || prior?.estimatedSegments == true
        let needsChorus = oldRanges.isEmpty || prior?.estimatedChorus == true
        guard needsMood || needsChorus else { return prior }

        let lines = lyrics.filter { $0.time >= 0 && $0.time < seconds && !$0.text.isEmpty }
            .sorted { $0.time < $1.time }
            .map { LyricLine(id: $0.id, time: $0.time, text: String($0.text.prefix(256)), words: []) }
        guard !lines.isEmpty else { return prior }
        let timed = hasTiming(lines, seconds: seconds)
        var segments = oldSegments
        var ranges = oldRanges
        if needsMood {
            let windows = timed ? min(48, Int(seconds / 12.5)) : 1
            segments = moodWindows(lines, seconds: seconds, count: windows)
            if segments.isEmpty && legacyLabel { segments = oldSegments }
        }
        if needsChorus {
            ranges = timed && lines.count >= 8 ? refrains(lines, seconds: seconds) : []
        }
        guard !Task.isCancelled, !segments.isEmpty || !ranges.isEmpty else { return nil }
        if segments == oldSegments && ranges == oldRanges { return prior }
        return MoodChorusData(songId: songID, segments: segments, chorusRanges: ranges, updatedAt: Date(),
                              duration: prior?.duration ?? seconds, estimatedSegments: needsMood,
                              estimatedChorus: needsChorus)
    }

    private static func moodWindows(_ lines: [LyricLine], seconds: Double, count: Int) -> [MoodSegment] {
        var result: [MoodSegment] = []
        for index in 0..<count {
            var start = Double(index) / Double(count)
            let end = Double(index + 1) / Double(count)
            let window = lines.filter { $0.time >= start * seconds && $0.time < end * seconds }
            guard let mood = MoodChorusStore.estimatedMoodKey(from: window) else { continue }
            if let last = result.last, last.end == start, last.mood == mood {
                start = last.start
                result.removeLast()
            }
            result.append(MoodSegment(start: start, end: end, mood: mood))
        }
        return result
    }

    // Reject plain text distributed evenly over the duration and all-zero timestamps.
    private static func hasTiming(_ lines: [LyricLine], seconds: Double) -> Bool {
        guard lines.count > 1, let last = lines.last else { return false }
        let gaps = zip(lines, lines.dropFirst()).map { $1.time - $0.time }.sorted()
        let usual = gaps[gaps.count / 2]
        let even = gaps.filter { abs($0 - usual) <= 0.02 }.count
        if Double(even) < Double(gaps.count) * 0.9 { return true }
        return usual > 0.02 && !(0.8...1.2).contains((last.time + usual) / seconds)
    }

    private struct Line {
        let time: Double
        let grams: Set<String>

        init?(_ line: LyricLine) {
            let key = line.text.precomposedStringWithCompatibilityMapping.lowercased()
                .filter { $0.isLetter || $0.isNumber }
            guard !key.isEmpty else { return nil }
            time = line.time
            grams = key.count == 1 ? [key] : Set(zip(key, key.dropFirst()).map { String([$0, $1]) })
        }

        func repeats(_ other: Line) -> Bool {
            guard other.time - time >= 12 else { return false }
            let shared = grams.reduce(0) { $0 + (other.grams.contains($1) ? 1 : 0) }
            return Double(2 * shared) >= 0.72 * Double(grams.count + other.grams.count)
        }
    }

    // LyricSheetReader fallback: collect both occurrences of runs of >= 2 similar
    // lines. A single repeated word/line or an adjacent echo isn't a chorus.
    private static func refrains(_ lyrics: [LyricLine], seconds: Double) -> [ChorusRange] {
        let lines = lyrics.compactMap(Line.init)
        guard lines.count >= 8 else { return [] }
        var lengths = [Int](repeating: 0, count: lines.count)
        for lag in 2..<lines.count {
            if Task.isCancelled { return [] }
            var first = 0
            while first + lag < lines.count {
                var length = 0
                while length < lag, first + lag + length < lines.count,
                      lines[first + length].repeats(lines[first + lag + length]) {
                    length += 1
                }
                if length >= 2 {
                    lengths[first] = max(lengths[first], length)
                    lengths[first + lag] = max(lengths[first + lag], length)
                }
                first += max(1, length)
            }
        }
        var result: [ChorusRange] = []
        for (first, length) in lengths.enumerated() where length > 0 {
            let after = first + length
            let start = lines[first].time / seconds
            let next = after < lines.count ? lines[after].time : seconds
            let end = min(next, lines[after - 1].time + 9) / seconds
            guard end > start else { continue }
            let intensity = min(1, 0.5 + Double(length) * 0.08)
            if let last = result.last, start < last.end {
                result.removeLast()
                result.append(ChorusRange(start: last.start, end: max(last.end, end),
                                          intensity: max(last.intensity, intensity)))
            } else {
                result.append(ChorusRange(start: start, end: end, intensity: intensity))
            }
        }
        return result
    }
}
