import Foundation

extension LanSharedPresentation {
    private static func ms(_ time: Double) -> Int64 {
        Int64((min(86_400, max(0, time)) * 1000).rounded())
    }

    static func make(_ song: Song, lines: [LyricLine], offset: Double, cover: LanFileResource?) -> Self {
        var value = Self(name: song.title, artist: song.artist, album: song.album ?? "",
                         lyricOffsetMs: Int64((max(-3600, min(3600, offset)) * 1000).rounded()), cover: cover)
        for (i, line) in lines.enumerated() {
            let next = i + 1 < lines.count ? lines[i + 1].time : song.duration ?? line.time + 5
            let end = ms(max(line.time, line.endTime ?? next))
            let words = line.words.map { word in
                LanSharedWordTiming(startTimeMs: ms(word.time), endTimeMs: ms(max(word.time, word.endTime)),
                                    charCount: word.text.utf16.count)
            }
            value.lyrics.append(LanSharedLyricLine(text: line.text, startTimeMs: ms(line.time), endTimeMs: end,
                                                     words: words.isEmpty ? nil : words, translation: line.translation))
            if let text = line.translation {
                value.translations.append(LanSharedLyricLine(text: text, startTimeMs: ms(line.time), endTimeMs: end))
            }
            if let text = line.romanization {
                value.romanized.append(LanSharedLyricLine(text: text, startTimeMs: ms(line.time), endTimeMs: end))
            }
        }
        return value
    }

    var valid: Bool {
        guard name.utf16.count <= 512, artist.utf16.count <= 512, album.utf16.count <= 1024,
              cover?.validPresentationFile != false else { return false }
        for lines in [lyrics, translations, romanized] {
            guard lines.count <= 30_000 else { return false }
            for line in lines {
                guard line.text.utf16.count <= 16_000, line.startTimeMs >= 0, line.endTimeMs >= line.startTimeMs,
                      (line.words?.count ?? 0) <= 16_000 else { return false }
                for word in line.words ?? [] {
                    guard word.startTimeMs >= 0, word.endTimeMs >= word.startTimeMs, word.charCount >= 0 else { return false }
                }
            }
        }
        return true
    }

    func encoded() throws -> Data {
        if valid, let data = try? JSONEncoder().encode(self), data.count <= 8_388_608 { return data }
        var copy = self
        copy.lyrics = []
        copy.translations = []
        copy.romanized = []
        guard copy.valid else { throw LanCodec.Failure.limit }
        return try JSONEncoder().encode(copy)
    }

    var lines: [LyricLine] {
        func lookup(_ items: [LanSharedLyricLine]) -> [Int64: String] {
            Dictionary(items.map { ($0.startTimeMs, $0.text) }, uniquingKeysWith: { a, _ in a })
        }
        let translated = lookup(translations)
        let roman = lookup(romanized)
        return lyrics.enumerated().map { i, line in
            var words = [LyricWord]()
            let text = Array(line.text.utf16)
            var index = 0
            for word in line.words ?? [] {
                guard word.charCount <= text.count - index else { words.removeAll(); break }
                let end = index + word.charCount
                words.append(LyricWord(time: Double(word.startTimeMs) / 1000,
                                       duration: Double(word.endTimeMs - word.startTimeMs) / 1000,
                                       text: String(decoding: text[index..<end], as: UTF16.self)))
                index = end
            }
            return LyricLine(id: i, time: Double(line.startTimeMs) / 1000, text: line.text,
                             words: index == text.count ? words : [], translation: line.translation ?? translated[line.startTimeMs],
                             romanization: roman[line.startTimeMs], endTime: Double(line.endTimeMs) / 1000)
        }
    }
}
