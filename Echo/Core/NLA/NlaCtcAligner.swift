import Foundation

struct NlaLine {
    let text: String
    let start: Int
    let end: Int
}

enum NlaCTC {
    static func logSoftmax(_ values: inout [Float]) throws {
        let width = NlaSpec.symbols
        guard values.count % width == 0 else { throw NlaError("模型输出长度错误") }
        for i in stride(from: 0, to: values.count, by: width) {
            if i % (width * 256) == 0 { try Task.checkCancellation() }
            let row = i..<(i + width)
            let peak = Double(values[row].max()!)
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
}
