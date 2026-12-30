import Foundation

private extension Array where Element == UInt8 {
    func little16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
}

/// 所有分段共享同一份字节。列只保存偏移，查词时在有序列上二分。
private struct NPRReader {
    let bytes: [UInt8]
    var offset: Int
    let limit: Int

    func check(_ valid: Bool) throws {
        if !valid { throw NlaError("NPR1 格式错误 offset=\(offset)") }
    }

    mutating func take(_ n: Int) throws -> Int {
        try check(n >= 0 && n <= limit - offset)
        defer { offset += n }
        return offset
    }

    mutating func count() throws -> Int {
        let p = try take(4)
        let n = bytes.little16(p) | bytes.little16(p + 2) << 16
        try check(n <= limit - offset)
        return n
    }

    mutating func segment() throws -> NPRReader {
        let n = try count()
        let start = try take(n)
        return NPRReader(bytes: bytes, offset: start, limit: start + n)
    }

    mutating func fixed(_ n: Int) throws -> Int {
        let s = try segment()
        try s.check(s.limit - s.offset == n)
        return s.offset
    }

    mutating func sequence() throws -> [Int] {
        let i = try take(1)
        let n = Int(bytes[i])
        let start = try take(n)
        return bytes[start..<(start + n)].map(Int.init)
    }

    mutating func sequences(_ n: Int) throws -> [[Int]] {
        var s = try segment()
        try s.check(n <= s.limit - s.offset)
        var result = [[Int]]()
        for _ in 0..<n { result.append(try s.sequence()) }
        try s.check(s.offset == s.limit)
        return result
    }

    mutating func column(_ n: Int, meta: Int? = nil, size: (Int) -> Int = { $0 }) throws -> NPRColumn {
        let lengths = try meta ?? fixed(n)
        var s = try segment()
        var offsets = [Int]()
        for i in 0..<n { offsets.append(try s.take(size(Int(bytes[lengths + i])))) }
        try s.check(s.offset == s.limit)
        offsets.append(s.offset)
        return NPRColumn(bytes: bytes, offsets: offsets)
    }
}

private struct NPRColumn {
    let bytes: [UInt8]
    let offsets: [Int]
    var count: Int { offsets.count - 1 }
    subscript(_ i: Int) -> ArraySlice<UInt8> { bytes[offsets[i]..<offsets[i + 1]] }

    func compare(_ i: Int, _ text: ArraySlice<UInt16>, width: Int = 1, base: Int = 0) -> Int {
        let n = self[i].count / width
        for j in 0..<min(n, text.count) {
            let p = offsets[i] + j * width
            let value = width == 2 ? bytes.little16(p) : Int(bytes[p]) + base
            let diff = value - Int(text[text.startIndex + j])
            if diff != 0 { return diff }
        }
        return n - text.count
    }

