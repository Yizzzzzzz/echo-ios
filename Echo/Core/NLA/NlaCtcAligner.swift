import Foundation

struct NlaLine: Sendable {
    let text: String
    let start: Int
    let end: Int
}

/// 自动全局歌词偏移估计的参数与门控阈值。
/// 注意：以下阈值均未经真实样本校准，保守取值（宁漏勿误）。
enum NlaAutoOffsetConfig {
    /// 触发自动探测所需全曲最少有效歌词行数。
    static let minTotalValidLines = 6
    /// 允许自动探测的音频时长区间（秒）：30s–20min。
    static let minAudioDurationSeconds: Double = 30
    static let maxAudioDurationSeconds: Double = 1_200
    /// 末行起点允许超出音频时长的最大容差（秒）。
    static let maxLastLineExceedSeconds: Double = 15

    /// 参与锚定探测的有效歌词句数范围（取前 5–8 句可发音有效行，不足 5 句放弃）。
    static let minAnchorLines = 5
    static let maxAnchorLines = 8
    /// 每句锚定行所需最少音素数，过滤纯标点或单音素语气词。
    static let minAnchorPhonemes = 2

    /// 每句双向搜索半径（毫秒）：±15s。
    static let searchRadiusMS = 15_000
    /// 锚点包围窗口总长上限（毫秒）：前几句稀疏分布时放弃自动探测，避免退化为整曲解码推理。
    static let maxAnchorWindowMS = 180_000
    /// 单行搜索区间内对行长的上限（毫秒），防止间奏拉长行尾导致窗口过宽。
    static let maxLineSpanMS = 12_000
    /// 原位基线窗口的容差半径（毫秒）与单行跨度上限（毫秒）。
    /// 取 500ms（小于 minOffsetSeconds 的一半），确保 ≥1.5s 的真实偏移不会落入原位基线窗口。
    /// 未经真实样本校准，保守取值。
    static let baselineMarginMS = 500
    static let maxBaselineSpanMS = 10_000

    /// 全局偏移应用范围（秒）：|Δt| ∈ [1.5, 15.0]。
    /// 未经真实样本校准，保守取值。
    static let minOffsetSeconds: Double = 1.5
    static let maxOffsetSeconds: Double = 15.0

    /// 行间一致判定的最大偏差（秒）：|Δi - Δt| ≤ 0.5s。
    /// 未经真实样本校准，保守取值。
    static let consensusToleranceSeconds: Double = 0.5
    /// 行间一致率最低阈值：≥ 65%。
    /// 未经真实样本校准，保守取值。
    static let minConsensusRatio: Double = 0.65
    /// 同一句内相邻音素允许的最大间隔（毫秒）与主簇最小音素占比，防止首尾单音素跨行误吸或随机散落。
    /// 未经真实样本校准，保守取值。
    static let maxIntraLinePhonemeGapMS = 2_500
    static let minCohesiveClusterRatio: Double = 0.60

    /// 搜索路径相对原位基线的平均音素 logProb 增益下限。
    /// 未经真实样本校准，保守取值。
    static let minLogProbGain: Double = 0.5
    /// 搜索路径本身的平均音素 logProb 下限，过滤全噪声或无有效音素峰的退化路径。
    /// 未经真实样本校准，保守取值。
    static let minMeanLogProb: Double = -2.5

    /// 撤销提示条自动消失时间（秒）。
    static let undoNoticeDurationSeconds: Double = 5.5
}

struct NlaGlobalOffsetEstimate: Equatable, Sendable {
    /// 估计的全局偏移（秒）。
    /// 符号约定：Δi = 实际起点 - 原行起点；正值表示歌声晚于原歌词时间戳，歌词需延后显示（正 lyricOffset）。
    let offsetSeconds: Double
    /// 参与探测的有效锚定句数。
    let anchorCount: Int
    /// 与中位数 Δt 偏差 ≤ 0.5s 的一致句数。
    let consensusCount: Int
    /// 行间一致率（consensusCount / anchorCount）。
    let consensusRatio: Double
    /// 一致句在搜索窗口上的平均音素 logProb。
    let meanSearchLogProb: Double
    /// 一致句在原位基线窗口上的平均音素 logProb。
    let meanBaselineLogProb: Double

