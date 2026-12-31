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

    /// 计算本次从 `.part` 文件安全读取的字节范围，防护负偏移、Int64 溢出与超出已下载长度。
    static func safeReadSlice(
        requestedOffset: Int64,
        currentOffset: Int64,
        requestedLength: Int,
        requestsAllDataToEndOfResource: Bool,
        downloadedBytes: Int64,
        expectedLength: Int64
    ) -> (startOffset: Int64, bytesToRead: Int, requestedEnd: Int64)? {
        guard requestedOffset >= 0, currentOffset >= 0, requestedLength >= 0,
              downloadedBytes >= 0, expectedLength >= 0 else {
            return nil
        }
        let startOffset = max(requestedOffset, currentOffset)
        let (end, overflow) = requestedOffset.addingReportingOverflow(Int64(requestedLength))
        let requestedEnd = requestsAllDataToEndOfResource || overflow
            ? expectedLength : min(expectedLength, end)
        let available = downloadedBytes - startOffset
        let remainingRequested = requestedEnd - startOffset
        guard available > 0, remainingRequested > 0 else {
            return (startOffset, 0, requestedEnd)
        }
        let clamped = min(available, remainingRequested)
        guard let count = Int(exactly: clamped), count > 0 else {
            return (startOffset, min(Int.max, Int(clamping: clamped)), requestedEnd)
        }
        return (startOffset, count, requestedEnd)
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
    private let verifiedPartial: VerifiedPartialAudio?
    private let partLease: PartFileLease?
    private let cacheStore: CacheStore
    private let sessionConfiguration: URLSessionConfiguration?
    private let queue = DispatchQueue(label: "echo.audio.resourceLoader")

    /// 与 AVAssetResourceLoader 共享同一串行回调队列，消除 didCancel 与 respond/finishLoading 跨队列竞态。
    var callbackQueue: DispatchQueue { queue }

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    // Keep the descriptor alive across CacheStore's atomic move and later seeks.
    private var readHandle: FileHandle?
    private var terminalError: Error?
    private var writeHandle: FileHandle?
    private var pendingRequests: [AVAssetResourceLoadingRequest] = []

    private var downloadedBytes: Int64 = 0
    private var expectedLength: Int64 = 0
    private var expectedTotalFromPartial: Int64?
    private var currentRequestUsedRange = false
    private var retriedFromZeroAfterRangeFailure = false
    private var headerValidated = false
    private var firstChunkBuffer = Data()
    private var contentTypeUTI: String = UTType.mp3.identifier
    private var responseMIMEType: String?
    private var isCompleted = false
    private var isCancelled = false
    private var startedDownload = false
    private var cacheConfirmed: Bool
    private var cacheDiscarded = false
    private var cacheCommitted = false
    private var leaseReleased = false

    init(
        originalURL: URL,
        cacheKey: String,
        headers: [String: String],
        partFileURL: URL,
        requireCacheConfirmation: Bool = false,
        verifiedPartial: VerifiedPartialAudio? = nil,
        partLease: PartFileLease? = nil,
        cacheStore: CacheStore = .shared,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.originalURL = originalURL
        self.cacheKey = cacheKey
        self.headers = headers
        self.partFileURL = partLease?.workingURL ?? partFileURL
        self.verifiedPartial = verifiedPartial
        self.partLease = partLease
        self.cacheStore = cacheStore
        self.sessionConfiguration = sessionConfiguration
        self.cacheConfirmed = !requireCacheConfirmation
        super.init()
    }

    deinit {
        dataTask?.cancel()
        session?.invalidateAndCancel()
        try? writeHandle?.close()
        try? readHandle?.close()
        if let lease = partLease, !leaseReleased {
            let store = cacheStore
            Task { await store.releasePlaybackLease(lease, deleteFile: true) }
        }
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
            self.cancelOnQueue(deletePartFile: true)
        }
    }

    func cancel() {
        queue.async { self.cancelOnQueue(deletePartFile: false) }
    }

    private func cancelOnQueue(deletePartFile: Bool) {
        guard !isCancelled else {
            if deletePartFile {
                releaseLeaseIfNeededOnQueue(deleteFile: true)
                try? FileManager.default.removeItem(at: partFileURL)
            }
            return
        }
        isCancelled = true
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        try? writeHandle?.close()
        writeHandle = nil
        try? readHandle?.close()
        readHandle = nil
        let shouldDelete = deletePartFile || !cacheCommitted
        releaseLeaseIfNeededOnQueue(deleteFile: shouldDelete)
        if partLease == nil && (deletePartFile || (isCompleted && !cacheCommitted)) {
            try? FileManager.default.removeItem(at: partFileURL)
        }
        for req in pendingRequests where !req.isFinished {
            req.finishLoading(with: URLError(.cancelled))
        }
        pendingRequests.removeAll()
    }

    private func releaseLeaseIfNeededOnQueue(deleteFile: Bool) {
        guard let lease = partLease, !leaseReleased else { return }
        leaseReleased = true
        let store = cacheStore
        Task { await store.releasePlaybackLease(lease, deleteFile: deleteFile) }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        queue.async { [weak self] in
            guard !loadingRequest.isCancelled, !loadingRequest.isFinished else { return }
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

        var ifRangeHeader: String?
        if let partial = verifiedPartial,
           fm.fileExists(atPath: partFileURL.path),
           let attrs = try? fm.attributesOfItem(atPath: partFileURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           PartialAudioResumePolicy.isSafeToResume(
               partial: partial,
               actualFileSize: size,
               requestedURL: originalURL,
               requestedCacheKey: cacheKey
           ) {
            downloadedBytes = size
            expectedTotalFromPartial = partial.expectedLength
            headerValidated = true
            ifRangeHeader = partial.ifRangeValue
        } else {
            // 未经安全校验的部分文件绝不续传，防止拼出损坏音频。
            _ = fm.createFile(atPath: partFileURL.path, contents: nil)
            downloadedBytes = 0
            expectedTotalFromPartial = nil
            headerValidated = false
        }

        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        let config = (sessionConfiguration?.copy() as? URLSessionConfiguration) ?? URLSessionConfiguration.default
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        self.session = urlSession
        startDataTaskOnQueue(useRange: downloadedBytes > 0, ifRangeHeader: ifRangeHeader)
    }

    private func startDataTaskOnQueue(useRange: Bool, ifRangeHeader: String?) {
        guard !isCancelled, let urlSession = session else { return }
        var request = URLRequest(url: originalURL, timeoutInterval: 30)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        currentRequestUsedRange = useRange && downloadedBytes > 0
        if currentRequestUsedRange {
            request.setValue("bytes=\(downloadedBytes)-", forHTTPHeaderField: "Range")
            if let ifRangeHeader {
                request.setValue(ifRangeHeader, forHTTPHeaderField: "If-Range")
            }
        }
        let task = urlSession.dataTask(with: request)
        self.dataTask = task
        task.resume()
    }

    private func retryFromZeroOnQueue() {
        retriedFromZeroAfterRangeFailure = true
        try? writeHandle?.close()
        writeHandle = nil
        try? readHandle?.close()
        readHandle = nil
        downloadedBytes = 0
        expectedLength = 0
        expectedTotalFromPartial = nil
        headerValidated = false
        firstChunkBuffer = Data()
        try? FileManager.default.removeItem(at: partFileURL)
        _ = FileManager.default.createFile(atPath: partFileURL.path, contents: nil)
        startDataTaskOnQueue(useRange: false, ifRangeHeader: nil)
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isCancelled, dataTask === self.dataTask else {
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let status = http.statusCode
            if status == 416 && currentRequestUsedRange && !retriedFromZeroAfterRangeFailure {
                retryFromZeroOnQueue()
                completionHandler(.cancel)
                return
            }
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

        if let http = response as? HTTPURLResponse {
            let resumeDecision = PartialAudioResumePolicy.validateResumeResponse(
                httpResponse: http,
                expectedOffset: currentRequestUsedRange ? downloadedBytes : 0,
                expectedPartial: currentRequestUsedRange ? verifiedPartial : nil
            )
            switch resumeDecision {
            case .rejectAndDiscard:
                if currentRequestUsedRange && !retriedFromZeroAfterRangeFailure
                    && !PartialAudioResumePolicy.isErrorMIMEType(response.mimeType) {
                    retryFromZeroOnQueue()
                    completionHandler(.cancel)
                    return
                }
                try? FileManager.default.removeItem(at: partFileURL)
                failAllRequests(with: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            case .append(let totalLength):
                expectedLength = totalLength
                if let handle = try? FileHandle(forWritingTo: partFileURL) {
                    _ = try? handle.seekToEnd()
                    writeHandle = handle
                }
            case .restartFromZero:
                // Server returned 200 OK (full content); reset partial file from byte 0.
                downloadedBytes = 0
                expectedTotalFromPartial = nil
                headerValidated = false
                firstChunkBuffer = Data()
                expectedLength = max(0, response.expectedContentLength)
                _ = FileManager.default.createFile(atPath: partFileURL.path, contents: nil)
                writeHandle = try? FileHandle(forWritingTo: partFileURL)
            }
        } else {
            // Non-HTTP response fallback; reset partial file from byte 0.
            downloadedBytes = 0
            expectedTotalFromPartial = nil
            headerValidated = false
            firstChunkBuffer = Data()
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
        guard !isCancelled, dataTask === self.dataTask, terminalError == nil, !data.isEmpty else { return }
        if !headerValidated {
            let needed = max(0, 256 - firstChunkBuffer.count)
            if needed > 0 {
                firstChunkBuffer.append(data.prefix(needed))
            }
            if PartialAudioResumePolicy.looksLikeErrorPayload(firstChunkBuffer, mimeType: responseMIMEType) {
                try? writeHandle?.close()
                writeHandle = nil
                try? readHandle?.close()
                readHandle = nil
                try? FileManager.default.removeItem(at: partFileURL)
                failAllRequests(with: URLError(.cannotDecodeContentData))
                return
            }
            if firstChunkBuffer.count >= 64 {
                headerValidated = true
            }
        }
        do {
            guard let total = Self.combinedLength(offset: downloadedBytes, count: Int64(data.count)) else {
                throw URLError(.badServerResponse)
            }
            try writeHandle?.write(contentsOf: data)
            downloadedBytes = total
            processPendingRequests()
        } catch {
            let host = originalURL.host ?? "unknown"
            let summary = LogSanitizer.errorSummary(error)
            Task { @MainActor in
                LogStore.shared.log(
                    "边播边存写入失败 [host=\(host)]: \(summary)",
                    level: .warning,
                    category: "Cache"
                )
            }
            failAllRequests(with: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.dataTask else { return }
        try? writeHandle?.close()
        writeHandle = nil
        self.session?.finishTasksAndInvalidate()
        self.session = nil
        self.dataTask = nil

        guard !isCancelled, terminalError == nil else { return }
        if let error {
            let host = originalURL.host ?? "unknown"
            let summary = LogSanitizer.errorSummary(error)
            Task { @MainActor in
                LogStore.shared.log(
                    "边播边存下载中断 [host=\(host)]: \(summary)",
                    level: .warning,
                    category: "Cache"
                )
            }
            failAllRequests(with: error)
            return
        }

        if !headerValidated, PartialAudioResumePolicy.looksLikeErrorPayload(firstChunkBuffer, mimeType: responseMIMEType) {
            try? FileManager.default.removeItem(at: partFileURL)
            failAllRequests(with: URLError(.cannotDecodeContentData))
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
        let lease = partLease
        let store = cacheStore
        let host = originalURL.host ?? "unknown"
        if lease != nil {
            leaseReleased = true
        }
        Task.detached(priority: .utility) {
            do {
                if let lease {
                    _ = try await store.commitPlaybackLease(lease, ext: ext)
                } else {
                    let filename = CacheStore.safeFilename(songId: key, ext: ext)
                    try await store.storeFile(from: source, songId: key, filename: filename)
                }
            } catch {
                let summary = LogSanitizer.errorSummary(error)
                await MainActor.run {
                    LogStore.shared.log(
                        "边播边存落盘失败 [host=\(host)]: \(summary)",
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
                if let data = request.dataRequest, try !respond(to: data, request: request) {
                    if !request.isCancelled && !request.isFinished {
                        remaining.append(request)
                    }
                } else if !request.isCancelled && !request.isFinished {
                    request.finishLoading()
                }
            } catch {
                failAllRequests(with: error)
                return
            }
        }
        pendingRequests = remaining
    }

    private func respond(
        to dataRequest: AVAssetResourceLoadingDataRequest,
        request: AVAssetResourceLoadingRequest
    ) throws -> Bool {
        guard let slice = Self.safeReadSlice(
            requestedOffset: dataRequest.requestedOffset,
            currentOffset: dataRequest.currentOffset,
            requestedLength: dataRequest.requestedLength,
            requestsAllDataToEndOfResource: dataRequest.requestsAllDataToEndOfResource,
            downloadedBytes: downloadedBytes,
            expectedLength: expectedLength
        ) else {
            throw URLError(.badServerResponse)
        }
        guard slice.bytesToRead > 0 else {
            return isCompleted || slice.startOffset >= slice.requestedEnd
        }
        guard let readHandle else { throw URLError(.cannotOpenFile) }
        try readHandle.seek(toOffset: UInt64(slice.startOffset))
        var remaining = slice.bytesToRead
        while remaining > 0 {
            guard !isCancelled, !request.isCancelled, !request.isFinished else { return true }
            guard let chunk = try readHandle.read(upToCount: min(remaining, 256 * 1024)),
                  !chunk.isEmpty else { throw URLError(.cannotDecodeContentData) }
            dataRequest.respond(with: chunk)
            remaining -= chunk.count
        }
        return dataRequest.currentOffset >= slice.requestedEnd
    }

    private func failAllRequests(with error: Error) {
        terminalError = error
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        try? writeHandle?.close()
        writeHandle = nil
        try? readHandle?.close()
        readHandle = nil
        releaseLeaseIfNeededOnQueue(deleteFile: !cacheCommitted)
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
