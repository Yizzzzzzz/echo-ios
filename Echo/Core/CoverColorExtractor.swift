import SwiftUI
import UIKit

/// 148 封面取色：RGB 分量（0...1），便于纯函数测试与 Sendable 传递
struct CoverColorRGB: Equatable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    var color: Color {
        Color(red: r, green: g, blue: b)
    }

    func clampedBrightness(min minB: CGFloat, max maxB: CGFloat) -> Color {
        let uiColor = UIColor(red: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0
        var s: CGFloat = 0
        var v: CGFloat = 0
        var a: CGFloat = 0
        guard uiColor.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else {
            return color
        }
        let clampedV = Swift.min(maxB, Swift.max(minB, v))
        return Color(uiColor: UIColor(hue: h, saturation: s, brightness: clampedV, alpha: a))
    }
}

/// 148 封面取色调色板
struct CoverColorPalette: Equatable, Sendable {
    let primaryRGB: CoverColorRGB
    let secondaryRGB: CoverColorRGB
    let backgroundTopRGB: CoverColorRGB
    let backgroundBottomRGB: CoverColorRGB

    var primary: Color { primaryRGB.color }
    var secondary: Color { secondaryRGB.color }
    var backgroundTint: Color { backgroundTopRGB.color }
    var backgroundGradientColors: [Color] { [backgroundTopRGB.color, backgroundBottomRGB.color] }
}

/// 148 封面取色纯函数提取器（量化分桶 + HSB 钳制，无第三方依赖）
enum CoverColorExtractor {
    private struct ColorBucket {
        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var weightSum: Double = 0

        var averageRGB: CoverColorRGB {
            guard weightSum > 0 else { return CoverColorRGB(r: 0, g: 0, b: 0) }
            return CoverColorRGB(
                r: clampUnit(rSum / weightSum),
                g: clampUnit(gSum / weightSum),
                b: clampUnit(bSum / weightSum)
            )
        }
    }

    /// 从 RGBA8 字节数组提取主色与次色；空输入或仅含近黑/近白/低饱和像素时返回 nil。
    static func extractPalette(from rgbaBytes: [UInt8]) -> CoverColorPalette? {
        let pixelCount = rgbaBytes.count / 4
        guard pixelCount > 0 else { return nil }

        var buckets: [Int: ColorBucket] = [:]
        buckets.reserveCapacity(64)

        for idx in 0..<pixelCount {
            let offset = idx * 4
            let a = rgbaBytes[offset + 3]
            if a < 128 { continue }

            let r = Double(rgbaBytes[offset]) / 255.0
            let g = Double(rgbaBytes[offset + 1]) / 255.0
            let b = Double(rgbaBytes[offset + 2]) / 255.0

            let (_, s, v) = rgbToHSB(r: r, g: g, b: b)
            // 忽略近黑、近白与极低饱和度像素，避免背景底色干扰主色
            if v < 0.12 { continue }
            if v > 0.94 && s < 0.12 { continue }
            if s < 0.10 { continue }

            let weight = 0.35 + s * 0.65
            let qr = Int(rgbaBytes[offset] >> 4)
            let qg = Int(rgbaBytes[offset + 1] >> 4)
            let qb = Int(rgbaBytes[offset + 2] >> 4)
            let key = (qr << 8) | (qg << 4) | qb

            var bucket = buckets[key] ?? ColorBucket()
            bucket.rSum += r * weight
            bucket.gSum += g * weight
            bucket.bSum += b * weight
            bucket.weightSum += weight
            buckets[key] = bucket
        }

        guard !buckets.isEmpty else { return nil }

        let sorted = buckets.values.sorted { $0.weightSum > $1.weightSum }
        let rawPrimary = sorted[0].averageRGB
        let primaryHSB = rgbToHSB(r: rawPrimary.r, g: rawPrimary.g, b: rawPrimary.b)

        // 优先选择与主色色相有明显区分的次色
        var rawSecondary: CoverColorRGB?
        for bucket in sorted.dropFirst() {
            let candidate = bucket.averageRGB
            let candHSB = rgbToHSB(r: candidate.r, g: candidate.g, b: candidate.b)
            if hueDistance(primaryHSB.h, candHSB.h) >= 0.08 {
                rawSecondary = candidate
                break
            }
        }

        let secondaryHSB: (h: Double, s: Double, b: Double)
        if let rawSecondary {
            secondaryHSB = rgbToHSB(r: rawSecondary.r, g: rawSecondary.g, b: rawSecondary.b)
        } else if sorted.count > 1 {
            let fallback = sorted[1].averageRGB
            secondaryHSB = rgbToHSB(r: fallback.r, g: fallback.g, b: fallback.b)
        } else {
            let shiftedHue = (primaryHSB.h + 0.08).truncatingRemainder(dividingBy: 1.0)
            secondaryHSB = (h: shiftedHue, s: primaryHSB.s, b: primaryHSB.b)
        }

        // HSB 钳制：柔和不过饱和，兼顾按钮与文字可读性
        let primaryClamped = hsbToRGB(
            h: primaryHSB.h,
            s: clamp(primaryHSB.s, min: 0.36, max: 0.74),
            b: clamp(primaryHSB.b, min: 0.50, max: 0.82)
        )
        let secondaryClamped = hsbToRGB(
            h: secondaryHSB.h,
            s: clamp(secondaryHSB.s, min: 0.30, max: 0.68),
            b: clamp(secondaryHSB.b, min: 0.46, max: 0.78)
        )
        let bgTop = hsbToRGB(
            h: primaryHSB.h,
            s: clamp(primaryHSB.s, min: 0.22, max: 0.48),
            b: clamp(primaryHSB.b, min: 0.20, max: 0.36)
        )
        let bgBottom = hsbToRGB(
            h: secondaryHSB.h,
            s: clamp(secondaryHSB.s, min: 0.16, max: 0.38),
            b: clamp(secondaryHSB.b, min: 0.10, max: 0.22)
        )

        return CoverColorPalette(
            primaryRGB: primaryClamped,
            secondaryRGB: secondaryClamped,
            backgroundTopRGB: bgTop,
            backgroundBottomRGB: bgBottom
        )
    }

