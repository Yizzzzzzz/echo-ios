import Combine
import OSLog
import UIKit

@MainActor
final class PlayerBackdropRenderState: ObservableObject {
    struct Request: Equatable {
        let mode: PlayerBackdrop
        let url: URL?
        let blur: Double

        @MainActor
        static func current(_ store: BackgroundSettingsStore, url: URL?) -> Self {
            Self(mode: store.backdrop, url: url, blur: store.coverBlurAmount)
        }
    }

    private static let log = Logger(subsystem: "com.kangkang.echo", category: "PlayerBackdrop")
    private var generation = 0
    private var requested: Request?
    private var coverArrived = false
    private(set) var failed: Request?
    @Published private var rendered: (key: Request, image: UIImage)?
    private let cached: (URL, Double) -> UIImage?
    private let load: @MainActor (URL, Double) async -> UIImage?
    private let retryDelays: [Duration]

    init(cached: @escaping (URL, Double) -> UIImage? = PlayerBackdropImageCache.shared.memoryImage,
         load: @escaping @MainActor (URL, Double) async -> UIImage? = { url, blur in
             await PlayerBackdropImageCache.shared.blurredImage(for: url, blurAmount: blur)
         },
         retryDelays: [Duration] = [.milliseconds(250), .seconds(1)]) {
        self.cached = cached
        self.load = load
        self.retryDelays = retryDelays
    }

    // The view may draw before its task starts. Always validate against the
    // incoming request, even when the previous task hasn't been cancelled yet.
    func image(for key: Request) -> UIImage? {
        guard key.mode == .blur, let url = key.url else { return nil }
        if let rendered, rendered.key == key { return rendered.image }
        return cached(url, key.blur)
    }

    // A foreground cover load can finish while the last failed attempt is
    // returning. Handle that race here, without restarting a successful load.
    func coverDidLoad(_ url: URL, for key: Request) -> Bool {
        guard key.mode == .blur, key.url == url, requested == key else { return false }
        if failed == key {
            failed = nil
            return true
        }
        coverArrived = true
        return false
    }

    func render(_ key: Request) async {
        guard !Task.isCancelled else { return }
        generation &+= 1
        let token = generation
        requested = key
        failed = nil
        if let rendered, rendered.key.url != key.url { self.rendered = nil }
        Self.log.debug("mode=\(key.mode.rawValue, privacy: .public) generation=\(token)")
        guard key.mode == .blur, let url = key.url else { return }
        if let hit = image(for: key) {
            rendered = (key, hit)
            Self.log.debug("cache hit layer=blur")
            return
        }
        Self.log.debug("cache miss layer=gradient")
        // Allow at most one additional attempt on a concurrent cover notification.
        for attempt in 0...(retryDelays.count + 1) {
            if attempt > retryDelays.count {
                guard coverArrived else { break }
            } else if attempt > 0 {
                do { try await Task.sleep(for: retryDelays[attempt - 1]) }
                catch { Self.log.debug("retry cancelled"); return }
            }
            guard !Task.isCancelled, token == generation else { return }
            coverArrived = false
            let start = ProcessInfo.processInfo.systemUptime
            let result = await load(url, key.blur)
            guard !Task.isCancelled, token == generation, requested == key else {
                Self.log.debug("render cancelled or superseded")
                return
            }
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            Self.log.debug("attempt=\(attempt) elapsedMs=\(ms)")
            if let result {
                rendered = (key, result)
                Self.log.debug("layer=blur")
                return
            }
        }
        failed = key
        Self.log.debug("retry exhausted layer=gradient")
    }
}
