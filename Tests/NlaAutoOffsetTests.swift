import Foundation
import XCTest
@testable import Echo

final class NlaAutoOffsetTests: XCTestCase {
    // 复用微型 NPR1 发音词典（与 NlaTests 一致），无需真实模型资源即可单测纯逻辑。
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

    private func sampleLines(startOffsetMS: Int = 10_000, stepMS: Int = 5_000) -> [NlaLine] {
        // 全部使用微型 NPR1 词典内可完整发声的多音素词条（含中/英/日假名，避免无假名汉字走中文缺字分支）。
        let texts = ["你好", "Hello", "love", "ねこ", "愛しい", "好你"]
        return texts.enumerated().map { idx, text in
            let start = startOffsetMS + idx * stepMS
            return NlaLine(text: text, start: start, end: start + stepMS)
        }
    }

    /// 构造整段帧序列的 logProbs：每句歌词在 `line.start + shiftsMS[i]` 处注入真实音素峰（重复音素间自动插 blank）。
    private func synthesizeLogProbs(
        lines: [NlaLine],
        shiftsMS: [Int],
        table: NlaPronunciation,
        originMS: Int = 0,
        durationMS: Int = 60_000
    ) throws -> [Float] {
        let frameCount = (durationMS - originMS) / NlaSpec.frameMS
        var labels = [Int](repeating: 0, count: frameCount)
        for (idx, line) in lines.enumerated() {
            let target = table.pronounce(line.text).flatMap(\.ids)
            let startMS = line.start + shiftsMS[idx]
            var cursor = (startMS - originMS) / NlaSpec.frameMS
            var previous: Int?
            for phone in target {
                if previous == phone { cursor += 1 }
                if cursor >= 0 && cursor < frameCount {
                    labels[cursor] = phone
                }
                cursor += 1
                previous = phone
            }
        }
        var logits = [Float]()
        logits.reserveCapacity(frameCount * NlaSpec.symbols)
        for label in labels {
            for symbol in 0..<NlaSpec.symbols {
                logits.append(symbol == label ? -0.1 : -20.0)
            }
        }
        try NlaCTC.logSoftmax(&logits)
        return logits
    }

