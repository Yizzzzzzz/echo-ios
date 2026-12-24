import Combine
import Foundation

@MainActor
final class CoverUrlMappingStore: ObservableObject {
    static let shared = CoverUrlMappingStore()

    @Published private(set) var mappings: [String: String] = [:]
    private let fileURL: URL

    init(directory: URL? = nil) {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        fileURL = dir.appendingPathComponent("cover_url_mappings.json")
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
    }

    var count: Int { mappings.count }

    func set(url: URL, for songId: String) {
        let str = url.absoluteString
        guard !songId.isEmpty, !str.isEmpty else { return }
        if mappings[songId] != str {
            mappings[songId] = str
            save()
        }
    }

    func remove(for songId: String) {
        guard mappings.removeValue(forKey: songId) != nil else { return }
        save()
    }

    func url(for songId: String) -> URL? {
        guard let str = mappings[songId] else { return nil }
        return URL(string: str)
    }

    func resolvedURL(for song: Song) -> URL? {
        url(for: song.id) ?? song.coverURL
    }

    func merge(_ incoming: [String: String]) {
        guard !incoming.isEmpty else { return }
        var changed = false
        for (songId, urlString) in incoming {
            guard !songId.isEmpty, !urlString.isEmpty, URL(string: urlString) != nil else { continue }
            if mappings[songId] != urlString {
                mappings[songId] = urlString
                changed = true
            }
        }
        if changed {
            save()
        }
    }

    func exportMappings() -> [String: String] {
        mappings
    }

    func clear() {
        mappings.removeAll()
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        mappings = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(mappings) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
