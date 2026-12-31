import Combine
import CoreImage
import OSLog
import Foundation
import SwiftUI
import UIKit

// A single persisted value prevents intermediate combinations during toggle changes.
enum PlayerBackdrop: String {
    case off, blur, dynamic, reactive

    static let key = "echo.bg.playerBackdrop.v2"

    static func restore(from defaults: UserDefaults) -> Self {
        if let raw = defaults.string(forKey: key), let mode = Self(rawValue: raw) { return mode }
        // Ignore both legacy switches once, including an explicit old false.
        defaults.set(Self.blur.rawValue, forKey: key)
        return .blur
    }

    var blurEnabled: Bool {
        get { self == .blur }
        set { if newValue { self = .blur } else if self == .blur { self = .off } }
    }

    var dynamicEnabled: Bool {
        get { self == .dynamic || self == .reactive }
        set {
            if newValue && self != .reactive { self = .dynamic }
            if !newValue && dynamicEnabled { self = .off }
        }
    }

    var reactiveEnabled: Bool {
        get { self == .reactive }
        set { if newValue { self = .reactive } else if self == .reactive { self = .dynamic } }
    }
}

enum CustomBackgroundContentMode: String { case fill, fitBlurred }
enum BackgroundFocus: String { case center, top, bottom }

@MainActor
final class BackgroundSettingsStore: ObservableObject {
    static let shared = BackgroundSettingsStore()

    private enum Keys {
        static let opacity = "echo.bg.opacity"
        static let blurRadius = "echo.bg.blurRadius"
        static let dimming = "echo.bg.dimming"
        static let amount = "echo.bg.coverBlur.amount"
        static let darken = "echo.bg.coverBlur.darken"
    }

    static func strength(_ defaults: UserDefaults) -> Double {
        let marker = Keys.amount + ".v2Migrated"
        let old = defaults.object(forKey: Keys.amount) as? Double
        let value = old.map { defaults.bool(forKey: marker) ? $0 : $0 / 2 } ?? 50
        let result = min(100, max(0, value.rounded()))
        defaults.set(result, forKey: Keys.amount)
        defaults.set(true, forKey: marker)
        return result
    }

    @Published var contentMode: CustomBackgroundContentMode {
        didSet { defaults.set(contentMode.rawValue, forKey: "echo.bg.contentMode") }
    }
    @Published var focus: BackgroundFocus {
        didSet { defaults.set(focus.rawValue, forKey: "echo.bg.alignment") }
    }
    @Published private(set) var edgeImage: UIImage?
    @Published var opacity: Double {
        didSet { defaults.set(opacity, forKey: Keys.opacity) }
    }
    @Published var blurRadius: Double {
        didSet { defaults.set(blurRadius, forKey: Keys.blurRadius) }
    }
    @Published var dimming: Double {
        didSet { defaults.set(dimming, forKey: Keys.dimming) }
    }
    @Published var backdrop: PlayerBackdrop {
        didSet { defaults.set(backdrop.rawValue, forKey: PlayerBackdrop.key) }
    }
    @Published var coverBlurAmount: Double {
        didSet {
            let value = min(100, max(0, coverBlurAmount.rounded()))
            if value != coverBlurAmount { coverBlurAmount = value }
            defaults.set(value, forKey: Keys.amount)
        }
    }
    @Published var coverBlurDarken: Double {
        didSet { defaults.set(coverBlurDarken, forKey: Keys.darken) }
    }
    @Published private(set) var customImage: UIImage? {
        didSet {
            edgeImage = nil
            guard let image = customImage else { return }
            Task { [weak self] in
                let result = await PlayerBackdropImageCache.shared.edges(image)
                if self?.customImage === image { self?.edgeImage = result }
            }
        }
    }

    private let imageURL: URL
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        contentMode = CustomBackgroundContentMode(rawValue: defaults.string(forKey: "echo.bg.contentMode") ?? "") ?? .fill
        focus = BackgroundFocus(rawValue: defaults.string(forKey: "echo.bg.alignment") ?? "") ?? .center
        self.opacity = defaults.object(forKey: Keys.opacity) as? Double ?? 0.6
        self.blurRadius = defaults.object(forKey: Keys.blurRadius) as? Double ?? 12
        self.dimming = defaults.object(forKey: Keys.dimming) as? Double ?? 0.25
        self.backdrop = PlayerBackdrop.restore(from: defaults)
        self.coverBlurAmount = Self.strength(defaults)
        self.coverBlurDarken = min(0.8, max(0, defaults.object(forKey: Keys.darken) as? Double ?? 0.2))

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = directory ?? docs.appendingPathComponent("EchoBackground", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.imageURL = dir.appendingPathComponent("custom_background.jpg")
        loadSavedImage()
    }

    func saveCustomImageData(_ data: Data) {
        guard let rawImage = UIImage(data: data) else { return }
        let downsampled = Self.downsample(rawImage, maxDimension: 1600)
        guard let jpeg = downsampled.jpegData(compressionQuality: 0.82) else { return }
        try? jpeg.write(to: imageURL, options: .atomic)
        customImage = downsampled
    }

    func removeCustomImage() {
        try? FileManager.default.removeItem(at: imageURL)
        customImage = nil
    }

    func restoreDefaults() {
        removeCustomImage()
        opacity = 0.6
        blurRadius = 12
        dimming = 0.25
        backdrop = .blur
        contentMode = .fill
        focus = .center
        coverBlurAmount = 50
        coverBlurDarken = 0.2
    }

