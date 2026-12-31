import Foundation

typealias NlaProgress = @Sendable (String) -> Void

/// 每次请求独立使用临时下载任务。体积未知时也按实际写入字节数中止。
private final class NlaDownloadMonitor: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int64
    let update: NlaProgress
    private let lock = NSLock()
    private var overflow = false
    var exceeded: Bool { lock.withLock { overflow } }

    init(limit: Int64, update: @escaping NlaProgress) {
        self.limit = limit
        self.update = update
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // download(for:delegate:) 由调用方接收临时文件。
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten written: Int64,
                    totalBytesExpectedToWrite total: Int64) {
        if written > limit || total > limit {
            lock.withLock { overflow = true }
            downloadTask.cancel()
        } else if total > 0 {
            update("\(min(100, written * 100 / total))%")
        } else {
            update(ByteCountFormatter.string(fromByteCount: written, countStyle: .file))
        }
    }
}

enum NlaDownload {
    static let audioLimit: Int64 = 80 * 1024 * 1024

    static func validate(_ response: HTTPURLResponse, size: Int64, limit: Int64) throws {
        guard response.statusCode == 200 || response.statusCode == 206 else {
            throw NlaError("下载失败（HTTP \(response.statusCode)）")
        }
        let mime = response.mimeType?.lowercased() ?? ""
        guard !mime.contains("mpegurl"), !mime.contains("dash+xml"), !mime.contains("text/html") else {
            throw NlaError("下载地址返回了流媒体清单或网页")
        }
        guard size > 0, size <= limit,
              response.expectedContentLength <= 0 || response.expectedContentLength == size else {
            throw NlaError("下载文件为空、过大或不完整")
        }
        if response.statusCode == 206 || response.value(forHTTPHeaderField: "Content-Range") != nil {
            guard response.value(forHTTPHeaderField: "Content-Range") == "bytes 0-\(size - 1)/\(size)" else {
                throw NlaError("只获取到部分文件，无法用于对齐")
            }
        }
    }

    static func identityRequest(_ request: URLRequest) -> URLRequest {
        // 临时音频和模型都按落盘大小校验，不能沿用音源的 gzip/br 请求头。
        var request = request
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    static func fetch(_ request: URLRequest, limit: Int64, progress: @escaping NlaProgress) async throws -> (URL, String?) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 180
        config.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let monitor = NlaDownloadMonitor(limit: limit, update: progress)
        do {
            let (temp, response) = try await session.download(for: identityRequest(request), delegate: monitor)
            do {
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse else { throw NlaError("下载响应无效") }
                let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                try validate(http, size: Int64(size), limit: limit)
                return (temp, http.mimeType)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                throw error
            }
        } catch {
            try Task.checkCancellation()
            if monitor.exceeded {
                throw NlaError(limit == audioLimit ? "音频超过临时对齐上限（80 MB）" : "文件超过清单标注大小")
            }
            throw error
        }
    }

    static func models(base: String, storage: NlaStorage, progress: @escaping NlaProgress) async throws {
        let resolvedBase = NlaArtifact.migratedBase(base)
        for (index, spec) in NlaArtifact.required.enumerated() {
            try Task.checkCancellation()
            if (try? spec.verify(storage.file(spec))) != nil { continue }
            let label = "正在下载（\(index + 1)/\(NlaArtifact.required.count)）\(spec.file)"
            progress(label)
            var request = URLRequest(url: try spec.url(base: resolvedBase))
            request.setValue("Echo/\(UpdateCheckService.currentAppVersion) (iOS; NlaModelStore)", forHTTPHeaderField: "User-Agent")
            let (temp, _) = try await fetch(request, limit: Int64(spec.size)) { progress(label + " " + $0) }
            defer { try? FileManager.default.removeItem(at: temp) }
            progress("正在校验 \(spec.file)…")
            try storage.install(temp, spec: spec)
        }
        try storage.verify()
    }
}