    var logProbGain: Double { meanSearchLogProb - meanBaselineLogProb }
}

enum NlaCTC {
    static func logSoftmax(_ values: inout [Float]) throws {
        let width = NlaSpec.symbols
        guard values.count % width == 0 else { throw NlaError("模型输出长度错误") }
        for i in stride(from: 0, to: values.count, by: width) {
            if i % (width * 256) == 0 { try Task.checkCancellation() }
            let row = i..<(i + width)
            guard let maxVal = values[row].max() else { continue }
            let peak = Double(maxVal)
            var sum = 0.0
            for j in row { sum += exp(Double(values[j]) - peak) }
            let norm = log(sum)
            guard norm.isFinite else { throw NlaError("模型输出含无效数值") }
            for j in row { values[j] = Float(Double(values[j]) - peak - norm) }
        }
    }

    /// Viterbi 回溯只保存每步退 0、1 或 2 个状态。重复音素之间必须经过 blank。
    static func path(_ logProbs: [Float], frames: Range<Int>, target: [Int]) throws -> [Range<Int>]? {
        let width = NlaSpec.symbols
        let n = target.count
        guard n > 0, n <= frames.count, frames.lowerBound >= 0, frames.upperBound <= logProbs.count / width,
              target.allSatisfy({ (1..<width).contains($0) }) else { return nil }
        let states = 2 * n + 1
        // 异常超长单行不能耗尽内存。
        guard states <= 16_777_216 / frames.count else { return nil }
        var labels = [Int](repeating: 0, count: states)
        for i in target.indices { labels[2 * i + 1] = target[i] }
        var back = [UInt8](repeating: 0, count: frames.count * states)
        var prev = [Float](repeating: -.infinity, count: states)
        var next = prev
        let origin = frames.lowerBound * width
        prev[0] = logProbs[origin]
        prev[1] = logProbs[origin + labels[1]]
        for t in 1..<frames.count {
            if t % 128 == 0 { try Task.checkCancellation() }
            for s in labels.indices {
                var from = s
                if s > 0 && prev[s - 1] > prev[from] { from = s - 1 }
                if s >= 2 && labels[s] != 0 && labels[s] != labels[s - 2] && prev[s - 2] > prev[from] {
                    from = s - 2
                }
                next[s] = prev[from] + logProbs[origin + t * width + labels[s]]
                back[t * states + s] = UInt8(s - from)
            }
            swap(&prev, &next)
        }
        var state = states - 1
        if prev[state - 1] > prev[state] { state -= 1 }
        guard prev[state].isFinite else { return nil }
        var spans = [Range<Int>](repeating: 0..<0, count: n)
        for t in (0..<frames.count).reversed() {
            if state % 2 == 1 {
                let p = state / 2
                let frame = frames.lowerBound + t
                spans[p] = frame..<max(frame + 1, spans[p].upperBound)
            }
            state -= Int(back[t * states + state])
        }
        return spans
    }

    static func window(_ lines: [NlaLine], index: Int, count: Int) -> Range<Int> {
        let step = NlaSpec.frameMS
        let line = lines[index]
        let left = index > 0 ? (lines[index - 1].end + line.start) / 2 : 0
        let right = index + 1 < lines.count ? (line.end + lines[index + 1].start) / 2 : count * step
        let low = min(count * step, max(left, line.start - 1500))
        let high = min(right, line.end + 1500, count * step)
        let first = (low + step - 1) / step
        return first..<max(first, high / step)
    }