    private func loadSavedImage() {
        guard FileManager.default.fileExists(atPath: imageURL.path),
              let data = try? Data(contentsOf: imageURL),
              let image = UIImage(data: data) else {
            customImage = nil
            return
        }
        customImage = image
    }

    private static func downsample(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let targetSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

/// 播放页模糊背景离线预渲染缓存：在后台线程完成降采样 + CoreImage 高斯模糊，
/// 播放器展开/收起过渡及静止态直接单次贴图，消除实时大半径 `.blur` GPU 卡顿。
final class PlayerBackdropImageCache: @unchecked Sendable {
    static let shared = PlayerBackdropImageCache()

    private let memory = NSCache<NSString, UIImage>()
    private let renderQueue = DispatchQueue(label: "echo.player.backdrop.render", qos: .userInitiated)
    // 仅在串行 renderQueue 首次渲染时创建，避免主线程初始化 GPU 上下文。
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let inflightLock = NSLock()
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        memory.countLimit = 24
        memory.totalCostLimit = 24 * 1024 * 1024
    }

    private func cacheKey(url: URL, blurAmount: Double) -> String {
        "\(url.absoluteString)|b\(Int(blurAmount.rounded()))"
    }

    static func radius(_ amount: Double) -> CGFloat {
        min(28, max(0, CGFloat(amount.rounded()) * 0.28))
    }

    func edges(_ source: UIImage) async -> UIImage? {
        await withCheckedContinuation { continuation in
            renderQueue.async {
                continuation.resume(returning: self.renderBlurredBackdrop(source: source, blurAmount: 70))
            }
        }
    }

    func memoryImage(for url: URL, blurAmount: Double) -> UIImage? {
        let key = cacheKey(url: url, blurAmount: blurAmount) as NSString
        return memory.object(forKey: key)
    }

    func prewarm(url: URL?, blurAmount: Double) {
        guard let url else { return }
        if memoryImage(for: url, blurAmount: blurAmount) != nil { return }
        Task.detached(priority: .utility) {
            _ = await self.blurredImage(for: url, blurAmount: blurAmount)
        }
    }

    func blurredImage(for url: URL, blurAmount: Double) async -> UIImage? {
        let key = cacheKey(url: url, blurAmount: blurAmount)
        if let hit = memory.object(forKey: key as NSString) {
            return hit
        }

        let task: Task<UIImage?, Never> = inflightLock.withLock {
            if let existing = inflight[key] {
                return existing
            }
            let created = Task<UIImage?, Never> { [weak self] in
                guard let self else { return nil }
                defer {
                    _ = self.inflightLock.withLock {
                        self.inflight.removeValue(forKey: key)
                    }
                }
                let logger = Logger(subsystem: "com.kangkang.echo", category: "PlayerBackdrop")
                guard let source = await CoverImageCache.shared.image(for: url), !Task.isCancelled else {
                    logger.debug("cover unavailable")
                    return nil
                }
                logger.debug("cover ready")
                let rendered: UIImage? = await withCheckedContinuation { continuation in
                    self.renderQueue.async {
                        let image = self.renderBlurredBackdrop(
                            source: source,
                            blurAmount: blurAmount
                        )
                        continuation.resume(returning: image)
                    }
                }
                if let rendered {
                    let rawCost = rendered.size.width * rendered.size.height * rendered.scale * rendered.scale * 4
                    let cost = (rawCost.isFinite && rawCost > 0) ? (Int(exactly: rawCost.rounded(.towardZero)) ?? (24 * 1024 * 1024)) : 1
                    self.memory.setObject(rendered, forKey: key as NSString, cost: max(1, cost))
                }
                return rendered
            }
            inflight[key] = created
            return created
        }
        return await task.value
    }

    private func renderBlurredBackdrop(
        source: UIImage,
        blurAmount: Double
    ) -> UIImage? {
        let maxSide: CGFloat = 220
        let size = source.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(size.width, size.height))
        let targetSize = CGSize(
            width: max(32, (size.width * scale).rounded()),
            height: max(32, (size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let downsampled = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let cgSource = downsampled.cgImage else { return nil }
        let inputImage = CIImage(cgImage: cgSource)
        let radius = Self.radius(blurAmount)
        let outputCI: CIImage
        if radius > 0.05 {
            guard let clampFilter = CIFilter(name: "CIAffineClamp"),
                  let blurFilter = CIFilter(name: "CIGaussianBlur") else { return nil }
            clampFilter.setValue(inputImage, forKey: kCIInputImageKey)
            clampFilter.setValue(NSValue(cgAffineTransform: .identity), forKey: kCIInputTransformKey)
            blurFilter.setValue(clampFilter.outputImage ?? inputImage, forKey: kCIInputImageKey)
            blurFilter.setValue(radius, forKey: kCIInputRadiusKey)
            guard let blurred = blurFilter.outputImage else { return nil }
            outputCI = blurred.cropped(to: inputImage.extent)
        } else {
            outputCI = inputImage
        }

        guard let blurredCG = ciContext.createCGImage(outputCI, from: inputImage.extent) else {
            return nil
        }
        let blurredUI = UIImage(cgImage: blurredCG, scale: 1, orientation: .up)
        return blurredUI.preparingForDisplay() ?? blurredUI
    }
}
