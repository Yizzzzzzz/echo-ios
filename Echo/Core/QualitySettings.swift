import Foundation

enum AudioQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard = "128k"
    case high = "320k"
    case lossless = "flac"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "标准 (128k)"
        case .high: return "高品 (320k)"
        case .lossless: return "无损 (FLAC)"
        }
    }

    /// NetEase public player API `br` parameter.
    var neteaseBitrate: Int {
        switch self {
        case .standard: return 128000
        case .high: return 320000
        case .lossless: return 999000
        }
    }

    /// Kugou `(quality, rawField)` candidates in descending preference order.
    var kugouCandidates: [(quality: String, field: String)] {
        switch self {
        case .lossless:
            return [("flac", "sqhash"), ("320", "320hash"), ("128", "hash")]
        case .high:
            return [("320", "320hash"), ("128", "hash")]
        case .standard:
            return [("128", "hash")]
        }
    }

    static func from(raw: String) -> AudioQuality {
        AudioQuality(rawValue: raw.lowercased()) ?? .high
    }
}

enum QualitySettings {
    static let playQualityKey = "echo.quality.play"
    static let downloadQualityKey = "echo.quality.download"

    static var playQuality: AudioQuality {
        get {
            AudioQuality(rawValue: UserDefaults.standard.string(forKey: playQualityKey) ?? "") ?? .high
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: playQualityKey)
        }
    }

    static var downloadQuality: AudioQuality {
        get {
            AudioQuality(rawValue: UserDefaults.standard.string(forKey: downloadQualityKey) ?? "") ?? .high
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: downloadQualityKey)
        }
    }
}
