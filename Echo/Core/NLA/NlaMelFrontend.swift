import Foundation

struct NlaError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum NlaSpec {
    static let rate = 16_000
    static let chunk = rate * 20
    static let stride = rate * 16
    static let symbols = 127
    static let frameMS = 20
    static let maxSamples = rate * 1_200

    static func validate(samples: Int, expectedSeconds: Double?) throws {
        guard samples >= rate else { throw NlaError("解码出的音频过短，无法对齐") }
        guard samples <= maxSamples else { throw NlaError("音频时长超过 20 分钟上限") }
        if let expectedSeconds, expectedSeconds > 0 {
            let difference = abs(Double(samples) / Double(rate) - expectedSeconds)
            if difference > 10 && difference > expectedSeconds / 6 {
                throw NlaError("本地音频与歌曲时长差距过大，可能是试听片段")
            }
        }
    }

    static func chunks(samples: Int) -> [Range<Int>] {
        var start = 0
        var result = [Range<Int>]()
        while start < samples {
            let end = min(samples, start + chunk)
            result.append(start..<end)
            if end == samples { break }
            start += stride
        }
        return result
    }

    // 只拼中心帧，不对重叠区的 CTC 峰做平均。
    static func frames(_ range: Range<Int>, total: Int) -> Range<Int> {
        let first = range.lowerBound == 0 ? 0 : 100
        let last = range.upperBound == total ? (range.count + 319) / 320 : 900
        return first..<last
    }
}

/// 解码时只扩展块索引。推理直接取 20 秒窗口，无需把整曲再拷贝成连续数组。
struct NlaPCM: Sendable {
    private static let capacity = 16_384
    private var blocks = [[Float]]()
    private(set) var count = 0

    mutating func append(_ sample: Float) {
        if count % Self.capacity == 0 {
            blocks.append([])
            blocks[blocks.count - 1].reserveCapacity(Self.capacity)
        }
        blocks[blocks.count - 1].append(sample)
        count += 1
    }

    func window(_ range: Range<Int>, paddedTo length: Int = 0) -> [Float] {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        var result = [Float]()
        result.reserveCapacity(max(range.count, length))
        var start = range.lowerBound
        while start < range.upperBound {
            let offset = start % Self.capacity
            let size = min(Self.capacity - offset, range.upperBound - start)
            result.append(contentsOf: blocks[start / Self.capacity][offset..<(offset + size)])
            start += size
        }
        if length > result.count { result.append(contentsOf: repeatElement(0, count: length - result.count)) }
        return result
    }
}

/// 与安卓一致，先滑动平均低通，再按全局样本序号线性插值。跨解码缓冲区保留相位。
struct NlaResampler {
    private let ratio: Double
    private var history: [Float]
    private var sum: Float = 0
    private var previous: Float = 0
    private var count = 0
    private(set) var samples = NlaPCM()

    init(rate: Double) {
        ratio = rate / Double(NlaSpec.rate)
        history = Array(repeating: 0, count: max(1, Int(ratio.rounded())))
    }

    mutating func push(_ sample: Float) {
        let index = count % history.count
        sum += sample
        if count >= history.count { sum -= history[index] }
        history[index] = sample
        let current = sum / Float(min(count + 1, history.count))
        while Double(samples.count) * ratio < Double(count) {
            let fraction = Float(Double(samples.count) * ratio - Double(count - 1))
            samples.append(previous + (current - previous) * fraction)
        }
        previous = current
        count += 1
    }

    mutating func finish() -> NlaPCM {
        while Double(samples.count) * ratio < Double(count) { samples.append(previous) }
        return samples
    }
}

/// 25 ms 窗，10 ms 帧移，FFT 不归一化。保留 Double 中间值以便与 Kotlin 逐阶段对照。
struct NlaMelFrontend {
    static let silence = Float(log(1e-10))
    private let window = (0..<400).map { pow(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / 399), 0.85) }
    private let cosine = (0..<256).map { cos(-2 * Double.pi * Double($0) / 512) }
    private let sine = (0..<256).map { sin(-2 * Double.pi * Double($0) / 512) }
    private let filters: [[(Int, Double)]]
    private let swaps: [(Int, Int)]

    init() {
        func mel(_ hz: Double) -> Double { 1127 * log(1 + hz / 700) }
        let low = mel(20)
        let step = (mel(7600) - low) / 81
        let bins = (0...256).map { mel(Double($0) * 16000 / 512) }
        filters = (0..<80).map { m in
            let center = low + step * Double(m + 1)
            return bins.indices.compactMap { i -> (Int, Double)? in
                let weight = 1 - abs(bins[i] - center) / step
                return weight > 0 ? (i, weight) : nil
            }
        }
        var pairs = [(Int, Int)]()
        var j = 0
        for i in 1..<512 {
            var bit = 256
            while j & bit != 0 {
                j ^= bit
                bit >>= 1
            }
            j ^= bit
            if i < j { pairs.append((i, j)) }
        }
        swaps = pairs
    }

    private func fft(_ real: inout [Double], _ imag: inout [Double]) {
        for (i, j) in swaps { real.swapAt(i, j) }
        var half = 1
        while half < 512 {
            let width = 2 * half
            for base in stride(from: 0, to: 512, by: width) {
                for k in 0..<half {
                    let a = base + k, b = a + half, w = k * (512 / width)
                    let x = real[b] * cosine[w] - imag[b] * sine[w]
                    let y = real[b] * sine[w] + imag[b] * cosine[w]
                    real[b] = real[a] - x
                    imag[b] = imag[a] - y
                    real[a] += x
                    imag[a] += y
                }
            }
            half = width
        }
    }

    func compute(_ pcm: [Float]) throws -> [Float] {
        var result = [Float](repeating: Self.silence, count: 80 * 2000)
        guard pcm.count >= 400 else { return result }
        var real = [Double](repeating: 0, count: 512)
        var imag = real
        for t in 0..<min(2000, 1 + (pcm.count - 400) / 160) {
            if t % 32 == 0 { try Task.checkCancellation() }
            let start = t * 160
            var sum = 0.0
            for i in window.indices { sum += Double(pcm[start + i]) }
            let mean = sum / 400
            var previous = Double(pcm[start]) - mean
            for i in window.indices {
                let x = Double(pcm[start + i]) - mean
                real[i] = (x - Double(Float(0.97)) * previous) * window[i]
                previous = x
            }
            for i in 400..<512 { real[i] = 0 }
            for i in imag.indices { imag[i] = 0 }
            fft(&real, &imag)
            for i in 0...256 { real[i] = real[i] * real[i] + imag[i] * imag[i] }
            for m in filters.indices {
                var power = 0.0
                for (bin, weight) in filters[m] { power += real[bin] * weight }
                result[m * 2000 + t] = Float(log(max(power, 1e-10)))
            }
        }
        return result
    }
}
