import Foundation

/// 108 歌曲分享链接生成（严格对齐安卓 SongShareHelp.kt）
enum SongShareHelper {
    /// 返回公开曲目链接；拼不出的平台返回 nil（仅分享文本「歌名 - 歌手」）。
    static func publicURL(for song: Song) -> URL? {
        switch song.platform {
        case .netease:
            let id = song.platformId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, Int64(id) != nil else { return nil }
            return URL(string: "https://music.163.com/#/song?id=\(id)")
        case .bilibili:
            let suffix = song.biliPage.flatMap { $0 > 1 ? "?p=\($0)" : nil } ?? ""
            let rawBvid = song.raw["bvid"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = (rawBvid?.isEmpty == false ? rawBvid : nil)
                ?? song.platformId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { return nil }
            if candidate.uppercased().hasPrefix("BV") {
                return URL(string: "https://www.bilibili.com/video/\(candidate)\(suffix)")
            }
            if let aid = Int64(candidate), aid > 0 {
                return URL(string: "https://www.bilibili.com/video/av\(aid)\(suffix)")
            }
            return nil
        case .qq, .kugou, .kuwo, .migu, .ximalaya:
            // 安卓 SongShareHelp.kt 仅对网易云 / B站 / YouTube 拼公开链接，其余平台不编造 URL
            return nil
        }
    }

    static func shareText(for song: Song, displayTitle: String, displayArtist: String) -> String {
        let base = "\(displayTitle) - \(displayArtist)"
        if let url = publicURL(for: song) {
            return "\(base)\n\(url.absoluteString)"
        }
        return base
    }
}
