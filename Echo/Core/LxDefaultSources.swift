import Foundation

struct LxDefaultSource: Equatable, Sendable {
    let slug: String
    let url: String
}

enum LxDefaultSources {
    private static let baseURL =
        "https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main"

    static let all: [LxDefaultSource] = [
        "changqing",
        "feichangdao",
        "fish",
        "flower",
        "grass",
        "helloworld",
        "huanyin",
        "huibq",
        "hyw",
        "jiexiang",
        "juhe",
        "qdy",
        "qingliang",
        "suyin",
        "xinghai",
        "xinglan",
        "yuningxi"
    ].map { slug in
        LxDefaultSource(slug: slug, url: "\(baseURL)/\(slug)/latest.js")
    }

    static let urls: Set<String> = Set(all.map(\.url))

    static func isDefaultURL(_ url: String?) -> Bool {
        guard let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return false
        }
        return urls.contains(trimmed)
    }

    static func pendingDefaultSources(
        defaults: [LxDefaultSource] = all,
        handledURLs: Set<String>,
        existingScripts: [LxScript]
    ) -> [LxDefaultSource] {
        let existingURLs = Set(
            existingScripts.compactMap { $0.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        return defaults.filter { !handledURLs.contains($0.url) && !existingURLs.contains($0.url) }
    }

    static func alreadyPresentDefaultURLs(
        defaults: [LxDefaultSource] = all,
        handledURLs: Set<String>,
        existingScripts: [LxScript]
    ) -> [String] {
        let existingURLs = Set(
            existingScripts.compactMap { $0.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        return defaults
            .filter { existingURLs.contains($0.url) && !handledURLs.contains($0.url) }
            .map(\.url)
    }
}
