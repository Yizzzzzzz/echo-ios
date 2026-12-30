import Foundation
import SwiftUI
import UIKit

// MARK: - Mood & Chorus Rendering Models (Android Parity)

/// 音乐情绪枚举，storageKey / valence / arousal 严格对齐安卓 MusicMood。
enum MusicMood: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case happy
    case energetic
    case euphoric
    case passionate
    case confident
    case sweet
    case romantic
    case healing
    case relaxed
    case calm
    case dreamy
    case longing
    case lonely
    case sad
    case heartbroken
    case melancholy
    case tense

    var storageKey: String { rawValue }

    /// 效价：0 低落，1 明快
    var valence: Double {
        switch self {
        case .happy: return 0.80
        case .energetic: return 0.64
        case .euphoric: return 0.66
        case .passionate: return 0.50
        case .confident: return 0.55
        case .sweet: return 0.76
        case .romantic: return 0.60
        case .healing: return 0.60
        case .relaxed: return 0.64
        case .calm: return 0.50
        case .dreamy: return 0.46
        case .longing: return 0.34
        case .lonely: return 0.24
        case .sad: return 0.20
        case .heartbroken: return 0.20
        case .melancholy: return 0.15
        case .tense: return 0.22
        }
    }

    /// 唤醒度：0 沉静，1 亢奋
    var arousal: Double {
        switch self {
        case .happy: return 0.62
        case .energetic: return 0.78
        case .euphoric: return 0.90
        case .passionate: return 0.80
        case .confident: return 0.70
        case .sweet: return 0.46
        case .romantic: return 0.42
        case .healing: return 0.34
        case .relaxed: return 0.28
        case .calm: return 0.14
        case .dreamy: return 0.32
        case .longing: return 0.36
        case .lonely: return 0.26
        case .sad: return 0.34
        case .heartbroken: return 0.46
        case .melancholy: return 0.26
        case .tense: return 0.78
        }
    }

    /// 解析安卓 17 项精确键，同时兼容旧 iOS 本地启发式键（warm / neutral）。
    static func fromStorageKey(_ key: String) -> MusicMood? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = MusicMood(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "warm": return .sweet
        case "neutral": return .calm
        default: return nil
        }
    }
}

/// 整曲情绪占比（对标安卓 MoodShare）。
struct MoodProgressShare: Codable, Equatable, Sendable {
    let mood: MusicMood
    let weight: Double
}

/// 分段情绪区间（对标安卓 MoodSegment，含权重）。
struct MoodProgressSegment: Codable, Equatable, Sendable {
    let startFraction: Double
    let endFraction: Double
    let mood: MusicMood
    let weight: Double

    init(startFraction: Double, endFraction: Double, mood: MusicMood, weight: Double = 1.0) {
        self.startFraction = startFraction
        self.endFraction = endFraction
        self.mood = mood
        self.weight = weight
    }
}

/// 实测高潮区间（对标安卓 ChorusSpan）。
struct ChorusSpan: Codable, Equatable, Sendable {
    let startMs: Int64
    let endMs: Int64
    let peakMs: Int64?
    let confidence: Double

    init(startMs: Int64, endMs: Int64, peakMs: Int64? = nil, confidence: Double = 1.0) {
        self.startMs = startMs
        self.endMs = endMs
        self.peakMs = peakMs
        self.confidence = confidence
    }

    var durationMs: Int64 { endMs - startMs }

    func contains(positionMs: Int64) -> Bool {
        positionMs >= startMs && positionMs < endMs
    }
}

/// 副歌/高潮标记集合，首项为主高潮（对标安卓 ChorusMarkers）。
struct ChorusMarkers: Codable, Equatable, Sendable {
    static let minDurationMs: Int64 = 45_000
    static let maxDurationMs: Int64 = 600_000

    let songKey: String
    let audioMs: Int64
    let starts: [Int64]
    let spans: [ChorusSpan]

    init(songKey: String, audioMs: Int64, starts: [Int64], spans: [ChorusSpan] = []) {
        self.songKey = songKey
        self.audioMs = audioMs
        self.starts = starts.isEmpty && !spans.isEmpty ? spans.map(\.startMs) : starts
        self.spans = spans
    }

    func matches(key: String?, durationMs: Int64) -> Bool {
        guard key == songKey,
              durationMs >= Self.minDurationMs, durationMs <= Self.maxDurationMs,
              audioMs >= Self.minDurationMs, audioMs <= Self.maxDurationMs else {
            return false
        }
        let tolerance = max(Int64(6_000), durationMs * 3 / 100)
        guard abs(durationMs - audioMs) <= tolerance else { return false }
        let upper = min(audioMs, durationMs)
        guard starts.allSatisfy({ $0 >= 0 && $0 < upper }) else { return false }
        return spans.isEmpty || validSpans()
    }

    private func validSpans() -> Bool {
        guard starts == spans.map(\.startMs),
              Set(starts).count == starts.count else {
            return false
        }
        for (index, span) in spans.enumerated() {
            if index >= 2 && span.startMs <= starts[index - 1] { return false }
            if span.startMs >= span.endMs || span.endMs > audioMs { return false }
            if let peak = span.peakMs, !span.contains(positionMs: peak) { return false }
            if !span.confidence.isFinite || span.confidence < 0 || span.confidence > 1 { return false }
        }
        return true
    }

    func tapTarget(x: Double, width: Double, radius: Double, durationMs: Int64) -> Int64? {
        guard width > 0, durationMs > 0 else { return nil }
        func distance(_ ms: Int64) -> Double {
            abs(x - width * (Double(ms) / Double(durationMs)))
        }
        guard let nearest = starts.min(by: { distance($0) < distance($1) }),
              distance(nearest) <= radius else {
            return nil
        }
        return nearest
    }
}

/// 情绪进度条渲染输入快照，副歌位置按当前播放时长折算。
struct MoodProgressData: Codable, Equatable, Sendable {
    let songId: String
    /// 整曲主情绪；为空时按 moodShares 首位或 moodSegments 最大权重推导。
    let primaryMood: MusicMood?
    /// 整曲情绪占比（按权重降序，优先决定主高潮 entry/apex/exit 配色）。
    let moodShares: [MoodProgressShare]
    /// 分段情绪时间线（无 moodShares 时用于主高潮前后分段探针配色）。
    let moodSegments: [MoodProgressSegment]
    /// 副歌/高潮标记（首项为主高潮；支持实测 spans 或仅 starts）。
    let chorusMarkers: ChorusMarkers?

