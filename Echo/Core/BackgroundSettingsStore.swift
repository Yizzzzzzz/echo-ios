import Combine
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

    @Published var opacity: Double {
        didSet { UserDefaults.standard.set(opacity, forKey: Keys.opacity) }
    }
    @Published var blurRadius: Double {
        didSet { UserDefaults.standard.set(blurRadius, forKey: Keys.blurRadius) }
    }
    @Published var dimming: Double {
        didSet { UserDefaults.standard.set(dimming, forKey: Keys.dimming) }
    }
    @Published var backdrop: PlayerBackdrop {
        didSet { UserDefaults.standard.set(backdrop.rawValue, forKey: PlayerBackdrop.key) }
    }
    @Published var coverBlurAmount: Double {
        didSet { UserDefaults.standard.set(coverBlurAmount, forKey: Keys.amount) }
    }
    @Published var coverBlurDarken: Double {
        didSet { UserDefaults.standard.set(coverBlurDarken, forKey: Keys.darken) }
    }
    @Published private(set) var customImage: UIImage?

    private let imageURL: URL

    init() {
        let defaults = UserDefaults.standard
        self.opacity = defaults.object(forKey: Keys.opacity) as? Double ?? 0.6
        self.blurRadius = defaults.object(forKey: Keys.blurRadius) as? Double ?? 12
        self.dimming = defaults.object(forKey: Keys.dimming) as? Double ?? 0.25
        self.backdrop = PlayerBackdrop.restore(from: defaults)
        self.coverBlurAmount = min(500, max(0, defaults.object(forKey: Keys.amount) as? Double ?? 100))
        self.coverBlurDarken = min(0.8, max(0, defaults.object(forKey: Keys.darken) as? Double ?? 0.2))

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("EchoBackground", isDirectory: true)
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
        coverBlurAmount = 100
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
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
