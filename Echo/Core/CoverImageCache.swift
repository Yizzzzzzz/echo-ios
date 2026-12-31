import Foundation
import SwiftUI
import UIKit
import CryptoKit

final class CoverImageCache: @unchecked Sendable {
    static let shared = CoverImageCache()
    static let didLoad = Notification.Name("EchoCoverImageDidLoad")

    let directory: URL
    private let memory = NSCache<NSString, UIImage>()
    private let requests = CoverRequests()
    private let ioQueue = DispatchQueue(label: "echo.cover.cache.io", qos: .utility)

    init(directory: URL? = nil) {
        let fm = FileManager.default
        let base = directory ?? (fm.urls(for: .cachesDirectory, in: .userDomainMask).first
                                 ?? fm.temporaryDirectory).appendingPathComponent("EchoCoverCache", isDirectory: true)
        self.directory = base
        memory.countLimit = 200
        memory.totalCostLimit = 64 * 1024 * 1024
    }

    static func cacheFilename(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(digest).img"
    }

    func fileURL(for url: URL) -> URL {
        directory.appendingPathComponent(Self.cacheFilename(for: url))
    }

    func memoryImage(for url: URL) -> UIImage? {
        memory.object(forKey: url.absoluteString as NSString)
    }

    func cachedImage(for url: URL) -> UIImage? {
        if let hit = memoryImage(for: url) {
            return hit
        }
        let file = url.isFileURL ? url : fileURL(for: url)
        guard let data = try? Data(contentsOf: file), let image = decoded(data) else { return nil }
        cacheInMemory(image, for: url)
        return image
    }

    private func decoded(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    @discardableResult
    func store(_ data: Data, for url: URL) -> UIImage? {
        guard let image = decoded(data) else { return nil }
        cacheInMemory(image, for: url)
        let dest = fileURL(for: url)
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dest, options: .atomic)
        return image
    }

    func image(for url: URL) async -> UIImage? {
        if let hit = memoryImage(for: url) {
            return hit
        }
        return await requests.image(for: url, cache: self)
    }

    fileprivate func fetch(_ url: URL) async -> UIImage? {
        let hit: UIImage? = await withCheckedContinuation { continuation in
            ioQueue.async { continuation.resume(returning: self.cachedImage(for: url)) }
        }
        if hit != nil || url.isFileURL { return hit }

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              !Task.isCancelled else {
            return nil
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        return await withCheckedContinuation { cont in
            ioQueue.async {
                let img = self.store(data, for: url)
                cont.resume(returning: img)
            }
        }
    }

    func totalSize() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return sum + size
        }
    }

    func clearAll() {
        memory.removeAllObjects()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files {
                try? fm.removeItem(at: file)
            }
        }
    }

    private func cacheInMemory(_ image: UIImage, for url: URL) {
        let rawCost = image.size.width * image.size.height * image.scale * image.scale * 4
        let cost = (rawCost.isFinite && rawCost > 0) ? (Int(exactly: rawCost.rounded(.towardZero)) ?? (64 * 1024 * 1024)) : 1
        memory.setObject(image, forKey: url.absoluteString as NSString, cost: max(1, cost))
        NotificationCenter.default.post(name: Self.didLoad, object: url)
    }
}

private actor CoverRequests {
    private var pending = [URL: Task<UIImage?, Never>]()

    func image(for url: URL, cache: CoverImageCache) async -> UIImage? {
        if let existing = pending[url] { return await existing.value }
        let task = Task { await cache.fetch(url) }
        pending[url] = task
        defer { pending[url] = nil }
        return await task.value
    }
}

struct CachedImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    private var activeImage: UIImage? {
        guard let url else { return nil }
        if loadedURL == url, let loadedImage {
            return loadedImage
        }
        return CoverImageCache.shared.memoryImage(for: url)
    }

    var body: some View {
        Group {
            if let image = activeImage {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if let hit = CoverImageCache.shared.memoryImage(for: url) {
                loadedImage = hit
                loadedURL = url
                return
            }
            let fetched = await CoverImageCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            loadedURL = url
        }
    }
}
