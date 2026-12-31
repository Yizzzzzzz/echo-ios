import Foundation

/// 125 下载文件名模板与旁挂/嵌入歌词设置
enum DownloadNamingSettings {
    static let templateKey = "echo.download.filenameTemplate"
    static let sidecarLyricsKey = "echo.download.sidecarLyrics"
    static let embedLyricsKey = "echo.download.embedLyrics"

    static let defaultTemplate = "{title}-{artist}"

    static var filenameTemplate: String {
        get {
            if let value = UserDefaults.standard.string(forKey: templateKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
            return defaultTemplate
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? defaultTemplate : trimmed, forKey: templateKey)
        }
    }

    static var saveSidecarLyrics: Bool {
        get { UserDefaults.standard.object(forKey: sidecarLyricsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: sidecarLyricsKey) }
    }

    static var embedLyrics: Bool {
        get { UserDefaults.standard.object(forKey: embedLyricsKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: embedLyricsKey) }
    }

    /// 渲染安全文件名（不含扩展名）
    static func renderBaseFilename(template: String = filenameTemplate, song: Song) -> String {
        let raw = template
            .replacingOccurrences(of: "{title}", with: song.title)
            .replacingOccurrences(of: "{标题}", with: song.title)
            .replacingOccurrences(of: "{artist}", with: song.artist)
            .replacingOccurrences(of: "{歌手}", with: song.artist)
            .replacingOccurrences(of: "{album}", with: song.album ?? "")
            .replacingOccurrences(of: "{专辑}", with: song.album ?? "")
            .replacingOccurrences(of: "{platform}", with: song.platform.displayName)
            .replacingOccurrences(of: "{平台}", with: song.platform.displayName)
        let sanitized = sanitize(raw)
        return sanitized.isEmpty ? CacheStore.safeFilename(songId: song.id, ext: "") : sanitized
    }

    static func sanitize(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if cleaned.count > 120 {
            return String(cleaned.prefix(120))
        }
        return cleaned
    }
}
