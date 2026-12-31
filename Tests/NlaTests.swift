import Foundation
import XCTest
@testable import Echo

final class NlaTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    // 同安卓 NlaPronunciationTest 的微型 NPR1 结构。测试目标不需要分发真实资源。
    private func dictionary() -> Data {
        var d = Data("NPR1".utf8)
        func int(_ n: Int) {
            for i in 0..<4 { d.append(UInt8(truncatingIfNeeded: n >> (8 * i))) }
        }
        func segment(_ bytes: [UInt8]) {
            int(bytes.count)
            d.append(contentsOf: bytes)
        }
        int(3)
        segment([0, 2, 17, 12, 3, 27, 4, 24])
        var map = [UInt8](repeating: 0, count: 27_648 * 2)
        map[(0x4f60 - 0x3400) * 2] = 1
        map[(0x597d - 0x3400) * 2] = 2
        d.append(contentsOf: map)
        int(2)
        segment([5, 4])
        segment(Array("hellolove".utf8))
        segment([5, 3])
        segment([11, 90, 15, 18, 88, 15, 4, 9])
        int(3)
        segment([1, 115, 1, 22, 2, 115, 104, 1, 46, 1, 97, 1, 4])
        let kana: [UInt16: [UInt8]] = [
            0x306d: [17, 8], 0x3053: [14, 18], 0x304d: [14, 12], 0x3083: [13, 4],
            0x3057: [46, 12], 0x307d: [16, 18], 0x3042: [4], 0x3044: [12]
        ]
        var codes = [UInt8]()
        for i in 0..<96 {
            let ids = kana[UInt16(0x3040 + i)] ?? []
            codes += [UInt8(ids.count)] + ids
        }
        segment(codes)
        segment([4, 12, 67, 8, 18])
        segment([13, 46, 95])
        int(3)
        segment([16, 18, 16])
        segment("愛愛猫".utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
        segment("しい".utf16.map { UInt8(truncatingIfNeeded: $0) })
        segment([2, 2, 2])
        segment("アイアイネコ".utf16.map { UInt8(truncatingIfNeeded: $0) })
        segment([1, 1, 1])
        return d
    }

    private func scores(_ labels: [Int]) -> [Float] {
        labels.flatMap { label in (0..<127).map { $0 == label ? Float(-0.1) : -20 } }
    }

    private func source(_ key: String = "song") throws -> NlaSource {
        try NlaSource(key: key, lyrics: [
            LyricLine(id: 3, time: 1.239, text: "你好", words: [], translation: "Hi", romanization: "ni hao",
                      endTime: 1.9, isSubtitle: true),
            LyricLine(id: 7, time: 2, text: "Hello", words: [])
        ])
    }

    private let yrc = "[1230,670](1300,40,0)你(1400,60,0)好\n[2000,5000]Hello"

    func testMelSilenceAndShortInput() throws {
        let frontend = NlaMelFrontend()
        for samples in [399, 16_000] {
            let result = try frontend.compute([Float](repeating: 0, count: samples))
            XCTAssertEqual(result.count, 160_000)
            XCTAssertTrue(result.allSatisfy { $0 == Float(log(1e-10)) })
        }
    }

    func testMelSinePeakAndBandMajorLayout() throws {
        let input = (0..<16000).map { Float(0.5 * sin(2 * Double.pi * 1000 * Double($0) / 16000)) }
        let mel = try NlaMelFrontend().compute(input)
        XCTAssertEqual(mel[27 * 2000 + 49], 5.907105, accuracy: 0.0001)
        XCTAssertEqual(mel[27 * 2000 + 98], NlaMelFrontend.silence)
        XCTAssertEqual((0..<80).max { mel[$0 * 2000 + 49] < mel[$1 * 2000 + 49] }, 27)
    }

    func testChunkBoundariesAndCenterCrop() {
        XCTAssertEqual(NlaSpec.chunks(samples: 320000), [0..<320000])
        for n in [16000, 319999, 320000, 320001, 576000, 576001, 800000, 19200000] {
            var cursor = 0
            for chunk in NlaSpec.chunks(samples: n) {
                let frames = NlaSpec.frames(chunk, total: n)
                XCTAssertEqual(cursor, chunk.lowerBound / 320 + frames.lowerBound)
                cursor += frames.count
            }
            XCTAssertEqual(cursor, (n + 319) / 320)
        }
        XCTAssertEqual(NlaSpec.frames(0..<320000, total: 600000), 0..<900)
        XCTAssertEqual(NlaSpec.frames(256000..<576000, total: 600000), 100..<900)
    }

    func testResamplerDownmixFilterAndTail() {
        var down = NlaResampler(rate: 48000)
        for i in 0..<7 { down.push(Float(i)) }
        XCTAssertEqual(down.finish().window(0..<3), [0, 2, 5])
        var up = NlaResampler(rate: 8000)
        up.push(0)
        up.push(1)
        XCTAssertEqual(up.finish().window(0..<4), [0, 0.5, 1, 1])
        var nonInteger = NlaResampler(rate: 44100)
        for _ in 0..<44100 { nonInteger.push(0.5) }
        XCTAssertEqual(nonInteger.finish().count, 16000)
    }

    func testDurationAndPreviewGuard() {
        XCTAssertThrowsError(try NlaSpec.validate(samples: 15999, expectedSeconds: nil))
        XCTAssertNoThrow(try NlaSpec.validate(samples: 16000, expectedSeconds: nil))
        XCTAssertNoThrow(try NlaSpec.validate(samples: 16000 * 100, expectedSeconds: 120))
        XCTAssertThrowsError(try NlaSpec.validate(samples: 16000 * 99, expectedSeconds: 120))
        XCTAssertThrowsError(try NlaSpec.validate(samples: NlaSpec.maxSamples + 1, expectedSeconds: nil))
    }

    func testPronunciationSpansAndLongestEnglishRule() throws {
        let table = try NlaPronunciation(dictionary())
        let tokens = table.pronounce("你好  'Hello' sha!猫😀2")
        XCTAssertEqual(tokens.map(\.text), ["你", "好", "  ", "'Hello'", " ", "sha", "!", "猫", "😀", "2"])
        XCTAssertEqual(tokens[3].ids, [11, 90, 15, 18, 88])
        XCTAssertEqual(tokens[5].ids, [46, 4])
        XCTAssertTrue(tokens[5].estimated)
        XCTAssertEqual(tokens[8].utf16Range.count, 2)
        XCTAssertEqual(tokens[9].utf16Range.lowerBound, tokens[8].utf16Range.upperBound)
    }

    func testJapaneseKeysSuffixAndKana() throws {
        let table = try NlaPronunciation(dictionary())
        let tokens = table.pronounce("猫愛しいきゃっぽっ")
        XCTAssertEqual(tokens.map(\.text), ["猫", "愛しい", "きゃ", "っ", "ぽ", "っ"])
        XCTAssertEqual(tokens.map(\.ids), [[17, 8, 14, 18], [4, 12, 46, 12, 12], [14, 13, 4], [16], [16, 18], [111]])
    }

    func testRejectBadNPR1LengthsMappingAndTrailingBytes() {
        let original = dictionary()
        for offset in [0, 4, 8, 20] {
            var damaged = original
            damaged[offset] = 255
            XCTAssertThrowsError(try NlaPronunciation(damaged))
        }
        XCTAssertThrowsError(try NlaPronunciation(Data(original.dropLast())))
        XCTAssertThrowsError(try NlaPronunciation(original + Data([0])))
        XCTAssertThrowsError(try NlaPronunciation(Data()))
    }

    func testKnownCTCPath() throws {
        let frames = scores([0, 4, 4, 0, 0, 12, 12, 0])
        XCTAssertEqual(try NlaCTC.path(frames, frames: 0..<8, target: [4, 12]), [1..<3, 5..<7])
    }

    func testRepeatedPhonesRequireBlank() throws {
        XCTAssertNil(try NlaCTC.path(scores([5, 5]), frames: 0..<2, target: [5, 5]))
        XCTAssertEqual(try NlaCTC.path(scores([5, 5, 0, 5]), frames: 0..<4, target: [5, 5]), [0..<2, 3..<4])
        for target in [[], [0], [127]] {
            XCTAssertNil(try NlaCTC.path(scores([5]), frames: 0..<1, target: target))
        }
    }

    func testSoftmaxStableAndRejectsNaN() throws {
        var logits = [Float](repeating: 10000, count: 127)
        try NlaCTC.logSoftmax(&logits)
        XCTAssertEqual(logits.reduce(0.0) { $0 + exp(Double($1)) }, 1, accuracy: 1e-6)
        logits[3] = .nan
        XCTAssertThrowsError(try NlaCTC.logSoftmax(&logits))
    }

    func testWindowExcludesFrameAcrossMidpoint() {
        let lines = [NlaLine(text: "你", start: 0, end: 100), NlaLine(text: "好", start: 205, end: 500)]
        XCTAssertEqual(NlaCTC.window(lines, index: 0, count: 50), 0..<7)
        XCTAssertEqual(NlaCTC.window(lines, index: 1, count: 50), 8..<50)
    }

    func testAndroidCTCYRCVector() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = [NlaLine(text: "「你 好！」", start: 0, end: 160), NlaLine(text: "好你", start: 200, end: 360)]
        var logits = scores([0,17,12,27,4,24,0,0,0,0,0,27,4,24,17,12,0,0])
        let output = try NlaCTC.yrc(logits: &logits, lines: lines, table: table)
        XCTAssertEqual(output, "[0,160](20,40,0)「你 (60,60,0)好！」\n[200,160](220,60,0)好(280,40,0)你")
        XCTAssertEqual(LyricsClient.parseYRC(output).map(\.text), lines.map(\.text))
    }

    func testNoPathKeepsLineAndNeverReportsAllFailedAsSuccess() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = [NlaLine(text: "你", start: 0, end: 40), NlaLine(text: "好", start: 40, end: 60)]
        var logits = scores([17,12,27])
        XCTAssertEqual(try NlaCTC.yrc(logits: &logits, lines: lines, table: table), "[0,40](0,40,0)你\n[40,20]好")
        var empty = [Float]()
        XCTAssertThrowsError(try NlaCTC.yrc(logits: &empty, lines: lines, table: table))
    }

    func testManifestAndDownloadSources() throws {
        XCTAssertEqual(NlaArtifact.required.map(\.size), [2_427_000, 4_249_485])
        XCTAssertEqual(try NlaArtifact.model.url(base: NlaArtifact.primary).absoluteString,
                       "https://gitee.com/a269180/echo-public/raw/master/models/nla-v1/nla-t-v1.pte")
        XCTAssertEqual(try NlaArtifact.pronunciation.url(base: NlaArtifact.mirror).absoluteString,
                       "http://43.226.36.54:18080/models/nla-v1/nla-pron-v1.bin")
        XCTAssertEqual(NlaArtifact.migratedBase(NlaArtifact.legacyPrimary), NlaArtifact.primary)
        XCTAssertEqual(NlaArtifact.migratedBase(NlaArtifact.legacyPrimary + "/"), NlaArtifact.primary)
        XCTAssertEqual(NlaArtifact.migratedBase(NlaArtifact.mirror), NlaArtifact.mirror)
        XCTAssertEqual(NlaArtifact.migratedBase("https://example.com/models"), "https://example.com/models")
        XCTAssertEqual(try NlaArtifact.model.url(base: "https://example.com/{file}").lastPathComponent, "nla-t-v1.pte")
        XCTAssertThrowsError(try NlaArtifact.model.url(base: "file:///tmp"))
    }

    func testSizeAndHashFailurePreserveInstalledFile() throws {
        let storage = NlaStorage(root: directory)
        let spec = NlaArtifact(file: "test", size: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appendingPathComponent("test.tmp")
        try Data("abc".utf8).write(to: temp)
        try storage.install(temp, spec: spec)
        for invalid in ["ab", "abd"] {
            try Data(invalid.utf8).write(to: temp)
            XCTAssertThrowsError(try storage.install(temp, spec: spec))
            XCTAssertEqual(try Data(contentsOf: storage.file(spec)), Data("abc".utf8))
        }
        XCTAssertEqual(storage.usage().models, 3)
        XCTAssertThrowsError(try storage.verify())
    }

    func testRejectManifestPreviewPartialAndOversizedDownload() throws {
        func check(_ status: Int, _ headers: [String: String], size: Int64 = 100) throws {
            let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://example.com")!,
                statusCode: status, httpVersion: nil, headerFields: headers))
            try NlaDownload.validate(response, size: size, limit: 100)
        }
        XCTAssertNoThrow(try check(206, ["Content-Range": "bytes 0-99/100"]))
        XCTAssertThrowsError(try check(206, ["Content-Range": "bytes 0-99/200"]))
        XCTAssertThrowsError(try check(200, ["Content-Type": "application/dash+xml"]))
        XCTAssertThrowsError(try check(200, ["Content-Type": "application/vnd.apple.mpegurl"]))
        XCTAssertThrowsError(try check(200, [:], size: 101))
        XCTAssertThrowsError(try check(403, [:]))
    }

    func testFingerprintAndSongKey() throws {
        let storage = NlaStorage(root: directory)
        XCTAssertEqual(storage.cacheFile(" song ").lastPathComponent,
                       "63f75c890b05405e6e1f047072642b40949dab5912aa9c0ae6f2e654dff943dd.json")
        XCTAssertNotEqual(storage.cacheFile("bilibili:BV1:p1"), storage.cacheFile("bilibili:BV1:p2"))
        let original = try source()
        XCTAssertEqual(original.fingerprint, "22e7250abbd9e5df524f226248c70070534a12ddb2e907665d1f6cea240179cb")
        let rows = [
            LyricLine(id: 0, time: 1.230, text: " 你好 ", words: []),
            LyricLine(id: 1, time: 1.9, text: " ", words: []),
            LyricLine(id: 2, time: 2, text: "Hello", words: [])
        ]
        XCTAssertNotEqual(try NlaSource(key: "song", lyrics: rows).fingerprint, original.fingerprint)
    }

    func testRealignTimedLyricsPreservesOriginal() throws {
        let lines = try source().overlay(yrc)
        let timed = try NlaSource(key: "song", lyrics: lines)
        XCTAssertTrue(timed.hadOriginalWordTiming)
        let changed = try timed.overlay(yrc.replacingOccurrences(of: "1300", with: "1320"))
        XCTAssertEqual(changed[0].words[0].time, 1.32, accuracy: 0.001)
        XCTAssertEqual(timed.original[0].words[0].time, 1.3, accuracy: 0.001)
        XCTAssertEqual(changed[0].translation, "Hi")
        XCTAssertEqual(changed[0].romanization, "ni hao")
        XCTAssertThrowsError(try NlaSource(key: " ", lyrics: lines))
        XCTAssertThrowsError(try NlaSource(key: "song", lyrics: []))
    }

    func testOverlayPreservesCCTranslationAndUntimedLine() throws {
        let source = try source()
        let result = try source.overlay(yrc)
        XCTAssertEqual(result[0].time, 1.239)
        XCTAssertEqual(result[0].id, 3)
        XCTAssertEqual(result[0].endTime, 1.9)
        XCTAssertEqual(result[0].translation, "Hi")
        XCTAssertEqual(result[0].romanization, "ni hao")
        XCTAssertEqual(result[0].isSubtitle, true)
        XCTAssertEqual(result[0].words.map(\.text), ["你", "好"])
        XCTAssertEqual(result[1], source.original[1])
    }

    func testBadYRCDoesNotReplaceCache() throws {
        let source = try source()
        let store = NlaStorage(root: directory)
        let saved = try store.save(yrc, source: source)
        for invalid in ["", "[1230,670]你好\n[2000,5000]Hello", yrc.replacingOccurrences(of: "你", with: "他"),
                        yrc.replacingOccurrences(of: "1400", with: "2900")] {
            XCTAssertThrowsError(try store.save(invalid, source: source))
            XCTAssertEqual(store.cached(source), saved)
        }
    }

    func testCacheIsolationUndoAndClear() throws {
        let base = try source()
        let other = try source("other")
        let store = NlaStorage(root: directory)
        _ = try store.save(yrc, source: base)
        XCTAssertGreaterThan(store.usage().cache, 0)
        XCTAssertNil(store.cached(other))
        let changed = try NlaSource(key: "song", lyrics: [LyricLine(id: 3, time: 1.24, text: "你好", words: [])])
        XCTAssertNil(store.cached(changed))
        _ = try store.save(yrc, source: other)
        try store.remove(key: base.key)
        XCTAssertNil(store.cached(base))
        XCTAssertNotNil(store.cached(other))
        try store.remove()
        XCTAssertEqual(store.usage().total, 0)
    }

    func testMultilineCCRestoresOriginalWhitespaceAndEmoji() throws {
        let text = " 你😀\n好 "
        let line = LyricLine(id: 0, time: 1, text: text, words: [], endTime: 3, isSubtitle: true)
        let source = try NlaSource(key: "cc", lyrics: [line])
        XCTAssertEqual(source.lines[0].text, "你😀 好")
        let overlay = try source.overlay("[1000,2000](1100,40,0)你😀 (1200,60,0)好")
        XCTAssertEqual(overlay[0].words.map(\.text), [" 你😀\n", "好 "])
        XCTAssertEqual(overlay[0].words.map(\.text).joined(), text)
    }

    func testCacheRequiresMatchingModelAndFingerprint() throws {
        let store = NlaStorage(root: directory)
        let source = try source()
        let file = store.cacheFile(source.key)
        _ = try store.save(yrc, source: source)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        var record = try XCTUnwrap(json as? [String: Any])
        record["modelId"] = "old"
        try JSONSerialization.data(withJSONObject: record).write(to: file)
        XCTAssertNil(store.cached(source))
        record["modelId"] = NlaArtifact.modelID
        record["sourceLyricsHash"] = nil
        try JSONSerialization.data(withJSONObject: record).write(to: file)
        XCTAssertNil(store.cached(source))
    }

    func testCancelledTaskCannotCommitOrRunMel() throws {
        let store = NlaStorage(root: directory)
        let source = try source()
        let result = yrc
        let done = expectation(description: "cancelled")
        Task.detached {
            defer { done.fulfill() }
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try store.save(result, source: source)
                XCTFail("取消后不应写入缓存")
            } catch { XCTAssertTrue(error is CancellationError) }
            do {
                _ = try NlaMelFrontend().compute([Float](repeating: 0, count: 400))
                XCTFail("取消后不应计算 Mel")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
        wait(for: [done], timeout: 5)
        XCTAssertNil(store.cached(source))
    }
}