    func lowerBound(_ text: ArraySlice<UInt16>, width: Int = 1) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if compare(mid, text, width: width) < 0 { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

struct NlaToken {
    let text: String
    let utf16Range: Range<Int>
    let ids: [Int]
    let estimated: Bool
}

private extension UInt16 {
    var kanaSlot: Int? {
        guard (0x3040...0x30ff).contains(self), self != 0x30fb else { return nil }
        return (Int(self) - 0x3040) % 96
    }
    var latin: Bool { (65...90).contains(self) || (97...122).contains(self) || self == 39 }
    var space: Bool { Unicode.Scalar(self)?.properties.isWhitespace == true }
}

struct NlaPronunciation {
    private let bytes: [UInt8]
    private let syllables: [[Int]]
    private let mapping: Int
    private let words: NPRColumn
    private let phones: NPRColumn
    private let rules: [([UInt16], [Int])]
    private let kana: [[Int]]
    private let vowels: [Int]
    private let auxiliary: [Int]
    private let keys: NPRColumn
    private let suffix: NPRColumn
    private let readings: NPRColumn
    private let costs: Int

    init(_ data: Data) throws {
        let raw = Array(data)
        bytes = raw
        var r = NPRReader(bytes: raw, offset: 4, limit: raw.count)
        try r.check(raw.starts(with: "NPR1".utf8))
        let cn = try r.count()
        try r.check(cn <= 65_536)
        syllables = try r.sequences(cn)
        mapping = try r.take(27_648 * 2)
        for i in 0..<27_648 { try r.check(raw.little16(mapping + 2 * i) < cn) }
        let en = try r.count()
        words = try r.column(en)
        phones = try r.column(en)
        let ruleCount = try r.count()
        var pairs = [([UInt16], [Int])]()
        var part = try r.segment()
        for _ in 0..<ruleCount {
            let key = try part.sequence().map { UInt16($0) }
            try part.check(!key.isEmpty)
            pairs.append((key, try part.sequence()))
        }
        try part.check(part.offset == part.limit)
        rules = pairs.sorted { $0.0.count > $1.0.count }
        kana = try r.sequences(96)
        let v = try r.fixed(5), a = try r.fixed(3)
        vowels = raw[v..<(v + 5)].map(Int.init)
        auxiliary = raw[a..<(a + 3)].map(Int.init)
        let ja = try r.count()
        let meta = try r.fixed(ja)
        keys = try r.column(ja, meta: meta) { ($0 >> 4) * 2 }
        suffix = try r.column(ja, meta: meta) { $0 & 15 }
        readings = try r.column(ja)
        costs = try r.fixed(ja)
        try r.check(r.offset == r.limit)
    }

    private func english(_ word: String) -> ([Int], Bool) {
        let s = Array(word.lowercased().utf16)
        let index = words.lowerBound(s[...])
        if index < words.count && words.compare(index, s[...]) == 0 {
            return (phones[index].map(Int.init), false)
        }
        var ids = [Int](), i = 0
        while i < s.count {
            if let rule = rules.first(where: { s[i...].starts(with: $0.0) }) {
                ids += rule.1
                i += rule.0.count
            } else { i += 1 }
        }
        return (ids, true)
    }

    private func geminate(_ next: UInt16?) -> Int {
        guard let slot = next?.kanaSlot, let id = kana[slot].first, !vowels.contains(id) else { return 111 }
        return id
    }

    func kanaIDs(_ text: [UInt16]) -> [Int] {
        var result = [Int]()
        for (i, ch) in text.enumerated() {
            guard let slot = ch.kanaSlot else { continue }
            if slot == 35 {
                result.append(geminate(i + 1 < text.count ? text[i + 1] : nil))
                continue
            }
            let smallY = [67, 69, 71].contains(slot)
            if smallY || [1, 3, 5, 7, 9].contains(slot), let last = result.last, vowels.contains(last) {
                result.removeLast()
            }
            let skip = smallY && (result.last == auxiliary[1] || result.last == auxiliary[2])
            result += kana[slot].dropFirst(skip ? 1 : 0)
        }
        return result
    }

    private func japanese(_ s: [UInt16], start: Int) -> (Int, [Int])? {
        var best: Int?
        var longest = 0
        for n in stride(from: min(15, s.count - start), through: 1, by: -1) {
            let key = s[start..<(start + n)]
            var i = keys.lowerBound(key, width: 2)
            while i < keys.count && keys.compare(i, key, width: 2) == 0 {
                defer { i += 1 }
                let length = n + suffix[i].count
                guard length <= s.count - start, length >= longest else { continue }
                if let best, length == longest,
                   keys[best].count != n * 2 || bytes[costs + i] >= bytes[costs + best] { continue }
                if suffix.compare(i, s[(start + n)..<(start + length)], base: 0x3000) == 0 {
                    best = i
                    longest = length
                }
            }
        }
        guard let best else { return nil }
        let reading = (Array(readings[best]) + suffix[best]).map { UInt16($0) + 0x3000 }
        return (start + longest, kanaIDs(reading))
    }

    func pronounce(_ text: String) -> [NlaToken] {
        let s = Array(text.utf16)
        let ja = s.contains { (0x3040...0x30ff).contains($0) }
        let modifiers = "ぁぃぅぇぉゃゅょゎァィゥェォャュョヮー".utf16
        var tokens = [NlaToken](), i = 0
        while i < s.count {
            let ch = s[i]
            let han = (0x3400...0x9fff).contains(ch)
            var end = i + 1
            var ids = [Int]()
            var estimated = false
            if ja, han || ch.kanaSlot != nil, let match = japanese(s, start: i) {
                (end, ids) = match
                estimated = ids.isEmpty
            } else if ch.space {
                while end < s.count && s[end].space { end += 1 }
            } else if ch.latin {
                while end < s.count && s[end].latin { end += 1 }
                let word = String(decoding: s[i..<end], as: UTF16.self).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
                if !word.isEmpty { (ids, estimated) = english(word) }
            } else if ja, let slot = ch.kanaSlot {
                if slot == 35 { ids = [geminate(end < s.count ? s[end] : nil)] }
                else {
                    while end < s.count && modifiers.contains(s[end]) { end += 1 }
                    ids = kanaIDs(Array(s[i..<end]))
                }
                estimated = ids.isEmpty
            } else if han && !ja {
                let index = bytes.little16(mapping + (Int(ch) - 0x3400) * 2)
                if index != 0 { ids = syllables[index] }
                estimated = ids.isEmpty
            } else {
                if (0xd800...0xdbff).contains(ch), end < s.count, (0xdc00...0xdfff).contains(s[end]) { end += 1 }
                estimated = Unicode.Scalar(ch).map { !CharacterSet.punctuationCharacters.contains($0) } ?? true
            }
            tokens.append(NlaToken(text: String(decoding: s[i..<end], as: UTF16.self),
                                   utf16Range: i..<end, ids: ids, estimated: estimated))
            i = end
        }
        return tokens
    }
}
