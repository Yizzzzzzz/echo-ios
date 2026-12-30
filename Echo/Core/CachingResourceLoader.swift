import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// Progressive streaming & caching resource loader for AVURLAsset.
/// Streams remote audio into a `.part` file (with Range resume if partial data exists),
/// feeds AVPlayer from the local `.part` file as bytes arrive, and commits the completed
/// file to `CacheStore` upon completion.
final class CachingResourceLoaderDelegate: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let customSchemePrefix = "echo-cache-"

    /// 断点偏移与服务端声明长度相加前检查 Int64 边界。
    static func combinedLength(offset: Int64, count: Int64) -> Int64? {
        guard offset >= 0, count >= 0 else { return nil }
        let (total, overflow) = offset.addingReportingOverflow(count)
        return overflow ? nil : total
    }

    static func customURL(from originalURL: URL) -> URL? {
        guard let scheme = originalURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)
        comps?.scheme = customSchemePrefix + scheme
        return comps?.url
    }

    static func originalURL(from customURL: URL) -> URL? {
        guard let scheme = customURL.scheme?.lowercased(), scheme.hasPrefix(customSchemePrefix) else {
            return nil
        }
        var comps = URLComponents(url: customURL, resolvingAgainstBaseURL: false)
        comps?.scheme = String(scheme.dropFirst(customSchemePrefix.count))
        return comps?.url
    }

    private let originalURL: URL
    private let cacheKey: String
    private let headers: [String: String]
    private let partFileURL: URL
    private let queue = DispatchQueue(label: "echo.audio.resourceLoader")

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    // Keep the descriptor alive across CacheStore's atomic move and later seeks.
    private var readHandle: FileHandle?
    private var terminalError: Error?
    private var writeHandle: FileHandle?
    private var pendingRequests: [AVAssetResourceLoadingRequest] = []

    private var downloadedBytes: Int64 = 0
    private var expectedLength: Int64 = 0
    private var contentTypeUTI: String = UTType.mp3.identifier
    private var responseMIMEType: String?
    private var isCompleted = false
    private var isCancelled = false
    private var startedDownload = false
    private var cacheConfirmed: Bool
    private var cacheDiscarded = false
    private var cacheCommitted = false

    init(
        originalURL: URL,
        cacheKey: String,
        headers: [String: String],
        partFileURL: URL,
        requireCacheConfirmation: Bool = false
    ) {
        self.originalURL = originalURL
        self.cacheKey = cacheKey
        self.headers = headers
        self.partFileURL = partFileURL
        self.cacheConfirmed = !requireCacheConfirmation
        super.init()
    }

    deinit {
        try? writeHandle?.close()
        try? readHandle?.close()
    }

    /// Marks the stream eligible to commit into `CacheStore` (called once player-ready preview check passes).
    func confirmCacheEligible() {
        queue.async { [weak self] in
            guard let self, !self.isCancelled, !self.cacheDiscarded else { return }
            self.cacheConfirmed = true
            self.commitToCacheIfEligible()
        }
    }

    /// Rejects caching (e.g. preview/trial clip detected), deletes partial bytes, and cancels loading.
    func discardCacheAndCancel() {
        queue.async {
            self.cacheDiscarded = true
            self.cacheConfirmed = false
            self.cancelOnQueue()
            try? FileManager.default.removeItem(at: self.partFileURL)
        }
    }

    func cancel() {
        queue.async { self.cancelOnQueue() }
    }

    private func cancelOnQueue() {
        guard !isCancelled else { return }
        isCancelled = true
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        try? writeHandle?.close()
        writeHandle = nil
        try? readHandle?.close()
        readHandle = nil
        // A complete but unvalidated file cannot be resumed at EOF (HTTP 416).
        if isCompleted && !cacheCommitted {
            try? FileManager.default.removeItem(at: partFileURL)
        }
        for req in pendingRequests where !req.isFinished {
            req.finishLoading(with: URLError(.cancelled))
        }
        pendingRequests.removeAll()
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        queue.async { [weak self] in
            guard let self, !self.isCancelled else {
                loadingRequest.finishLoading(with: URLError(.cancelled))
                return
            }
            if let error = self.terminalError {
                loadingRequest.finishLoading(with: error)
                return
            }
            self.pendingRequests.append(loadingRequest)
            if !self.startedDownload {
                self.startDownload()
            }
            self.processPendingRequests()
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        queue.async { [weak self] in
            self?.pendingRequests.removeAll { $0 === loadingRequest }
        }
    }

    // MARK: - Progressive Download

    private func startDownload() {
        startedDownload = true
        let fm = FileManager.default
        let dir = partFileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if fm.fileExists(atPath: partFileURL.path),
           let attrs = try? fm.attributesOfItem(atPath: partFileURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > 0 {
            downloadedBytes = size
        } else {
            _ = fm.createFile(atPath: partFileURL.path, contents: nil)
            downloadedBytes = 0
        }

        var request = URLRequest(url: originalURL, timeoutInterval: 30)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if downloadedBytes > 0 {
            request.setValue("bytes=\(downloadedBytes)-", forHTTPHeaderField: "Range")
        }

        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        let config = URLSessionConfiguration.default
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        self.session = urlSession
        let task = urlSession.dataTask(with: request)
        self.dataTask = task
        task.resume()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isCancelled else {
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let status = http.statusCode
            if status == 416 { try? FileManager.default.removeItem(at: partFileURL) }
            let host = originalURL.host ?? "unknown"
            Task { @MainActor in
                LogStore.shared.log(
                    "边播边存请求失败: HTTP \(status) [host=\(host)]",
                    level: .warning,
                    category: "Cache"
                )
            }
            failAllRequests(with: URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }

        responseMIMEType = response.mimeType
        contentTypeUTI = Self.resolveUTI(url: originalURL, mimeType: response.mimeType)

        if let http = response as? HTTPURLResponse, http.statusCode == 206 {
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let totalPart = contentRange.split(separator: "/").last,
               let total = Int64(totalPart), total > 0 {
                expectedLength = total
            } else if response.expectedContentLength > 0 {
                guard let total = Self.combinedLength(offset: downloadedBytes, count: response.expectedContentLength) else {
                    failAllRequests(with: URLError(.badServerResponse))
                    completionHandler(.cancel)
                    return
                }
                expectedLength = total
            }
            if let handle = try? FileHandle(forWritingTo: partFileURL) {
                _ = try? handle.seekToEnd()
                writeHandle = handle
            }
        } else {
            // Server returned 200 OK (full content); reset partial file from byte 0.
            downloadedBytes = 0
            expectedLength = max(0, response.expectedContentLength)
            _ = FileManager.default.createFile(atPath: partFileURL.path, contents: nil)
            writeHandle = try? FileHandle(forWritingTo: partFileURL)
        }

        readHandle = try? FileHandle(forReadingFrom: partFileURL)
        guard readHandle != nil, writeHandle != nil else {
            failAllRequests(with: URLError(.cannotOpenFile))
            completionHandler(.cancel)
            return
        }
        processPendingRequests()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isCancelled, terminalError == nil, !data.isEmpty else { return }
        do {
            guard let total = Self.combinedLength(offset: downloadedBytes, count: Int64(data.count)) else {
                throw URLError(.badServerResponse)
            }
            try writeHandle?.write(contentsOf: data)
            downloadedBytes = total
            processPendingRequests()
        } catch {
            Task { @MainActor in
                LogStore.shared.log(
                    "边播边存写入失败: \(error.localizedDescription)",
                    level: .warning,
                    category: "Cache"
                )
            }
            failAllRequests(with: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? writeHandle?.close()
        writeHandle = nil
        self.session?.finishTasksAndInvalidate()
        self.session = nil
        self.dataTask = nil

        guard !isCancelled, terminalError == nil else { return }
        if let error {
            let host = originalURL.host ?? "unknown"
            Task { @MainActor in
                LogStore.shared.log(
                    "边播边存下载中断 [host=\(host)]: \(error.localizedDescription)",
                    level: .warning,
                    category: "Cache"
                )
            }
            failAllRequests(with: error)
            return
        }

        guard downloadedBytes > 0, expectedLength <= 0 || downloadedBytes == expectedLength else {
            failAllRequests(with: URLError(.badServerResponse))
            return
        }
        isCompleted = true
        if expectedLength <= 0 {
            expectedLength = downloadedBytes
        }
        processPendingRequests()
        commitToCacheIfEligible()
    }

    private func commitToCacheIfEligible() {
        guard terminalError == nil, isCompleted, cacheConfirmed, !cacheDiscarded, !cacheCommitted, !isCancelled, downloadedBytes > 0 else {
            return
        }
        cacheCommitted = true
        let ext = CacheStore.fileExtension(for: originalURL, mimeType: responseMIMEType)
        let key = cacheKey
        let source = partFileURL
        Task.detached(priority: .utility) {
            do {
                let filename = CacheStore.safeFilename(songId: key, ext: ext)
                try await CacheStore.shared.storeFile(from: source, songId: key, filename: filename)
            } catch {
                await MainActor.run {
                    LogStore.shared.log(
                        "边播边存落盘失败: \(error.localizedDescription)",
                        level: .warning,
                        category: "Cache"
                    )
                }
            }
        }
    }

    // MARK: - Request Fulfillment

    private func processPendingRequests() {
        guard readHandle != nil, expectedLength > 0 || isCompleted else { return }
        var remaining: [AVAssetResourceLoadingRequest] = []
        for request in pendingRequests {
            if request.isCancelled || request.isFinished { continue }

            if let info = request.contentInformationRequest {
                info.contentType = contentTypeUTI
                info.contentLength = expectedLength
                info.isByteRangeAccessSupported = true
            }
            do {
                if let data = request.dataRequest, try !respond(to: data) {
                    remaining.append(request)
                } else {
                    request.finishLoading()
                }
            } catch {
                failAllRequests(with: error)
                return
            }
        }
        pendingRequests = remaining
    }

    private func respond(to dataRequest: AVAssetResourceLoadingDataRequest) throws -> Bool {
        let startOffset = max(dataRequest.requestedOffset, dataRequest.currentOffset)
        guard startOffset >= 0 else { throw URLError(.badServerResponse) }
        let available = downloadedBytes - startOffset
        guard available > 0 else {
            return isCompleted
        }

        guard dataRequest.requestedOffset >= 0, dataRequest.requestedLength >= 0 else {
            throw URLError(.badServerResponse)
        }
        let (end, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
        let requestedEnd = dataRequest.requestsAllDataToEndOfResource || overflow
            ? expectedLength : min(expectedLength, end)
        let bytesToRead = Int(min(available, requestedEnd - startOffset))
        guard bytesToRead > 0 else { return true }
        guard let readHandle else { throw URLError(.cannotOpenFile) }
        try readHandle.seek(toOffset: UInt64(startOffset))
        var remaining = bytesToRead
        while remaining > 0 {
            guard let chunk = try readHandle.read(upToCount: min(remaining, 256 * 1024)),
                  !chunk.isEmpty else { throw URLError(.cannotDecodeContentData) }
            dataRequest.respond(with: chunk)
            remaining -= chunk.count
        }
        return dataRequest.currentOffset >= requestedEnd
    }

    private func failAllRequests(with error: Error) {
        terminalError = error
        dataTask?.cancel()
        for req in pendingRequests where !req.isFinished {
            req.finishLoading(with: error)
        }
        pendingRequests.removeAll()
    }

    private static func resolveUTI(url: URL, mimeType: String?) -> String {
        if let mimeType, let utType = UTType(mimeType: mimeType), utType.conforms(to: .audio) {
            return utType.identifier
        }
        if mimeType == "video/mp4" { return UTType.mpeg4Audio.identifier }
        let ext = url.pathExtension.lowercased()
        if ext == "m4s" || ext == "m4a" || ext == "mp4" {
            return UTType.mpeg4Audio.identifier
        }
        if ext == "flac" {
            return UTType(filenameExtension: "flac")?.identifier ?? UTType.audio.identifier
        }
        if let utType = UTType(filenameExtension: ext), utType.conforms(to: .audio) {
            return utType.identifier
        }
        return UTType.mp3.identifier
    }
}
