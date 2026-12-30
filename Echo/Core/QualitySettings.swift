import Foundation
import Network
import Combine

@MainActor
final class NetworkPathObserver: ObservableObject {
    static let shared = NetworkPathObserver()

    @Published private(set) var isCellularOnly: Bool = false
    @Published private(set) var isOnWifi: Bool = false
    @Published private(set) var isConnected: Bool = true

    /// An empty snapshot is distinct from a monitor that hasn't started yet.
    private(set) var lanInterfaces: [(name: String, type: String)]?
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "echo.network.path.observer")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let cellularOnly = connected && path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            let onWifi = connected && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let lan = path.availableInterfaces.filter { $0.type == .wifi || $0.type == .wiredEthernet }
                self.lanInterfaces = lan.sorted {
                    path.usesInterfaceType($0.type) && !path.usesInterfaceType($1.type)
                }.map { ($0.name, $0.type == .wifi ? "Wi-Fi" : "Ethernet") }
                if self.isConnected != connected {
                    self.isConnected = connected
                }
                if self.isCellularOnly != cellularOnly {
                    self.isCellularOnly = cellularOnly
                }
                if self.isOnWifi != onWifi {
                    self.isOnWifi = onWifi
                }
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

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

    /// 059 移动网络自动降一档
    var downgraded: AudioQuality {
        switch self {
        case .lossless: return .high
        case .high: return .standard
        case .standard: return .standard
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
    static let cellularDowngradeKey = "echo.quality.cellularDowngrade"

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

    static var cellularDowngradeEnabled: Bool {
        get { UserDefaults.standard.object(forKey: cellularDowngradeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: cellularDowngradeKey) }
    }

    static func effectivePlayQuality(isCellularOnly: Bool) -> AudioQuality {
        let base = playQuality
        if cellularDowngradeEnabled && isCellularOnly {
            return base.downgraded
        }
        return base
    }
}