    static func yrc(logits: inout [Float], lines: [NlaLine], table: NlaPronunciation) throws -> String {
        try logSoftmax(&logits)
        var rows = [String]()
        var aligned = false
        for (i, line) in lines.enumerated() {
            try Task.checkCancellation()
            let tokens = table.pronounce(line.text)
            let frames = window(lines, index: i, count: logits.count / NlaSpec.symbols)
            let header = "[\(line.start),\(line.end - line.start)]"
            guard let spans = try path(logits, frames: frames, target: tokens.flatMap(\.ids)) else {
                rows.append(header + line.text)
                continue
            }
            var body = "", prefix = ""
            var p = 0
            for token in tokens {
                let limit = p + token.ids.count
                if limit > p {
                    let start = max(line.start, spans[p].lowerBound * NlaSpec.frameMS)
                    let end = min(line.end, spans[limit - 1].upperBound * NlaSpec.frameMS)
                    if end > start {
                        body += "(\(start),\(end - start),0)" + prefix
                        prefix = ""
                        aligned = true
                    }
                }
                if body.isEmpty { prefix += token.text } else { body += token.text }
                p = limit
            }
            rows.append(header + (body.isEmpty ? line.text : body))
        }
        guard aligned else { throw NlaError("全部歌词行对齐失败（无有效 CTC 路径）") }
        return rows.joined(separator: "\n")
    }

    /// 校验歌词与音频时长是否满足自动全局偏移探测的先验门控：
    /// 有效歌词 ≥ 6 行、音频时长 30s–20min、末行起点不超音频时长 + 15s。
    static func isEligibleForAutoOffset(lines: [NlaLine], audioDurationSeconds: Double) -> Bool {
        guard audioDurationSeconds.isFinite,
              audioDurationSeconds >= NlaAutoOffsetConfig.minAudioDurationSeconds,
              audioDurationSeconds <= NlaAutoOffsetConfig.maxAudioDurationSeconds else {
            return false
        }
        let validLines = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard validLines.count >= NlaAutoOffsetConfig.minTotalValidLines,
              let lastLine = validLines.last else {
            return false
        }
        let maxAllowedStartMS = Int(((audioDurationSeconds + NlaAutoOffsetConfig.maxLastLineExceedSeconds) * 1000).rounded())
        return lastLine.start <= maxAllowedStartMS
    }

    /// 选取前 5–8 句可发音有效锚定歌词（每句至少 2 个音素）。
    private static func selectAnchorLines(lines: [NlaLine], table: NlaPronunciation) -> [(line: NlaLine, target: [Int])] {
        var anchors = [(line: NlaLine, target: [Int])]()
        anchors.reserveCapacity(NlaAutoOffsetConfig.maxAnchorLines)
        for line in lines {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let target = table.pronounce(trimmed).flatMap(\.ids)
            guard target.count >= NlaAutoOffsetConfig.minAnchorPhonemes else { continue }
            anchors.append((line, target))
            if anchors.count == NlaAutoOffsetConfig.maxAnchorLines { break }
        }
        return anchors
    }

    /// 计算前 5–8 句锚定歌词 ±15s 搜索窗口覆盖的局部音频区间（毫秒，钳制到 [0, audioDuration]）。
    static func anchorAudioRangeMS(
        lines: [NlaLine],
        table: NlaPronunciation,
        audioDurationSeconds: Double
    ) -> Range<Int>? {
        guard audioDurationSeconds.isFinite, audioDurationSeconds > 0 else { return nil }
        let anchors = selectAnchorLines(lines: lines, table: table)
        guard anchors.count >= NlaAutoOffsetConfig.minAnchorLines else { return nil }
        let audioEndMS = Int((audioDurationSeconds * 1000).rounded(.down))
        guard audioEndMS > 0 else { return nil }

        var minStart = audioEndMS
        var maxEnd = 0
        for (line, _) in anchors {
            let effectiveEnd = max(line.start, min(line.end, line.start + NlaAutoOffsetConfig.maxLineSpanMS))
            let low = max(0, line.start - NlaAutoOffsetConfig.searchRadiusMS)
            let high = min(audioEndMS, effectiveEnd + NlaAutoOffsetConfig.searchRadiusMS)
            minStart = min(minStart, low)
            maxEnd = max(maxEnd, high)
        }
        let alignedStart = (minStart / NlaSpec.frameMS) * NlaSpec.frameMS
        guard maxEnd > alignedStart,
              maxEnd - alignedStart <= NlaAutoOffsetConfig.maxAnchorWindowMS else { return nil }
        return alignedStart..<maxEnd
    }