    init(
        songId: String,
        primaryMood: MusicMood? = nil,
        moodShares: [MoodProgressShare] = [],
        moodSegments: [MoodProgressSegment] = [],
        chorusMarkers: ChorusMarkers? = nil
    ) {
        self.songId = songId
        self.primaryMood = primaryMood
        self.moodShares = moodShares
        self.moodSegments = moodSegments
        self.chorusMarkers = chorusMarkers
    }

    /// 兼容消费现有 MoodChorusData（不修改 MoodChorusStore / 数据管线）。
    static func fromLegacy(_ data: MoodChorusData, durationMs: Int64) -> MoodProgressData {
        let segments: [MoodProgressSegment] = data.segments.compactMap { seg in
            guard seg.start.isFinite, seg.end.isFinite,
                  let mood = MusicMood.fromStorageKey(seg.mood) else {
                return nil
            }
            let clampedStart = min(1.0, max(0.0, seg.start))
            let clampedEnd = min(1.0, max(0.0, seg.end))
            let span = max(0.0, clampedEnd - clampedStart)
            return MoodProgressSegment(
                startFraction: seg.start,
                endFraction: seg.end,
                mood: mood,
                weight: span > 0 ? span : 1.0
            )
        }

        let chorusMarkers: ChorusMarkers?
        if durationMs > 0, !data.chorusRanges.isEmpty {
            let validRanges = data.chorusRanges.filter { range in
                range.start.isFinite && range.end.isFinite && range.end > range.start
            }
            let safeIntensity: (ChorusRange) -> Double = { range in
                range.intensity.isFinite ? range.intensity : 0
            }
            let orderedRanges: [ChorusRange]
            if let bestIndex = validRanges.indices.max(by: {
                safeIntensity(validRanges[$0]) < safeIntensity(validRanges[$1])
            }),
               bestIndex > 0,
               safeIntensity(validRanges[bestIndex]) > safeIntensity(validRanges[0]) {
                var reordered = validRanges
                let best = reordered.remove(at: bestIndex)
                reordered.insert(best, at: 0)
                orderedRanges = reordered
            } else {
                orderedRanges = validRanges
            }

            let spans: [ChorusSpan] = orderedRanges.compactMap { range in
                let clampedStart = min(1.0, max(0.0, range.start))
                let clampedEnd = min(1.0, max(0.0, range.end))
                let startMs = Int64((clampedStart * Double(durationMs)).rounded())
                let endMs = Int64((clampedEnd * Double(durationMs)).rounded())
                guard endMs > startMs else { return nil }
                let confidence = range.intensity.isFinite ? min(1.0, max(0.0, range.intensity)) : 1.0
                return ChorusSpan(startMs: startMs, endMs: endMs, peakMs: nil, confidence: confidence)
            }

            if !spans.isEmpty {
                chorusMarkers = ChorusMarkers(
                    songKey: data.songId,
                    audioMs: durationMs,
                    starts: spans.map(\.startMs),
                    spans: spans
                )
            } else {
                chorusMarkers = nil
            }
        } else {
            chorusMarkers = nil
        }

        let primaryMood: MusicMood? = segments.count == 1 ? segments.first?.mood : nil
        return MoodProgressData(
            songId: data.songId,
            primaryMood: primaryMood,
            moodShares: [],
            moodSegments: segments,
            chorusMarkers: chorusMarkers
        )
    }
}

// MARK: - sRGB / Oklab Color Math & MoodPalette (Android MoodPalette Parity)

struct MoodRGBA: Equatable, Hashable, Sendable {
    let r: Double
    let g: Double
    let b: Double
    let a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = Self.clampUnit(r)
        self.g = Self.clampUnit(g)
        self.b = Self.clampUnit(b)
        self.a = Self.clampUnit(a)
    }

    init(swiftUIColor: Color, userInterfaceStyle: UIUserInterfaceStyle = .dark) {
        let traits = UITraitCollection(userInterfaceStyle: userInterfaceStyle)
        let resolved = UIColor(swiftUIColor).resolvedColor(with: traits)
        var rr: CGFloat = 0
        var gg: CGFloat = 0
        var bb: CGFloat = 0
        var aa: CGFloat = 0
        if resolved.getRed(&rr, green: &gg, blue: &bb, alpha: &aa) {
            self.r = Self.clampUnit(Double(rr))
            self.g = Self.clampUnit(Double(gg))
            self.b = Self.clampUnit(Double(bb))
            self.a = Self.clampUnit(Double(aa))
        } else if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
                  let components = converted.components,
                  components.count >= 3 {
            self.r = Self.clampUnit(Double(components[0]))
            self.g = Self.clampUnit(Double(components[1]))
            self.b = Self.clampUnit(Double(components[2]))
            self.a = components.count >= 4 ? Self.clampUnit(Double(components[3])) : 1.0
        } else {
            self.r = 1.0
            self.g = 1.0
            self.b = 1.0
            self.a = 1.0
        }
    }

    static let white = MoodRGBA(r: 1, g: 1, b: 1, a: 1)
    static let black = MoodRGBA(r: 0, g: 0, b: 0, a: 1)
    static let clear = MoodRGBA(r: 0, g: 0, b: 0, a: 0)

    var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    func withAlpha(_ alpha: Double) -> MoodRGBA {
        MoodRGBA(r: r, g: g, b: b, a: alpha)
    }

    /// ITU-R BT.709 相对亮度（与 Jetpack Compose Color.luminance 一致）。
    var luminance: Double {
        0.2126 * Self.srgbToLinear(r)
            + 0.7152 * Self.srgbToLinear(g)
            + 0.0722 * Self.srgbToLinear(b)
    }

    /// Oklab 空间线性插值（对齐 Jetpack Compose Color.lerp）。
    static func lerp(_ start: MoodRGBA, _ end: MoodRGBA, t: Double) -> MoodRGBA {
        let clampedT = t.isFinite ? clampUnit(t) : 0
        if clampedT <= 0 { return start }
        if clampedT >= 1 { return end }
        let sLab = start.toOklab()
        let eLab = end.toOklab()
        let l = sLab.l + (eLab.l - sLab.l) * clampedT
        let a = sLab.a + (eLab.a - sLab.a) * clampedT
        let b = sLab.b + (eLab.b - sLab.b) * clampedT
        let alpha = start.a + (end.a - start.a) * clampedT
        return MoodRGBA.fromOklab(l: l, a: a, b: b, alpha: alpha)
    }

    func toOklab() -> (l: Double, a: Double, b: Double) {
        let lr = Self.srgbToLinear(r)
        let lg = Self.srgbToLinear(g)
        let lb = Self.srgbToLinear(b)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let lRoot = cbrt(l)
        let mRoot = cbrt(m)
        let sRoot = cbrt(s)

        return (
            l: 0.2104542553 * lRoot + 0.7936177850 * mRoot - 0.0040720468 * sRoot,
            a: 1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot,
            b: 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot
        )
    }

    static func fromOklab(l: Double, a: Double, b: Double, alpha: Double = 1.0) -> MoodRGBA {
        let lRoot = l + 0.3963377774 * a + 0.2158037573 * b
        let mRoot = l - 0.1055613458 * a - 0.0638541728 * b
        let sRoot = l - 0.0894841775 * a - 1.2914855480 * b

        let lLin = lRoot * lRoot * lRoot
        let mLin = mRoot * mRoot * mRoot
        let sLin = sRoot * sRoot * sRoot

        let rLin = 4.0767416621 * lLin - 3.3077115913 * mLin + 0.2309699292 * sLin
        let gLin = -1.2684380046 * lLin + 2.6097574011 * mLin - 0.3413193965 * sLin
        let bLin = -0.0041960863 * lLin - 0.7034186147 * mLin + 1.7076147010 * sLin

        return MoodRGBA(
            r: linearToSrgb(rLin),
            g: linearToSrgb(gLin),
            b: linearToSrgb(bLin),
            a: alpha
        )
    }

    private static func srgbToLinear(_ c: Double) -> Double {
        let x = clampUnit(c)
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    private static func linearToSrgb(_ c: Double) -> Double {
        let x = clampUnit(c)
        return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1.0, max(0.0, value))
    }
}