    /// 将 UIImage 降采样至约 32x32 并提取封面调色板
    static func extractPalette(from image: UIImage) -> CoverColorPalette? {
        guard let cgImage = image.cgImage else { return nil }
        let width = 32
        let height = 32
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        // CGContext 持有调用方的像素指针，创建和绘制必须在同一次借用期间完成。
        let drawn = buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
            guard let pixels = bytes.baseAddress, let context = CGContext(
                data: pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return extractPalette(from: buffer)
    }

    // MARK: - Color Math

    private static func rgbToHSB(r: Double, g: Double, b: Double) -> (h: Double, s: Double, b: Double) {
        let maxV = max(r, max(g, b))
        let minV = min(r, min(g, b))
        let delta = maxV - minV

        let brightness = maxV
        let saturation = maxV > 0 ? delta / maxV : 0

        var hue: Double = 0
        if delta > 0.0001 {
            if maxV == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxV == g {
                hue = ((b - r) / delta) + 2.0
            } else {
                hue = ((r - g) / delta) + 4.0
            }
            hue /= 6.0
            if hue < 0 { hue += 1.0 }
        }
        return (hue, saturation, brightness)
    }

    private static func hsbToRGB(h: Double, s: Double, b: Double) -> CoverColorRGB {
        let hue = (h.truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let c = b * s
        let x = c * (1.0 - abs((hue * 6.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = b - c

        let r1: Double
        let g1: Double
        let b1: Double
        switch hue * 6.0 {
        case 0..<1: (r1, g1, b1) = (c, x, 0)
        case 1..<2: (r1, g1, b1) = (x, c, 0)
        case 2..<3: (r1, g1, b1) = (0, c, x)
        case 3..<4: (r1, g1, b1) = (0, x, c)
        case 4..<5: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return CoverColorRGB(
            r: clampUnit(r1 + m),
            g: clampUnit(g1 + m),
            b: clampUnit(b1 + m)
        )
    }

    private static func hueDistance(_ h1: Double, _ h2: Double) -> Double {
        let diff = abs(h1 - h2)
        return min(diff, 1.0 - diff)
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(upper, Swift.max(lower, value))
    }

    private static func clampUnit(_ value: Double) -> Double {
        clamp(value, min: 0.0, max: 1.0)
    }
}

/// 148 封面取色状态管理（内存缓存 + 竞态保护 + 开关持久化）
@MainActor
final class CoverColorStore: ObservableObject {
    static let shared = CoverColorStore()
    static let enabledStorageKey = "echo.coverColor.enabled"

    @Published private(set) var palette: CoverColorPalette?
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledStorageKey)
            if !isEnabled {
                activeTask?.cancel()
                activeTask = nil
                palette = nil
            } else if let url = latestURL {
                update(coverURL: url)
            }
        }
    }

    private var cache: [URL: CoverColorPalette] = [:]
    private var cacheOrder: [URL] = []
    private let maxCacheEntries = 64
    private var latestURL: URL?
    private var activeTask: Task<Void, Never>?

    init() {
        if UserDefaults.standard.object(forKey: Self.enabledStorageKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledStorageKey)
        }
    }

    func cachedPalette(for url: URL?) -> CoverColorPalette? {
        guard let url else { return nil }
        return cache[url]
    }

    func update(coverURL: URL?) {
        latestURL = coverURL
        activeTask?.cancel()
        activeTask = nil

        guard let url = coverURL else {
            palette = nil
            return
        }

        if let cached = cache[url] {
            palette = isEnabled ? cached : nil
            return
        }

        activeTask = Task { [weak self] in
            let extracted = await Self.loadAndExtract(url: url)
            guard !Task.isCancelled, let self, self.latestURL == url else { return }
            if let extracted {
                self.storeInCache(extracted, for: url)
                self.palette = self.isEnabled ? extracted : nil
            } else {
                self.palette = nil
            }
        }
    }

    private func storeInCache(_ value: CoverColorPalette, for url: URL) {
        if cache[url] == nil {
            cacheOrder.append(url)
        }
        cache[url] = value
        if cacheOrder.count > maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private nonisolated static func loadAndExtract(url: URL) async -> CoverColorPalette? {
        guard let image = await CoverImageCache.shared.image(for: url), !Task.isCancelled else { return nil }
        return CoverColorExtractor.extractPalette(from: image)
    }
}