    /// 估计整曲全局歌词偏移（纯逻辑可单测）。
    ///
    /// 符号约定：对每句锚定歌词，Δi = 实际音素起点 - 原行起点（单位秒）；
    /// 正值表示实际音频晚于原歌词时间戳，歌词需延后显示（对应 `LyricTimeline` / `lyricOffset` 正值）。
    ///
    /// - Parameters:
    ///   - logProbs: 帧主序 log-概率矩阵（长度须为 frameCount * NlaSpec.symbols）。
    ///   - lines: 规范化歌词行（毫秒时间戳，整曲时间轴）。
    ///   - table: 发音词典。
    ///   - originMS: `logProbs` 第 0 帧在整曲时间轴上的起点（毫秒），用于局部解码推理换算回整曲时间。
    ///   - audioDurationSeconds: 整曲音频时长（秒）；缺省时按 `originMS + frameCount * frameMS` 推算。
    /// - Returns: 通过全部门控的偏移估计；任一门控不达标返回 nil。
    static func estimateGlobalOffset(
        logProbs: [Float],
        lines: [NlaLine],
        table: NlaPronunciation,
        originMS: Int = 0,
        audioDurationSeconds: Double? = nil
    ) throws -> NlaGlobalOffsetEstimate? {
        let width = NlaSpec.symbols
        guard width > 0, logProbs.count % width == 0 else { return nil }
        let frameCount = logProbs.count / width
        guard frameCount > 0, originMS >= 0 else { return nil }

        let anchors = selectAnchorLines(lines: lines, table: table)
        guard anchors.count >= NlaAutoOffsetConfig.minAnchorLines else { return nil }

        let logProbsEndMS = originMS + frameCount * NlaSpec.frameMS
        let effectiveAudioEndMS: Int
        if let audioDurationSeconds, audioDurationSeconds.isFinite, audioDurationSeconds > 0 {
            effectiveAudioEndMS = min(logProbsEndMS, Int((audioDurationSeconds * 1000).rounded(.down)))
        } else {
            effectiveAudioEndMS = logProbsEndMS
        }
        guard effectiveAudioEndMS > originMS else { return nil }

        func localFrames(startMS: Int, endMS: Int) -> Range<Int> {
            let clampedLow = max(originMS, startMS)
            let clampedHigh = min(effectiveAudioEndMS, endMS)
            guard clampedHigh > clampedLow else { return 0..<0 }
            let first = max(0, (clampedLow - originMS) / NlaSpec.frameMS)
            let last = min(frameCount, (clampedHigh - originMS + NlaSpec.frameMS - 1) / NlaSpec.frameMS)
            return first..<max(first, last)
        }

        struct AnchorMeasurement {
            let deltaSeconds: Double
            let searchScore: Double
            let baselineScore: Double
        }

        var measurements = [AnchorMeasurement]()
        measurements.reserveCapacity(anchors.count)

        for (line, target) in anchors {
            try Task.checkCancellation()
            let effectiveEnd = max(line.start, min(line.end, line.start + NlaAutoOffsetConfig.maxLineSpanMS))
            let searchFrames = localFrames(
                startMS: max(0, line.start - NlaAutoOffsetConfig.searchRadiusMS),
                endMS: effectiveEnd + NlaAutoOffsetConfig.searchRadiusMS
            )
            guard let searchSpans = try path(logProbs, frames: searchFrames, target: target),
                  let cluster = dominantCohesiveCluster(in: searchSpans) else {
                continue
            }

            let actualStartMS = originMS + searchSpans[cluster.lowerBound].lowerBound * NlaSpec.frameMS
            let actualEndMS = originMS + searchSpans[cluster.upperBound - 1].upperBound * NlaSpec.frameMS
            // 正值表示实际歌声晚于原行时间，歌词需延后显示。
            let deltaSeconds = Double(actualStartMS - line.start) / 1000.0
            let searchScore = phonemeMeanLogProb(logProbs, spans: searchSpans, target: target)
            guard searchScore.isFinite else { continue }

            let spanMS = max(
                target.count * NlaSpec.frameMS,
                min(max(0, actualEndMS - actualStartMS), NlaAutoOffsetConfig.maxBaselineSpanMS)
            )
            let baselineFrames = localFrames(
                startMS: max(0, line.start - NlaAutoOffsetConfig.baselineMarginMS),
                endMS: line.start + spanMS + NlaAutoOffsetConfig.baselineMarginMS
            )
            guard let baselineSpans = try path(logProbs, frames: baselineFrames, target: target) else {
                continue
            }
            let baselineScore = phonemeMeanLogProb(logProbs, spans: baselineSpans, target: target)
            guard baselineScore.isFinite else { continue }

            measurements.append(AnchorMeasurement(
                deltaSeconds: deltaSeconds,
                searchScore: searchScore,
                baselineScore: baselineScore
            ))
        }

        guard !measurements.isEmpty else { return nil }
        let sortedDeltas = measurements.map(\.deltaSeconds).sorted()
        let mid = sortedDeltas.count / 2
        let medianOffset = sortedDeltas.count % 2 == 1
            ? sortedDeltas[mid]
            : (sortedDeltas[mid - 1] + sortedDeltas[mid]) / 2.0

        guard abs(medianOffset) >= NlaAutoOffsetConfig.minOffsetSeconds,
              abs(medianOffset) <= NlaAutoOffsetConfig.maxOffsetSeconds else {
            return nil
        }

        let consensus = measurements.filter {
            abs($0.deltaSeconds - medianOffset) <= NlaAutoOffsetConfig.consensusToleranceSeconds
        }
        let consensusRatio = Double(consensus.count) / Double(anchors.count)
        guard !consensus.isEmpty, consensusRatio >= NlaAutoOffsetConfig.minConsensusRatio else {
            return nil
        }

        let meanSearch = consensus.reduce(0.0) { $0 + $1.searchScore } / Double(consensus.count)
        let meanBaseline = consensus.reduce(0.0) { $0 + $1.baselineScore } / Double(consensus.count)
        let gain = meanSearch - meanBaseline
        guard meanSearch.isFinite, meanBaseline.isFinite,
              meanSearch >= NlaAutoOffsetConfig.minMeanLogProb,
              gain >= NlaAutoOffsetConfig.minLogProbGain else {
            return nil
        }

        return NlaGlobalOffsetEstimate(
            offsetSeconds: medianOffset,
            anchorCount: anchors.count,
            consensusCount: consensus.count,
            consensusRatio: consensusRatio,
            meanSearchLogProb: meanSearch,
            meanBaselineLogProb: meanBaseline
        )
    }