/// 情绪 OKLCH 调色板（色相、彩度、明度偏移与色相协调严格对齐安卓 MoodPalette）。
enum MoodPalette {
    static let lightnessOnDark: Double = 0.80
    static let lightnessOnLight: Double = 0.65
    static let maxHueShift: Double = 14.0

    private struct Tone {
        let hue: Double
        let chroma: Double
        let lightnessShift: Double

        init(_ hue: Double, _ chroma: Double, _ lightnessShift: Double = 0.0) {
            self.hue = hue
            self.chroma = chroma
            self.lightnessShift = lightnessShift
        }
    }

    static func color(for mood: MusicMood, onDark: Bool, harmonizeWith anchor: MoodRGBA? = nil) -> MoodRGBA {
        let t = tone(for: mood)
        let hue = anchor.map { harmonizedHue(t.hue, anchor: $0) } ?? t.hue
        let lightness = (onDark ? lightnessOnDark : lightnessOnLight) + t.lightnessShift
        return oklch(lightness: lightness, chroma: t.chroma, hue: hue)
    }

    static func isOnDark(_ contentColor: MoodRGBA) -> Bool {
        contentColor.withAlpha(1.0).luminance > 0.45
    }

    private static func harmonizedHue(_ hue: Double, anchor: MoodRGBA) -> Double {
        let lab = anchor.withAlpha(1.0).toOklab()
        if hypot(lab.a, lab.b) < 0.03 { return hue }
        let target = atan2(lab.b, lab.a) * 180.0 / .pi
        let raw = (target - hue + 540.0).truncatingRemainder(dividingBy: 360.0)
        let positive = raw < 0 ? raw + 360.0 : raw
        let gap = positive - 180.0
        let clampedGap = min(maxHueShift, max(-maxHueShift, gap))
        return hue + clampedGap * (1.0 - abs(gap) / 360.0)
    }

    private static func oklch(lightness: Double, chroma: Double, hue: Double) -> MoodRGBA {
        let radians = hue * .pi / 180.0
        return MoodRGBA.fromOklab(
            l: lightness,
            a: chroma * cos(radians),
            b: chroma * sin(radians),
            alpha: 1.0
        )
    }

    private static func tone(for mood: MusicMood) -> Tone {
        switch mood {
        case .happy: return Tone(88, 0.155, 0.05)
        case .energetic: return Tone(55, 0.165)
        case .euphoric: return Tone(338, 0.185)
        case .passionate: return Tone(28, 0.180, -0.04)
        case .confident: return Tone(303, 0.170)
        case .sweet: return Tone(2, 0.120, 0.03)
        case .romantic: return Tone(12, 0.160)
        case .healing: return Tone(150, 0.125)
        case .relaxed: return Tone(180, 0.105)
        case .calm: return Tone(215, 0.090)
        case .dreamy: return Tone(292, 0.120, 0.02)
        case .longing: return Tone(320, 0.105)
        case .lonely: return Tone(268, 0.105)
        case .sad: return Tone(248, 0.125)
        case .heartbroken: return Tone(356, 0.135, -0.06)
        case .melancholy: return Tone(276, 0.060)
        case .tense: return Tone(112, 0.135)
        }
    }
}

// MARK: - MoodSwellCharacter (Android MoodSwellCharacter Parity)

enum MoodSwellCharacter: Equatable, Sendable {
    case surge
    case bloom
    case drift
    case ebb

    var rise: Double {
        switch self {
        case .surge: return 0.22
        case .bloom: return 0.42
        case .drift: return 0.50
        case .ebb: return 0.28
        }
    }

    var crest: Double {
        switch self {
        case .surge: return 2.4
        case .bloom: return 1.7
        case .drift: return 1.2
        case .ebb: return 1.0
        }
    }

    var height: Double {
        switch self {
        case .surge: return 1.00
        case .bloom: return 0.90
        case .drift: return 0.70
        case .ebb: return 0.84
        }
    }

    var ripple: Double {
        switch self {
        case .surge: return 0.17
        case .bloom: return 0.13
        case .drift: return 0.10
        case .ebb: return 0.09
        }
    }

    var cycles: Int {
        switch self {
        case .surge, .bloom: return 2
        case .drift, .ebb: return 1
        }
    }

    func liftAt(_ position: Double, peak: Double? = nil) -> Double {
        guard position > 0, position < 1 else { return 0 }
        let p = peak ?? rise
        let slope = position < p ? position / p : (1.0 - position) / (1.0 - p)
        let eased = moodProgressSmoothStep(slope)
        return (1.0 - pow(1.0 - eased, crest)) * height
    }

