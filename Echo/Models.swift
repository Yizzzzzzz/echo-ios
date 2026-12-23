import Foundation

enum Platform: String, CaseIterable, Codable, Identifiable {
    case kugou, kuwo, netease, bilibili, migu, qq
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .kugou: return "酷狗"
        case .kuwo: return "酷我"
        case .netease: return "网易云"
        case .bilibili: return "哔哩哔哩"
        case .migu: return "咪咕"
        case .qq: return "QQ音乐"
        }
    }
    /// Android search order: 酷狗/酷我/网易云/哔哩哔哩/咪咕, others after.
    static let searchOrder: [Platform] = [.kugou, .kuwo, .netease, .bilibili, .migu, .qq]
}

struct Song: Identifiable, Codable, Equatable, Hashable {
    var id: String { "\(platform.rawValue):\(platformId)" }
    let platform: Platform
    let platformId: String
    let title: String
    let artist: String
    let album: String?
    let coverURL: URL?
    let duration: TimeInterval?
    /// Raw platform payload kept for LX script resolution (musicInfo).
    let raw: [String: String]
}

struct ResolvedAudio {
    let url: URL
    let sourceName: String
}
