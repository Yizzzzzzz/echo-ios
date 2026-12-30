import Foundation

struct LxDefaultSource: Equatable, Sendable {
    let slug: String
    let candidateURLs: [URL]
    var canonicalURL: String { "\(Self.bases[0])/\(slug)/latest.js" }

    static let bases = [
        "https://gitee.com/a269180/echo-public/raw/master/sources",
        "https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main",
        "https://fastly.jsdelivr.net/gh/pdone/lx-music-source@main",
        "https://raw.githubusercontent.com/pdone/lx-music-source/main"
    ]

    init(slug: String) {
        self.slug = slug
        candidateURLs = Self.bases.compactMap { URL(string: "\($0)/\(slug)/latest.js") }
    }
}

enum LxDefaultSources {
    static let fallback: [LxDefaultSource] = [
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

    typealias CatalogFetcher = @Sendable () async throws -> Data
    static let fetchCatalog: CatalogFetcher = {
        guard let url = URL(string: "https://gitee.com/api/v5/repos/a269180/echo-public/contents/sources?ref=master") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("Echo/iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func validSlug(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func catalog(slugs: [String]) -> [LxDefaultSource] {
        var seen = Set<String>()
        return slugs.filter { validSlug($0) && seen.insert($0).inserted }.map(LxDefaultSource.init)
    }

    static func parseCatalog(_ data: Data) -> [LxDefaultSource]? {
        struct Entry: Decodable {
            let type: String
            let name: String
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        let sources = catalog(slugs: entries.filter { $0.type == "dir" }.map(\.name))
        return sources.isEmpty ? nil : sources
    }

    // 只认完整仓库前缀和单层目录，拒绝同名自建链接、额外路径、转义、查询和片段。
    static func slug(forURL url: String?) -> String? {
        guard let link = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let base = LxDefaultSource.bases.first(where: { link.hasPrefix($0 + "/") }),
              link.hasSuffix("/latest.js") else { return nil }
        let name = String(link.dropFirst(base.count + 1).dropLast("/latest.js".count))
        return validSlug(name) ? name : nil
    }

    static func isDefaultURL(_ url: String?) -> Bool {
        slug(forURL: url) != nil
    }

    static func pendingDefaultSources(
        defaults: [LxDefaultSource] = fallback,
        deletedSlugs: Set<String>,
        skippedSlugs: Set<String>,
        existingScripts: [LxScript]
    ) -> [LxDefaultSource] {
        missingDefaultSourcesForRestore(defaults: defaults, existingScripts: existingScripts)
            .filter { !deletedSlugs.contains($0.slug) && !skippedSlugs.contains($0.slug) }
    }

    static func missingDefaultSourcesForRestore(
        defaults: [LxDefaultSource] = fallback,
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