    static func of(_ mood: MusicMood?) -> MoodSwellCharacter {
        switch mood {
        case .energetic, .euphoric, .passionate, .confident, .tense:
            return .surge
        case .calm, .relaxed, .healing, .dreamy:
            return .drift
        case .sad, .lonely, .heartbroken, .melancholy, .longing:
            return .ebb
        case .happy, .sweet, .romantic, .none:
            return .bloom
        }
    }
}

// MARK: - ChorusSwell (Android ChorusSwell Parity)

/// 有实测高潮段时鼓起对齐实测起止与峰值；旧缓存只有 starts 时以起点为中心。
struct ChorusSwell: Equatable, Sendable {
    static let segments = 360
    static let secondaryProminence: Double = 0.5
    static let ripplesPerSpan: Double = 1.2
    static let presenceRadiusMultiplier: Double = 1.35
    private static let twoPi: Double = 2.0 * .pi

    let markers: ChorusMarkers
    let durationMs: Int64
    private let radius: Double
    private let crest: Double
    private let character: MoodSwellCharacter
    private let centers: [Double]
    private let radii: [Double]
    private let samples: [Double]

    init(markers: ChorusMarkers, durationMs: Int64, mood: MusicMood?) {
        self.markers = markers
        self.durationMs = durationMs
        let radius = Self.halfSpan(for: durationMs)
        let crest = 1.0 + (mood?.arousal ?? 0.5) * 1.6
        let character = MoodSwellCharacter.of(mood)
        self.radius = radius
        self.crest = crest
        self.character = character

        var builtCenters: [Double] = []
        var builtRadii: [Double] = []

        if !markers.spans.isEmpty && durationMs > 0 {
            builtCenters.reserveCapacity(markers.spans.count)
            builtRadii.reserveCapacity(markers.spans.count)
            let denom = Double(durationMs)
            for span in markers.spans {
                let start = min(1.0, max(0.0, Double(span.startMs) / denom))
                let end = min(1.0, max(0.0, Double(span.endMs) / denom))
                let rawPeak = Double(span.peakMs ?? ((span.startMs + span.endMs) / 2)) / denom
                let center = min(end, max(start, rawPeak))
                builtCenters.append(center)
                builtRadii.append(max(radius, max(center - start, end - center)))
            }
        } else if durationMs > 0 {
            builtCenters.reserveCapacity(markers.starts.count)
            builtRadii.reserveCapacity(markers.starts.count)
            let denom = Double(durationMs)
            for startMs in markers.starts {
                builtCenters.append(min(1.0, max(0.0, Double(startMs) / denom)))
                builtRadii.append(radius)
            }
        }
        self.centers = builtCenters
        self.radii = builtRadii

        var builtSamples = [Double](repeating: 0, count: Self.segments + 1)
        if radius > 0 {
            for idx in 0...Self.segments {
                let x = Double(idx) / Double(Self.segments)
                let edge = moodProgressSmoothStep(min(x, 1.0 - x) / radius * 3.0)
                var lift = 0.0
                for i in builtCenters.indices {
                    let markRadius = builtRadii[i]
                    guard markRadius > 0 else { continue }
                    let distance = abs(x - builtCenters[i]) / markRadius
                    if distance < 1.0 {
                        let height = 1.0 - pow(moodProgressSmoothStep(distance), crest)
                        let prominence = i == 0 ? 1.0 : Self.secondaryProminence
                        lift = max(lift, height * prominence)
                    }
                }
                builtSamples[idx] = lift * edge
            }
        }
        self.samples = builtSamples
    }

    func liftAt(_ fraction: Double) -> Double {
        let clamped = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        let index = clamped * Double(Self.segments)
        let lower = min(Self.segments - 1, Int(index))
        return samples[lower] + (samples[lower + 1] - samples[lower]) * (index - Double(lower))
    }

    /// 进度到达 fraction 之前是否存在非零高潮隆起。
    func hasLiftBefore(_ fraction: Double) -> Bool {
        guard fraction > 0 else { return false }
        let epsilon = 1.0 / Double(Self.segments)
        for i in centers.indices {
            if centers[i] - radii[i] < fraction + epsilon {
                return true
            }
        }
        return false
    }

    /// 播放头不在任何一处高潮附近时轮廓静止，避免每帧重算路径。
    func isStillAt(_ progress: Double) -> Bool {
        for i in centers.indices {
            if abs(progress - centers[i]) < radii[i] * Self.presenceRadiusMultiplier {
                return false
            }
        }
        return true
    }

    /// 播放头经过高潮隆起时叠加柔和律动，离开后归于静止。
    func liftAt(_ fraction: Double, progress: Double, phase: Double) -> Double {
        let base = liftAt(fraction)
        guard base > 0 else { return 0 }
        var maxRipple = 0.0
        for i in centers.indices {
            let center = centers[i]
            let markRadius = radii[i]
            guard markRadius > 0 else { continue }
            let presence = presenceAt(progress: progress, center: center, markRadius: markRadius)
            if presence <= 0 { continue }
            let distance = abs(fraction - center)
            if distance >= markRadius { continue }
            let travel = (fraction - (center - markRadius)) / (markRadius * 2.0) * Self.ripplesPerSpan * Self.twoPi
            let wave = character.ripple * sin(phase * Double(character.cycles) - travel) * presence
            if abs(wave) > abs(maxRipple) {
                maxRipple = wave
            }
        }
        return max(0.0, base * (1.0 + maxRipple))
    }

    func tapTarget(x: Double, width: Double, markerRadius: Double) -> Int64? {
        markers.tapTarget(
            x: x,
            width: width,
            radius: max(markerRadius, width * radius),
            durationMs: durationMs
        )
    }

    private func presenceAt(progress: Double, center: Double, markRadius: Double) -> Double {
        let range = markRadius * Self.presenceRadiusMultiplier
        guard range > 0 else { return 0 }
        let distance = abs(progress - center) / range
        return distance >= 1.0 ? 0.0 : 1.0 - moodProgressSmoothStep(distance)
    }

    static func halfSpan(for durationMs: Int64) -> Double {
        guard durationMs > 0 else { return 0 }
        return min(0.08, max(0.035, 10_000.0 / Double(durationMs)))
    }
}

// MARK: - SwellTrack (Android SwellTrack Parity)

