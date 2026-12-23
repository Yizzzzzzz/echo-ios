import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class BackgroundSettingsStore: ObservableObject {
    static let shared = BackgroundSettingsStore()

    private enum Keys {
        static let opacity = "echo.bg.opacity"
        static let blurRadius = "echo.bg.blurRadius"
        static let dimming = "echo.bg.dimming"
        static let playerCoverBlur = "echo.bg.playerCoverBlur"
        static let dynamicBackground = "echo.bg.dynamic"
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
    @Published var playerCoverBlurEnabled: Bool {
        didSet { UserDefaults.standard.set(playerCoverBlurEnabled, forKey: Keys.playerCoverBlur) }
    }
    @Published var dynamicBackgroundEnabled: Bool {
        didSet { UserDefaults.standard.set(dynamicBackgroundEnabled, forKey: Keys.dynamicBackground) }
    }
    @Published private(set) var customImage: UIImage?

    private let imageURL: URL

    init() {
        let defaults = UserDefaults.standard
        self.opacity = defaults.object(forKey: Keys.opacity) as? Double ?? 0.35
        self.blurRadius = defaults.object(forKey: Keys.blurRadius) as? Double ?? 12
        self.dimming = defaults.object(forKey: Keys.dimming) as? Double ?? 0.25
        self.playerCoverBlurEnabled = defaults.bool(forKey: Keys.playerCoverBlur)
        self.dynamicBackgroundEnabled = defaults.bool(forKey: Keys.dynamicBackground)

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
        opacity = 0.35
        blurRadius = 12
        dimming = 0.25
        playerCoverBlurEnabled = false
        dynamicBackgroundEnabled = false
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
