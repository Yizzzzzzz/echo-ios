import Combine
import Foundation

/// 030 远程歌单本地镜像模型与 JSON 持久化
struct RemotePlaylistMirror: Identifiable, Codable, Equatable {
    let id: UUID
    let sourceId: String
    var name: String
    let platform: Platform
    let coverURL: URL?
    let snapshotAt: Date
    let songs: [Song]
}

@MainActor
final class RemotePlaylistMirrorStore: ObservableObject {
    static let shared = RemotePlaylistMirrorStore()

    @Published private(set) var mirrors: [RemotePlaylistMirror] = []
    @Published var lastError: String?

    private let fileURL: URL

    init(directory: URL? = nil) {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = directory ?? support.appendingPathComponent("Echo", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("remote_playlist_mirrors.json")
        load()
    }

    @discardableResult
    func saveMirror(sourceId: String, name: String, platform: Platform, coverURL: URL?, songs: [Song]) -> RemotePlaylistMirror {
        let mirror = RemotePlaylistMirror(
            id: UUID(),
            sourceId: sourceId,
            name: name,
            platform: platform,
            coverURL: coverURL ?? songs.first?.coverURL,
            snapshotAt: Date(),
            songs: songs
        )
        // Replace existing mirror for the same sourceId + platform, or prepend new.
        mirrors.removeAll { $0.sourceId == sourceId && $0.platform == platform }
        mirrors.insert(mirror, at: 0)
        persist()
        return mirror
    }

    func deleteMirror(id: UUID) {
        mirrors.removeAll { $0.id == id }
        persist()
    }

    func mirrors(for platform: Platform?) -> [RemotePlaylistMirror] {
        guard let platform else { return mirrors }
        return mirrors.filter { $0.platform == platform }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            mirrors = try JSONDecoder().decode([RemotePlaylistMirror].self, from: data)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(mirrors)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            lastError = error.localizedDescription
        }
    }
}