/// 高潮鼓起轨道轮廓构建器（常数严格对齐安卓 SwellTrack）。
struct SwellTrack: Equatable, Sendable {
    /// 高潮段轨道半高增量与波浪振幅放大倍率（对齐安卓 SeekTrackDrawing / SwellTrack）。
    static let flatSwellHalfHeight: CGFloat = 3.2
    static let waveSwellHalfHeight: CGFloat = 2.4
    static let waveSwellAmplitude: Double = 1.1

    let swell: ChorusSwell

    /// 生成两端带半圆胶囊封口的高潮鼓起闭合轮廓路径。
    func contour(
        width: CGFloat,
        y: CGFloat,
        half: CGFloat,
        lift: CGFloat,
        progress: Double = 0,
        phase: Double = 0,
        rippleActive: Bool = false
    ) -> Path {
        guard width > 0, half > 0 else { return Path() }
        if width <= half * 2 {
            return Path(
                roundedRect: CGRect(x: 0, y: y - half, width: width, height: half * 2),
                cornerRadius: half,
                style: .continuous
            )
        }

        let useRipple = rippleActive && !swell.isStillAt(progress)
        let segments = ChorusSwell.segments
        let capSteps = 8
        let innerStart = half
        let innerEnd = width - half
        let innerSpan = innerEnd - innerStart

        var bottomYs = [CGFloat](repeating: y + half, count: segments + 1)
        var path = Path()

        // 左端半圆：从底点 (half, y + half) 经左顶点 (0, y) 到顶点 (half, y - half)
        for k in 0...capSteps {
            let angle = (Double.pi / 2.0) + Double.pi * Double(k) / Double(capSteps)
            let px = innerStart + half * CGFloat(cos(angle))
            let py = y + half * CGFloat(sin(angle))
            if k == 0 {
                path.move(to: CGPoint(x: px, y: py))
            } else {
                path.addLine(to: CGPoint(x: px, y: py))
            }
        }

        // 上轮廓：从 innerStart 到 innerEnd
        for i in 0...segments {
            let u = CGFloat(i) / CGFloat(segments)
            let x = innerStart + innerSpan * u
            let t = Double(x / width)
            let liftFactor = useRipple
                ? swell.liftAt(t, progress: progress, phase: phase)
                : swell.liftAt(t)
            let h = half + lift * CGFloat(liftFactor)
            path.addLine(to: CGPoint(x: x, y: y - h))
            bottomYs[i] = y + h
        }

        // 右端半圆：从顶点 (width - half, y - half) 经右顶点 (width, y) 到底点 (width - half, y + half)
        for k in 0...capSteps {
            let angle = (-Double.pi / 2.0) + Double.pi * Double(k) / Double(capSteps)
            let px = innerEnd + half * CGFloat(cos(angle))
            let py = y + half * CGFloat(sin(angle))
            path.addLine(to: CGPoint(x: px, y: py))
        }

        // 下轮廓：从 innerEnd 返回 innerStart
        for i in stride(from: segments, through: 0, by: -1) {
            let u = CGFloat(i) / CGFloat(segments)
            let x = innerStart + innerSpan * u
            path.addLine(to: CGPoint(x: x, y: bottomYs[i]))
        }

        path.closeSubpath()
        return path
    }

    static func resolveWaveSwellLift(baseLift: Double, animatedAmplitude: Double) -> Double {
        baseLift * min(1.0, max(0.0, 1.0 - animatedAmplitude))
    }

    static func resolveWaveAmplitudeAt(baseAmplitude: Double, swellLift: Double) -> Double {
        baseAmplitude * (1.0 + waveSwellAmplitude * swellLift)
    }

    static func resolveWaveVerticalHalfThickness(
        half: Double,
        amplitude: Double,
        waveNumber: Double,
        sinValue: Double,
        lift: Double,
        swellLift: Double
    ) -> Double {
        let maxSlope = amplitude * waveNumber
        let slopeFactor = sqrt(1.0 + maxSlope * maxSlope * max(0.0, 1.0 - sinValue * sinValue))
        return half * slopeFactor + lift * swellLift
    }
}

// MARK: - ProgressInk (Android ProgressInk Parity)

struct ChorusColorMark: Equatable, Sendable {
    let start: Double
    let end: Double
    let center: Double

    var span: Double { end - start }

    /// 播放位置离这一处高潮有多近：段内为 1，段外在 shoulder 内平滑淡到 0。
    func presenceAt(progress: Double, shoulder: Double) -> Double {
        let clamped = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        let distance = max(max(start - clamped, clamped - end), 0.0)
        if shoulder <= 0 {
            return distance == 0 ? 1.0 : 0.0
        }
        return 1.0 - moodProgressSmoothStep(distance / shoulder)
    }

    fileprivate func clear(of main: ChorusColorMark) -> ChorusColorMark? {
        if start < main.start {
            return trimmed(from: start, to: min(end, main.start))
        }
        return after(main.end)
    }

    fileprivate func after(_ bound: Double) -> ChorusColorMark? {
        trimmed(from: max(start, bound), to: end)
    }

    private func trimmed(from: Double, to: Double) -> ChorusColorMark? {
        if from == start && to == end { return self }
        if to - from < ProgressInk.minMarkSpan { return nil }
        return ChorusColorMark(start: from, end: to, center: min(to, max(from, center)))
    }
}

struct ProgressInkStop: Equatable, Sendable {
    let location: Double
    let color: MoodRGBA

    var gradientStop: Gradient.Stop {
        Gradient.Stop(color: color.swiftUIColor, location: CGFloat(location))
    }
}

/// 高潮段分段情绪着色：高潮隆起段无论已播或未播均呈情绪渐变，非高潮未播段严格保持底轨色。
struct ProgressInk: Equatable, Sendable {
    /// 高潮段两侧过渡回轨道本色的肩部宽度（对齐安卓 ChorusShoulder = 9.dp）。
    static let chorusShoulder: CGFloat = 9.0
    /// 主高潮之外的次高潮着色强度（对齐安卓 ECHO_STRENGTH = 0.55f）。
    static let echoStrength: Double = 0.55
    static let colorInset: Double = 0.14
    static let heartMinFraction: Double = 0.42
    static let minMarkSpan: Double = 0.01
    static let minSegmentSpan: Double = 0.0001