    func testPositiveOffsetDetectedWithCorrectSign() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = sampleLines(startOffsetMS: 10_000, stepMS: 5_000)
        for expected in [3.0, 4.5] {
            let shiftMS = Int((expected * 1000).rounded())
            let logProbs = try synthesizeLogProbs(
                lines: lines,
                shiftsMS: Array(repeating: shiftMS, count: lines.count),
                table: table,
                durationMS: 60_000
            )
            let estimate = try XCTUnwrap(NlaCTC.estimateGlobalOffset(
                logProbs: logProbs,
                lines: lines,
                table: table,
                audioDurationSeconds: 60
            ))
            XCTAssertEqual(estimate.offsetSeconds, expected, accuracy: 0.1)
            XCTAssertGreaterThan(estimate.offsetSeconds, 0)
            XCTAssertEqual(estimate.consensusCount, lines.count)
            XCTAssertGreaterThanOrEqual(estimate.logProbGain, NlaAutoOffsetConfig.minLogProbGain)
        }
    }

    func testNegativeOffsetDetectedWithCorrectSign() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = sampleLines(startOffsetMS: 10_000, stepMS: 5_000)
        for expected in [-3.0, -4.5] {
            let shiftMS = Int((expected * 1000).rounded())
            let logProbs = try synthesizeLogProbs(
                lines: lines,
                shiftsMS: Array(repeating: shiftMS, count: lines.count),
                table: table,
                durationMS: 60_000
            )
            let estimate = try XCTUnwrap(NlaCTC.estimateGlobalOffset(
                logProbs: logProbs,
                lines: lines,
                table: table,
                audioDurationSeconds: 60
            ))
            XCTAssertEqual(estimate.offsetSeconds, expected, accuracy: 0.1)
            XCTAssertLessThan(estimate.offsetSeconds, 0)
            XCTAssertEqual(estimate.consensusCount, lines.count)
        }
    }

    func testLocalSegmentOriginMapsBackToFullSongOffset() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = sampleLines(startOffsetMS: 30_000, stepMS: 5_000)
        let range = try XCTUnwrap(NlaCTC.anchorAudioRangeMS(
            lines: lines,
            table: table,
            audioDurationSeconds: 180
        ))
        XCTAssertEqual(range.lowerBound, 15_000)
        XCTAssertGreaterThan(range.upperBound, 60_000)

        let logProbs = try synthesizeLogProbs(
            lines: lines,
            shiftsMS: Array(repeating: 3_000, count: lines.count),
            table: table,
            originMS: range.lowerBound,
            durationMS: range.upperBound
        )
        let estimate = try XCTUnwrap(NlaCTC.estimateGlobalOffset(
            logProbs: logProbs,
            lines: lines,
            table: table,
            originMS: range.lowerBound,
            audioDurationSeconds: 180
        ))
        XCTAssertEqual(estimate.offsetSeconds, 3.0, accuracy: 0.1)
    }

    func testSparseAnchorWindowExceedingCapRejected() throws {
        let table = try NlaPronunciation(dictionary())
        // 前几句间隔 60 秒，包围窗口远超上限，应放弃自动探测而非整曲解码。
        let lines = sampleLines(startOffsetMS: 10_000, stepMS: 60_000)
        XCTAssertNil(NlaCTC.anchorAudioRangeMS(
            lines: lines,
            table: table,
            audioDurationSeconds: 900
        ))
    }

    func testNoiseAndBlankOnlyLogProbsRejected() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = sampleLines(startOffsetMS: 10_000, stepMS: 5_000)
        let frameCount = 60_000 / NlaSpec.frameMS

        // 1. 均匀无峰噪声：所有符号等概率。
        let uniformValue = Float(-log(Double(NlaSpec.symbols)))
        let uniform = [Float](repeating: uniformValue, count: frameCount * NlaSpec.symbols)
        XCTAssertNil(try NlaCTC.estimateGlobalOffset(logProbs: uniform, lines: lines, table: table))

        // 2. 纯 blank（无任何目标音素峰）。
        var blankOnly = [Float]()
        blankOnly.reserveCapacity(frameCount * NlaSpec.symbols)
        for _ in 0..<frameCount {
            for s in 0..<NlaSpec.symbols {
                blankOnly.append(s == 0 ? -0.1 : -20.0)
            }
        }
        try NlaCTC.logSoftmax(&blankOnly)
        XCTAssertNil(try NlaCTC.estimateGlobalOffset(logProbs: blankOnly, lines: lines, table: table))
    }

    func testInsufficientConsensusRejected() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = sampleLines(startOffsetMS: 10_000, stepMS: 5_000)
        // 中位数为 +3.0s（满足 |Δt| ∈ [1.5, 15]），但仅 3/6 = 50% 落在 ±0.5s 一致区间内（< 65%）。
        let lowConsensusShifts = [1_500, 3_000, 3_000, 3_000, 6_000, 8_000]
        let lowConsensusLogProbs = try synthesizeLogProbs(
            lines: lines,
            shiftsMS: lowConsensusShifts,
            table: table,
            durationMS: 60_000
        )
        XCTAssertNil(try NlaCTC.estimateGlobalOffset(logProbs: lowConsensusLogProbs, lines: lines, table: table))

        // 6 句完全分散，无共同偏移。
        let scatteredShifts = [-6_000, -3_000, 2_000, 4_500, 7_000, 10_000]
        let scatteredLogProbs = try synthesizeLogProbs(lines: lines, shiftsMS: scatteredShifts, table: table, durationMS: 60_000)
        XCTAssertNil(try NlaCTC.estimateGlobalOffset(logProbs: scatteredLogProbs, lines: lines, table: table))
    }

    func testSmallOffsetBelowThresholdRejected() throws {
        let table = try NlaPronunciation(dictionary())
        let lines = sampleLines(startOffsetMS: 10_000, stepMS: 5_000)
        for smallMS in [0, 800, -1_200] {
            let logProbs = try synthesizeLogProbs(
                lines: lines,
                shiftsMS: Array(repeating: smallMS, count: lines.count),
                table: table,
                durationMS: 60_000
            )
            XCTAssertNil(try NlaCTC.estimateGlobalOffset(logProbs: logProbs, lines: lines, table: table))
        }
    }

    func testTooFewLinesAndEligibilityGates() throws {
        let table = try NlaPronunciation(dictionary())
        let fourLines = Array(sampleLines().prefix(4))
        let logProbs = try synthesizeLogProbs(
            lines: fourLines,
            shiftsMS: Array(repeating: 3_000, count: fourLines.count),
            table: table,
            durationMS: 60_000
        )
        XCTAssertNil(try NlaCTC.estimateGlobalOffset(logProbs: logProbs, lines: fourLines, table: table))
        XCTAssertFalse(NlaCTC.isEligibleForAutoOffset(lines: fourLines, audioDurationSeconds: 120))

        let sixLines = sampleLines(startOffsetMS: 10_000, stepMS: 5_000)
        XCTAssertFalse(NlaCTC.isEligibleForAutoOffset(lines: sixLines, audioDurationSeconds: 29))
        XCTAssertFalse(NlaCTC.isEligibleForAutoOffset(lines: sixLines, audioDurationSeconds: 1_201))
        XCTAssertTrue(NlaCTC.isEligibleForAutoOffset(lines: sixLines, audioDurationSeconds: 180))

        // 末行起点 35s，音频 20s（超出 15s）和 19s（超出 16s）的边界测试（同时满足 ≥30s 时长要求）。
        let lateLines = sampleLines(startOffsetMS: 21_000, stepMS: 5_000) // 末行起点 46s
        XCTAssertTrue(NlaCTC.isEligibleForAutoOffset(lines: lateLines, audioDurationSeconds: 31))
        XCTAssertFalse(NlaCTC.isEligibleForAutoOffset(lines: lateLines, audioDurationSeconds: 30))
    }

    func testSuppressionStorePersistenceAndIsolation() throws {
        let suiteName = "com.kangkang.echo.tests.nla.suppression.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = NlaAutoOffsetSuppressionStore(defaults: defaults)
        XCTAssertFalse(store.contains("netease:1001"))

        store.suppress("netease:1001")
        XCTAssertTrue(store.contains("netease:1001"))
        XCTAssertFalse(store.contains("netease:1002"))

        // 重新构造实例验证持久化读写与空白归一化。
        let reloaded = NlaAutoOffsetSuppressionStore(defaults: defaults)
        XCTAssertTrue(reloaded.contains(" netease:1001 "))
        reloaded.suppress(" netease:1001 ")
        XCTAssertEqual(reloaded.allIDs(), ["netease:1001"])

        reloaded.remove("netease:1001")
        XCTAssertFalse(reloaded.contains("netease:1001"))
    }
}
