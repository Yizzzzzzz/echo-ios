import Foundation

func gdMatches(title: String, artist: String, name: String, singers: [String]) -> Bool {
    func fold(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.lowercased() }
    func normalize(_ text: String) -> String {
        fold(text).replacingOccurrences(of: #"[\s\p{Z}\p{P}]+"#, with: "", options: .regularExpression)
    }
    func artists(_ text: String) -> [String] {
        fold(text).components(separatedBy: CharacterSet(charactersIn: "/、,&;")).map(normalize).filter { !$0.isEmpty }
    }
    func markers(_ text: String) -> Set<String> {
        let input = fold(text)
        let pattern = #"(?<![a-z])(?:live|cover|remix|mix|dj|instrumental|karaoke|demo|acoustic)(?![a-z])|伴奏|翻唱|现场|現場|翻自|原唱|改编|改編|纯音乐|加速|降调|升调"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return Set(regex.matches(in: input, range: NSRange(input.startIndex..., in: input)).map {
            (input as NSString).substring(with: $0.range)
        })
    }
    let wanted = normalize(title), expected = artists(artist)
    guard !wanted.isEmpty, wanted == normalize(name), !expected.isEmpty,
          expected.sorted() == singers.flatMap(artists).sorted(),
          markers(name).isSubset(of: markers(title)) else { return false }
    let allowed = markers(title).union(markers(artist))
    return singers.allSatisfy { markers($0).isSubset(of: allowed) }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor GdMusic {
    static let shared = GdMusic()
    static let attribution = "由 GD音乐台（music.gdstudio.xyz）提供"
    private static let key = "echo.gd.enabled"
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            if !newValue { Task { await shared.cancelDisabledRequests() } }
        }
    }
    private var enabled: Bool { Self.isEnabled }
    private var times = [TimeInterval]()
    private var session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    private var wifiOnlySession = GdMusic.makeWifiOnlySession()

    private static func makeWifiOnlySession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private func cancelDisabledRequests() {
        if !enabled {
            session.invalidateAndCancel()
            session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
            wifiOnlySession.invalidateAndCancel()
            wifiOnlySession = Self.makeWifiOnlySession()
        }
    }

    private func request(_ params: [String: String]) async throws -> Data {
        try Task.checkCancellation()
        let now = ProcessInfo.processInfo.systemUptime
        times.removeAll { now - $0 >= 60 }
        guard enabled, times.count < 10, times.filter({ now - $0 < 10 }).count < 5,
              let url = URL(string: "https://music-api.gdstudio.xyz/api.php?" + query(params)) else {
            throw URLError(.resourceUnavailable)
        }
        times.append(now)
        let allowsCellular = PrefetchNetworkPolicy.allowsCellularAccess
        var urlRequest = URLRequest(url: url, timeoutInterval: 6)
        urlRequest.allowsCellularAccess = allowsCellular
        let activeSession = allowsCellular ? session : wifiOnlySession
        let (data, response) = try await activeSession.data(for: urlRequest)
        guard enabled, let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func lookup(_ song: Song, _ source: String) async throws -> ResolvedAudio? {
        let bytes = try await request(["types":"search", "source":source, "count":"10", "pages":"1",
                                       "name":song.title + " " + song.artist])
        let rows = try JSONSerialization.jsonObject(with: bytes) as? [JSONObject] ?? []
        var selected: String?
        for row in rows where row.string("source") == source && !row.string("id").isEmpty {
            guard let singers = row["artist"] as? [String],
                  gdMatches(title: song.title, artist: song.artist, name: row.string("name"), singers: singers) else { continue }
            if row.string("name") == song.title && singers.joined(separator: "/") == song.artist {
                selected = row.string("id")
                break
            }
            if selected == nil { selected = row.string("id") }
        }
        guard let selected else { return nil }
        let data = try await request(["types":"url", "source":source, "id":selected, "br":"320"])
        guard let result = try JSONSerialization.jsonObject(with: data) as? JSONObject,
              let url = playableURL(result.string("url")) else { return nil }
        return ResolvedAudio(
            url: url,
            sourceName: "GD音乐台",
            playbackSource: PlaybackSource(kind: .gd, platform: source, trackId: selected)
        )
    }

    func resolve(
        _ song: Song,
        excluding attempts: PlaybackAttempts = .init(),
        validator: (@Sendable (ResolvedAudio) async -> ResolvedAudio?)? = nil
    ) async -> ResolvedAudio? {
        guard enabled, !song.title.isEmpty, !song.artist.isEmpty else { return nil }
        return await withTaskGroup(of: ResolvedAudio?.self) { group in
            defer { group.cancelAll() }
            var remaining = 0
            for source in ["netease","joox"] {
                let id = "gd:" + source
                guard !attempts.candidates.contains(id) else { continue }
                remaining += 1
                group.addTask {
                    guard let accepted = attempts.accept(try? await self.lookup(song, source), id: id) else {
                        return nil
                    }
                    if let validator {
                        return await validator(accepted)
                    }
                    return accepted
                }
            }
            guard remaining > 0 else { return nil }
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            for await result in group {
                if let result { return enabled ? result : nil }
                remaining -= 1
                if remaining == 0 || ContinuousClock.now >= deadline { break }
            }
            return nil
        }
    }
}