    /// 按目标音素等权计算路径平均 logProb（先对每个音素覆盖帧取均值，再对所有音素取均值），
    /// 避免受搜索窗口长度稀释，也避免单个长音素掩盖未匹配音素。
    private static func phonemeMeanLogProb(_ logProbs: [Float], spans: [Range<Int>], target: [Int]) -> Double {
        let width = NlaSpec.symbols
        guard !spans.isEmpty, spans.count == target.count else { return -.infinity }
        var sum = 0.0
        for (p, span) in spans.enumerated() {
            guard !span.isEmpty else { return -.infinity }
            let symbol = target[p]
            var spanSum = 0.0
            for frame in span {
                spanSum += Double(logProbs[frame * width + symbol])
            }
            sum += spanSum / Double(span.count)
        }
        return sum / Double(target.count)
    }

    /// 按相邻音素间隔切分簇并返回主簇索引区间；若主簇音素占比不足则视为散落退化路径。
    private static func dominantCohesiveCluster(in spans: [Range<Int>]) -> Range<Int>? {
        guard !spans.isEmpty else { return nil }
        let maxGapFrames = NlaAutoOffsetConfig.maxIntraLinePhonemeGapMS / NlaSpec.frameMS
        var best = 0..<1
        var clusterStart = 0
        for i in 1..<spans.count {
            let gap = spans[i].lowerBound - spans[i - 1].upperBound
            if gap > maxGapFrames {
                if i - clusterStart > best.count { best = clusterStart..<i }
                clusterStart = i
            }
        }
        if spans.count - clusterStart > best.count {
            best = clusterStart..<spans.count
        }
        guard Double(best.count) / Double(spans.count) >= NlaAutoOffsetConfig.minCohesiveClusterRatio else {
            return nil
        }
        return best
    }
}