    let baseActive: MoodRGBA
    let baseInactive: MoodRGBA
    let baseThumb: MoodRGBA
    let entryColor: MoodRGBA
    let apexColor: MoodRGBA
    let exitColor: MoodRGBA
    let main: ChorusColorMark
    let others: [ChorusColorMark]

    var marks: [ChorusColorMark] { others + [main] }

    func playedStops(width: Double, shoulderWidth: Double) -> [ProgressInkStop] {
        let shoulder = Self.resolveShoulderFraction(width: width, shoulderWidth: shoulderWidth)
        return Self.buildChorusStops(
            base: baseActive,
            entry: entryColor,
            apex: apexColor,
            exit: exitColor,
            main: main,
            others: others,
            shoulder: shoulder
        )
    }

    func playedColorAt(fraction: Double, width: Double, shoulderWidth: Double) -> MoodRGBA {
        let stops = playedStops(width: width, shoulderWidth: shoulderWidth)
        guard !stops.isEmpty else { return baseActive }
        return Self.sampleGradientColor(stops, at: fraction)
    }

    func unplayedStops(width: Double, shoulderWidth: Double) -> [ProgressInkStop] {
        let shoulder = Self.resolveShoulderFraction(width: width, shoulderWidth: shoulderWidth)
        return Self.buildChorusStops(
            base: baseInactive,
            entry: entryColor,
            apex: apexColor,
            exit: exitColor,
            main: main,
            others: others,
            shoulder: shoulder
        )
    }

    func unplayedColorAt(fraction: Double, width: Double, shoulderWidth: Double) -> MoodRGBA {
        let stops = unplayedStops(width: width, shoulderWidth: shoulderWidth)
        guard !stops.isEmpty else { return baseInactive }
        return Self.sampleGradientColor(stops, at: fraction)
    }

    /// 播放头经过高潮段时向主情绪色过渡，离开后恢复原滑块色。
    func thumbColorAt(fraction: Double, width: Double, shoulderWidth: Double) -> MoodRGBA {
        let shoulder = Self.resolveShoulderFraction(width: width, shoulderWidth: shoulderWidth)
        let presence = marks.map { $0.presenceAt(progress: fraction, shoulder: shoulder) }.max() ?? 0.0
        return MoodRGBA.lerp(baseThumb, apexColor, t: presence)
    }

    static func make(
        mood: MusicMood?,
        accent: MoodRGBA,
        content: MoodRGBA,
        baseActive: MoodRGBA,
        baseInactive: MoodRGBA? = nil,
        baseThumb: MoodRGBA? = nil,
        moodSegments: [MoodProgressSegment] = [],
        moodShares: [MoodProgressShare] = [],
        markers: ChorusMarkers? = nil,
        durationMs: Int64 = 0
    ) -> ProgressInk? {
        let resolvedInactive = baseInactive ?? baseActive
        let resolvedThumb = baseThumb ?? baseActive
        guard let markers, !markers.starts.isEmpty || !markers.spans.isEmpty, durationMs > 0 else { return nil }

        let normalized = normalizeMoodSegments(moodSegments)
        var seenShareMoods = Set<MusicMood>()
        let shareOrder: [MusicMood] = moodShares
            .filter { $0.weight.isFinite && $0.weight > 0 }
            .sorted { $0.weight > $1.weight }
            .map(\.mood)
            .filter { seenShareMoods.insert($0).inserted }

        guard let apexMood = mood
            ?? shareOrder.first
            ?? normalized.max(by: { $0.weight < $1.weight })?.mood else {
            return nil
        }

        let halfSpan = ChorusSwell.halfSpan(for: durationMs)
        guard halfSpan > 0 else { return nil }

        let denom = Double(durationMs)
        let rawMarks: [ChorusColorMark]
        if !markers.spans.isEmpty {
            rawMarks = markers.spans.compactMap { span in
                guard span.startMs >= 0, span.endMs > span.startMs, span.startMs <= durationMs else {
                    return nil
                }
                let rawStart = min(1.0, max(0.0, Double(span.startMs) / denom))
                let rawEnd = min(1.0, max(0.0, Double(span.endMs) / denom))
                let rawPeak = Double(span.peakMs ?? ((span.startMs + span.endMs) / 2)) / denom
                let center = min(rawEnd, max(rawStart, rawPeak))
                let start: Double
                let end: Double
                if rawEnd - rawStart < minMarkSpan {
                    start = min(1.0 - minMarkSpan, max(0.0, center - minMarkSpan / 2.0))
                    end = start + minMarkSpan
                } else {
                    start = rawStart
                    end = rawEnd
                }
                return ChorusColorMark(start: start, end: end, center: min(end, max(start, center)))
            }
        } else {
            rawMarks = markers.starts.compactMap { startMs in
                guard startMs >= 0, startMs <= durationMs else { return nil }
                let center = min(1.0, max(0.0, Double(startMs) / denom))
                let start = min(1.0, max(0.0, center - halfSpan))
                let end = min(1.0, max(0.0, center + halfSpan))
                guard end - start >= minMarkSpan else { return nil }
                return ChorusColorMark(start: start, end: end, center: center)
            }
        }

        guard let main = rawMarks.first else { return nil }
        let others = rawMarks.dropFirst()
            .compactMap { $0.clear(of: main) }
            .sorted { $0.start < $1.start }
            .reduce(into: [ChorusColorMark]()) { placed, mark in
                if let trimmed = mark.after(placed.last?.end ?? 0.0) {
                    placed.append(trimmed)
                }
            }

        let inset = main.span * colorInset
        let entryProbe = main.start + inset
        let exitProbe = main.end - inset

        var seenSecondary = Set<MusicMood>()
        let secondaryByWeight: [MusicMood] = normalized
            .sorted { $0.weight > $1.weight }
            .map(\.mood)
            .filter { $0 != apexMood && seenSecondary.insert($0).inserted }

        let shareSecondary = shareOrder.filter { $0 != apexMood }
        let entryMood: MusicMood
        if !shareOrder.isEmpty {
            entryMood = shareSecondary.first ?? apexMood
        } else {
            entryMood = segmentMoodAt(normalized, fraction: entryProbe, preferEarlier: true)
                ?? secondaryByWeight.first
                ?? apexMood
        }

        let exitMood: MusicMood
        if !shareOrder.isEmpty {
            exitMood = (shareSecondary.count > 1 ? shareSecondary[1] : nil) ?? entryMood
        } else {
            exitMood = segmentMoodAt(normalized, fraction: exitProbe, preferEarlier: false)
                ?? (secondaryByWeight.count > 1 ? secondaryByWeight[1] : nil)
                ?? apexMood
        }

        let dark = MoodPalette.isOnDark(content)
        let apexColor = MoodPalette.color(for: apexMood, onDark: dark, harmonizeWith: accent)
        let entryColor = entryMood == apexMood
            ? apexColor
            : MoodPalette.color(for: entryMood, onDark: dark, harmonizeWith: accent)
        let exitColor = exitMood == apexMood
            ? apexColor
            : MoodPalette.color(for: exitMood, onDark: dark, harmonizeWith: accent)

        return ProgressInk(
            baseActive: baseActive,
            baseInactive: resolvedInactive,
            baseThumb: resolvedThumb,
            entryColor: entryColor,
            apexColor: apexColor,
            exitColor: exitColor,
            main: main,
            others: others
        )
    }

