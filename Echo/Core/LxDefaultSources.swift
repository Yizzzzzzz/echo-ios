import Foundation

struct LxDefaultSource: Equatable, Sendable {
    let slug: String
    let candidateURLs: [URL]
    var canonicalURL: String { candidateURLs[0].absoluteString }

    init(slug: String) {
        self.slug = slug
        candidateURLs = [
            "https://gitee.com/a269180/echo-public/raw/master/sources",
            "https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main",
            "https://fastly.jsdelivr.net/gh/pdone/lx-music-source@main",
            "https://raw.githubusercontent.com/pdone/lx-music-source/main"
        ].map { URL(string: "\($0)/\(slug)/latest.js")! }
    }
}

enum LxDefaultSources {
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
    ].map { LxDefaultSource(slug: $0) }

    // Only exact catalog links identify a default. A custom URL may share the same suffix.
    private static let slugsByURL = Dictionary(uniqueKeysWithValues: all.flatMap { source in
        source.candidateURLs.map { ($0.absoluteString, source.slug) }
    })

    static func slug(forURL url: String?) -> String? {
        guard let url else { return nil }
        return slugsByURL[url.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    static func isDefaultURL(_ url: String?) -> Bool {
        slug(forURL: url) != nil
    }

    static func pendingDefaultSources(
        defaults: [LxDefaultSource] = all,
        deletedSlugs: Set<String>,
        skippedSlugs: Set<String>,
        existingScripts: [LxScript]
    ) -> [LxDefaultSource] {
        missingDefaultSourcesForRestore(defaults: defaults, existingScripts: existingScripts)
            .filter { !deletedSlugs.contains($0.slug) && !skippedSlugs.contains($0.slug) }
    }

    static func missingDefaultSourcesForRestore(
        defaults: [LxDefaultSource] = all,
        existingScripts: [LxScript]
    ) -> [LxDefaultSource] {
        let present = Set(existingScripts.compactMap { slug(forURL: $0.sourceURL) })
        return defaults.filter { !present.contains($0.slug) }
    }

    static func migrateLegacyHandledURLs(
        _ handledURLs: Set<String>,
        existingScripts: [LxScript],
        storeDecodeFailed: Bool
    ) -> Set<String> {
        guard !storeDecodeFailed else { return [] }
        let handled = Set(handledURLs.compactMap { slug(forURL: $0) })
        return handled.subtracting(existingScripts.compactMap { slug(forURL: $0.sourceURL) })
    }
}