    static func buildChorusStops(
        base: MoodRGBA,
        entry: MoodRGBA,
        apex: MoodRGBA,
        exit: MoodRGBA,
        main: ChorusColorMark,
        others: [ChorusColorMark],
        shoulder: Double
    ) -> [ProgressInkStop] {
        let safeShoulder = (shoulder.isFinite && shoulder > 0) ? shoulder : 0.0
        func tint(_ color: MoodRGBA, amount: Double) -> MoodRGBA {
            MoodRGBA.lerp(base, color, t: amount)
        }

        let echo = tint(apex, amount: echoStrength)
        let inset = main.span * colorInset
        let heart = min(
            main.end - main.span * heartMinFraction,
            max(main.start + main.span * heartMinFraction, main.center)
        )

        var sections: [[ProgressInkStop]] = others.map { mark in
            let soft = min(safeShoulder, mark.span / 2.0)
            return [
                ProgressInkStop(location: mark.start + soft, color: echo),
                ProgressInkStop(location: mark.end - soft, color: echo)
            ]
        }
        sections.append([
            ProgressInkStop(location: main.start + inset, color: tint(entry, amount: 1.0)),
            ProgressInkStop(location: heart, color: tint(apex, amount: 1.0)),
            ProgressInkStop(location: main.end - inset, color: tint(exit, amount: 1.0))
        ])

        let ordered = sections.sorted { ($0.first?.location ?? 0) < ($1.first?.location ?? 0) }
        let fade = safeShoulder + inset

        var result: [ProgressInkStop] = []
        result.append(ProgressInkStop(location: 0.0, color: base))
        if let firstLocation = ordered.first?.first?.location {
            result.append(ProgressInkStop(location: firstLocation - fade, color: base))
        }
        for (index, section) in ordered.enumerated() {
            result.append(contentsOf: section)
            if let lastStop = section.last {
                let nextFirst = (index + 1 < ordered.count) ? ordered[index + 1].first : nil
                result.append(contentsOf: between(from: lastStop, to: nextFirst, fade: fade, base: base))
            }
        }
        result.append(ProgressInkStop(location: 1.0, color: base))
        return ascending(result)
    }

    static func sampleGradientColor(_ stops: [ProgressInkStop], at fraction: Double) -> MoodRGBA {
        guard let first = stops.first, let last = stops.last else { return .clear }
        let clamped = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        if clamped <= first.location { return first.color }
        if clamped >= last.location { return last.color }
        guard let next = stops.firstIndex(where: { $0.location >= clamped }) else { return last.color }
        if next == 0 { return first.color }
        let from = stops[next - 1]
        let to = stops[next]
        if to.location <= from.location { return to.color }
        return MoodRGBA.lerp(from.color, to.color, t: (clamped - from.location) / (to.location - from.location))
    }

    /// 解析与 ProgressInk 一致的主情绪（过滤非法/NaN 权重和反向区间）。
    static func resolvedDominantMood(
        primaryMood: MusicMood?,
        moodShares: [MoodProgressShare],
        moodSegments: [MoodProgressSegment]
    ) -> MusicMood? {
        if let primaryMood { return primaryMood }
        if let bestShare = moodShares
            .filter({ $0.weight.isFinite && $0.weight > 0 })
            .max(by: { $0.weight < $1.weight }) {
            return bestShare.mood
        }
        return normalizeMoodSegments(moodSegments)
            .max(by: { $0.weight < $1.weight })?.mood
    }

    private struct NormalizedSegment {
        let start: Double
        let end: Double
        let mood: MusicMood
        let weight: Double
    }

    private static func normalizeMoodSegments(_ segments: [MoodProgressSegment]) -> [NormalizedSegment] {
        let sorted: [NormalizedSegment] = segments.compactMap { seg in
            guard seg.startFraction.isFinite, seg.endFraction.isFinite else { return nil }
            let start = min(1.0, max(0.0, seg.startFraction))
            let end = min(1.0, max(0.0, seg.endFraction))
            guard end - start > minSegmentSpan else { return nil }
            let weight = seg.weight.isFinite ? min(1.0, max(0.0, seg.weight)) : 1.0
            return NormalizedSegment(start: start, end: end, mood: seg.mood, weight: weight)
        }.sorted { lhs, rhs in
            lhs.start != rhs.start ? lhs.start < rhs.start : lhs.end < rhs.end
        }

        guard sorted.count > 1 else { return sorted }
        var resolved: [NormalizedSegment] = []
        resolved.reserveCapacity(sorted.count)
        var cursor = 0.0
        for seg in sorted {
            let start = max(seg.start, cursor)
            guard seg.end - start > minSegmentSpan else { continue }
            resolved.append(NormalizedSegment(start: start, end: seg.end, mood: seg.mood, weight: seg.weight))
            cursor = seg.end
        }
        return resolved
    }

    private static func segmentMoodAt(
        _ segments: [NormalizedSegment],
        fraction: Double,
        preferEarlier: Bool
    ) -> MusicMood? {
        let clamped = min(1.0, max(0.0, fraction))
        if preferEarlier {
            return segments.first { clamped >= $0.start && clamped <= $0.end }?.mood
        }
        return segments.last { clamped >= $0.start && clamped <= $0.end }?.mood
    }

    private static func between(
        from: ProgressInkStop,
        to: ProgressInkStop?,
        fade: Double,
        base: MoodRGBA
    ) -> [ProgressInkStop] {
        guard let to else {
            return [ProgressInkStop(location: from.location + fade, color: base)]
        }
        let gap = to.location - from.location
        if gap >= fade * 2.0 {
            return [
                ProgressInkStop(location: from.location + fade, color: base),
                ProgressInkStop(location: to.location - fade, color: base)
            ]
        }
        let faded = fade > 0 ? min(1.0, max(0.0, gap / (fade * 2.0))) : 1.0
        let blended = MoodRGBA.lerp(MoodRGBA.lerp(from.color, to.color, t: 0.5), base, t: faded)
        return [ProgressInkStop(location: from.location + gap / 2.0, color: blended)]
    }

    private static func resolveShoulderFraction(width: Double, shoulderWidth: Double) -> Double {
        guard width.isFinite, shoulderWidth.isFinite, width > 0, shoulderWidth > 0 else { return 0 }
        return shoulderWidth / width
    }

    private static func ascending(_ stops: [ProgressInkStop]) -> [ProgressInkStop] {
        var last = 0.0
        return stops.map { stop in
            last = min(1.0, max(last, stop.location))
            return ProgressInkStop(location: last, color: stop.color)
        }
    }
}

private func moodProgressSmoothStep(_ value: Double) -> Double {
    let t = value.isFinite ? min(1.0, max(0.0, value)) : 0.0
    return t * t * (3.0 - 2.0 * t)
}

// MARK: - Per-ProgressBar Render Cache

/// 进度条渲染缓存：静息态避免 2Hz 刷新重算 ChorusSwell / Path / Gradient.Stop。
final class MoodProgressBarRenderCache {
    private struct ModelKey: Equatable {
        let data: MoodChorusData
        let durationMs: Int64
        let harmonize: MoodRGBA
        let isDragging: Bool
    }

    private struct PathKey: Equatable {
        let swell: ChorusSwell
        let width: CGFloat
        let y: CGFloat
        let half: CGFloat
        let lift: CGFloat
    }

    private struct StopsKey: Equatable {
        let ink: ProgressInk
        let width: CGFloat
        let shoulderWidth: CGFloat
    }

    private var cachedModelKey: ModelKey?
    private var cachedTrack: SwellTrack?
    private var cachedInk: ProgressInk?

    private var cachedPathKey: PathKey?
    private var cachedRestingPath = Path()

    private var cachedStopsKey: StopsKey?
    private var cachedPlayedStops: [Gradient.Stop] = []
    private var cachedUnplayedStops: [Gradient.Stop] = []

    func resolveModel(
        songId: String?,
        data snapshot: MoodChorusData?,
        duration: TimeInterval,
        harmonize: MoodRGBA,
        isDragging: Bool,
        enabled: Bool
    ) -> (track: SwellTrack?, ink: ProgressInk?) {
        // 必须在换算毫秒前校验原始时长，否则同 ID 的试听版会套用完整版副歌。
        // 无时长的旧记录也遵守安卓副歌时长范围，避免给短试听套用整曲标记。
        guard enabled, let songId, !songId.isEmpty, let snapshot,
              snapshot.matches(songID: songId, seconds: duration),
              !snapshot.chorusRanges.isEmpty,
              let durationMs = Int64(exactly: (duration * 1000).rounded()),
              (ChorusMarkers.minDurationMs...ChorusMarkers.maxDurationMs).contains(durationMs) else {
            cachedModelKey = nil
            cachedTrack = nil
            cachedInk = nil
            return (nil, nil)
        }

        let key = ModelKey(
            data: snapshot,
            durationMs: durationMs,
            harmonize: harmonize,
            isDragging: isDragging
        )
        if key == cachedModelKey {
            return (cachedTrack, cachedInk)
        }
        cachedModelKey = key

        let data = MoodProgressData.fromLegacy(snapshot, durationMs: durationMs)
        guard let markers = data.chorusMarkers else {
            cachedTrack = nil
            cachedInk = nil
            return (nil, nil)
        }

        let dominantMood = ProgressInk.resolvedDominantMood(
            primaryMood: data.primaryMood,
            moodShares: data.moodShares,
            moodSegments: data.moodSegments
        )

        let swell = ChorusSwell(markers: markers, durationMs: durationMs, mood: dominantMood)
        let track = SwellTrack(swell: swell)
        let baseActive = MoodRGBA.white.withAlpha(isDragging ? 1.0 : 0.92)
        let baseInactive = MoodRGBA.white.withAlpha(0.24)
        let ink = ProgressInk.make(
            mood: data.primaryMood,
            accent: harmonize,
            content: .white,
            baseActive: baseActive,
            baseInactive: baseInactive,
            baseThumb: baseActive,
            moodSegments: data.moodSegments,
            moodShares: data.moodShares,
            markers: markers,
            durationMs: durationMs
        )
        cachedTrack = track
        cachedInk = ink
        return (track, ink)
    }

    func contourPath(
        track: SwellTrack,
        width: CGFloat,
        y: CGFloat,
        half: CGFloat,
        lift: CGFloat,
        progress: Double,
        phase: Double,
        rippleActive: Bool
    ) -> Path {
        if rippleActive && !track.swell.isStillAt(progress) {
            return track.contour(
                width: width,
                y: y,
                half: half,
                lift: lift,
                progress: progress,
                phase: phase,
                rippleActive: true
            )
        }
        let key = PathKey(swell: track.swell, width: width, y: y, half: half, lift: lift)
        if key == cachedPathKey {
            return cachedRestingPath
        }
        cachedPathKey = key
        cachedRestingPath = track.contour(
            width: width,
            y: y,
            half: half,
            lift: lift,
            progress: 0,
            phase: 0,
            rippleActive: false
        )
        return cachedRestingPath
    }

    func gradientStops(
        ink: ProgressInk,
        width: CGFloat,
        shoulderWidth: CGFloat
    ) -> (played: [Gradient.Stop], unplayed: [Gradient.Stop]) {
        guard width > 0 else { return ([], []) }
        let key = StopsKey(ink: ink, width: width, shoulderWidth: shoulderWidth)
        if key == cachedStopsKey {
            return (cachedPlayedStops, cachedUnplayedStops)
        }
        cachedStopsKey = key
        let w = Double(width)
        let s = Double(shoulderWidth)
        cachedPlayedStops = ink.playedStops(width: w, shoulderWidth: s).map(\.gradientStop)
        cachedUnplayedStops = ink.unplayedStops(width: w, shoulderWidth: s).map(\.gradientStop)
        return (cachedPlayedStops, cachedUnplayedStops)
    }
}
