import Foundation
import Network

// MARK: - Range header parsing (pure, unit-tested)

struct HttpByteRange: Equatable {
    let start: Int64
    let end: Int64? // inclusive; nil = to EOF
}

enum DlnaHttp {
    /// Parses a single-range `Range: bytes=...` header. Multi-range and
    /// malformed values return nil (caller serves the full body with 200).
    static func parseRangeHeader(_ value: String?, totalLength: Int64?) -> HttpByteRange? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst("bytes=".count))
        guard !spec.contains(",") else { return nil }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let startPart = parts[0].trimmingCharacters(in: .whitespaces)
        let endPart = parts[1].trimmingCharacters(in: .whitespaces)
        if startPart.isEmpty {
            // Suffix range: last N bytes; needs a known total.
            guard let suffix = Int64(endPart), suffix > 0, let totalLength, totalLength > 0 else { return nil }
            return HttpByteRange(start: max(0, totalLength - suffix), end: totalLength - 1)
        }
        guard let start = Int64(startPart), start >= 0 else { return nil }
        if endPart.isEmpty { return HttpByteRange(start: start, end: nil) }
        guard let end = Int64(endPart), end >= start else { return nil }
        return HttpByteRange(start: start, end: end)
    }

    static func mimeType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "flac": return "audio/flac"
        case "mp3": return "audio/mpeg"
        case "m4a", "mp4", "m4s", "aac": return "audio/mp4"
        case "wav": return "audio/wav"
        case "ogg", "opus": return "audio/ogg"
        case "ape": return "audio/ape"
        case "wma": return "audio/x-ms-wma"
        case "aif", "aiff": return "audio/aiff"
        case "dsf": return "audio/x-dsf"
        default: return nil
        }
    }

    static func fileExtension(forMimeType mime: String) -> String {
        switch mime.lowercased() {
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/ogg": return "ogg"
        case "audio/opus": return "opus"
        case "audio/ape", "audio/x-ape": return "ape"
        case "audio/x-ms-wma": return "wma"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        case "audio/x-dsf": return "dsf"
        default: return "mp3"
        }
    }
}

// MARK: - Local HTTP proxy

/// Serves the current song's original bytes to a DLNA renderer over the LAN.
///
/// Why: CDN stream URLs usually require Referer/User-Agent/Cookie headers a
/// renderer cannot send, and some are plain http or short-lived. The phone
/// fetches upstream with the right headers and re-serves the bytes unchanged
/// (lossless: no transcoding), with Range passthrough so the renderer can seek.
final class DlnaProxyServer: @unchecked Sendable {
    struct Source: Sendable {
        let url: URL
        let headers: [String: String]
        let mimeType: String
    }

    private let queue = DispatchQueue(label: "echo.dlna.proxy")
    private var listener: NWListener?
    private var source: Source?
    /// Live renderer connections so stop()/restart actually tears down an
    /// in-flight stream (cancelling the listener alone does not), which via
    /// each connection's disconnect hook cancels its upstream fetch at once.
    private let registryLock = NSLock()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var disconnectHooks: [ObjectIdentifier: () -> Void] = [:]
    private(set) var token: String = ""
    private(set) var port: UInt16 = 0

    /// Starts (or restarts) the listener for a new source. Returns the LAN URL
    /// to hand to the renderer, e.g. http://192.168.1.5:54321/dlna/<token>/stream.flac
    func start(source: Source, rendererHost: String) async throws -> URL {
        stop()
        guard let lanIP = await DlnaNetwork.lanIPAddress(to: rendererHost) else { throw DlnaError.noLocalNetwork }
        let newToken = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        registryLock.withLock {
            self.source = source
            token = newToken
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        let readyPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    if !resumed {
                        resumed = true
                        continuation.resume(returning: listener?.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: DlnaError.proxyFailed)
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard readyPort != 0 else { throw DlnaError.proxyFailed }
        port = readyPort
        let ext = DlnaHttp.fileExtension(forMimeType: source.mimeType)
        guard let url = URL(string: "http://\(lanIP):\(readyPort)/dlna/\(newToken)/stream.\(ext)") else {
            throw DlnaError.proxyFailed
        }
        return url
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
        registryLock.lock()
        source = nil
        token = ""
        let live = Array(connections.values)
        connections.removeAll()
        disconnectHooks.removeAll()
        registryLock.unlock()
        for connection in live { connection.cancel() }
    }

    private func register(_ connection: NWConnection) {
        registryLock.lock()
        connections[ObjectIdentifier(connection)] = connection
        registryLock.unlock()
    }

    private func unregister(_ connection: NWConnection) {
        registryLock.lock()
        connections.removeValue(forKey: ObjectIdentifier(connection))
        disconnectHooks.removeValue(forKey: ObjectIdentifier(connection))
        registryLock.unlock()
    }

    /// Hook fired once when the renderer connection fails/is cancelled, so a
    /// streaming serve loop can cancel its upstream fetch immediately instead
    /// of discovering the disconnect on the next chunk send.
    private func setDisconnectHook(_ connection: NWConnection, _ hook: @escaping () -> Void) {
        registryLock.lock()
        disconnectHooks[ObjectIdentifier(connection)] = hook
        registryLock.unlock()
    }

    // MARK: Connection handling

    private func handle(_ connection: NWConnection) {
        register(connection)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.registryLock.lock()
                let hook = self.disconnectHooks.removeValue(forKey: ObjectIdentifier(connection))
                self.connections.removeValue(forKey: ObjectIdentifier(connection))
                self.registryLock.unlock()
                hook?()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequestHead(connection, accumulated: Data())
    }

    private func receiveRequestHead(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = accumulated
            if let data { buffer.append(data) }
            if let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = buffer[..<headEnd.lowerBound]
                Task { await self.serve(connection: connection, head: Data(head)) }
            } else if isComplete || error != nil || buffer.count > 65536 {
                connection.cancel()
            } else {
                self.receiveRequestHead(connection, accumulated: buffer)
            }
        }
    }

    private struct Request {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private func parseRequest(_ head: Data) -> Request? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Request(method: String(parts[0]).uppercased(), path: String(parts[1]), headers: headers)
    }

    private func serve(connection: NWConnection, head: Data) async {
        registryLock.lock()
        let source = self.source
        let token = self.token
        registryLock.unlock()
        guard let request = parseRequest(head),
              let source, !token.isEmpty,
              request.path.hasPrefix("/dlna/\(token)/"),
              request.method == "GET" || request.method == "HEAD" else {
            await send(connection, status: 404, reason: "Not Found", headers: [:], body: nil)
            return
        }
        if source.url.isFileURL {
            await serveFile(connection: connection, request: request, source: source)
        } else {
            await serveRemote(connection: connection, request: request, source: source)
        }
    }

    // MARK: Local file source

    private func serveFile(connection: NWConnection, request: Request, source: Source) async {
        let path = source.url.path
        guard let handle = FileHandle(forReadingAtPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            await send(connection, status: 404, reason: "Not Found", headers: [:], body: nil)
            return
        }
        var start: Int64 = 0
        var end: Int64 = size - 1
        var status = 200
        var reason = "OK"
        if let range = DlnaHttp.parseRangeHeader(request.headers["range"], totalLength: size) {
            guard range.start < size else {
                try? handle.close()
                await send(connection, status: 416, reason: "Range Not Satisfiable",
                           headers: ["Content-Range": "bytes */\(size)"], body: nil)
                return
            }
            start = range.start
            end = min(range.end ?? (size - 1), size - 1)
            status = 206
            reason = "Partial Content"
        }
        let length = max(0, end - start + 1)
        var headers = baseHeaders(mimeType: source.mimeType)
        headers["Content-Length"] = "\(length)"
        if status == 206 { headers["Content-Range"] = "bytes \(start)-\(end)/\(size)" }
        // Await the head's send completion before any cancel: cancelling
        // right after send() can drop a head-only (HEAD/416) response.
        guard await sendHead(connection, status: status, reason: reason, headers: headers) else {
            try? handle.close()
            connection.cancel()
            return
        }
        if request.method == "HEAD" {
            try? handle.close()
            connection.cancel()
            return
        }
        try? handle.seek(toOffset: UInt64(start))
        var remaining = length
        func pump() {
            guard remaining > 0 else {
                try? handle.close()
                connection.cancel()
                return
            }
            let chunk = handle.readData(ofLength: Int(min(262144, remaining)))
            if chunk.isEmpty {
                try? handle.close()
                connection.cancel()
                return
            }
            remaining -= Int64(chunk.count)
            connection.send(content: chunk, completion: .contentProcessed { error in
                if error != nil {
                    try? handle.close()
                    connection.cancel()
                } else {
                    pump()
                }
            })
        }
        pump()
    }

    // MARK: Remote (CDN) source

    private func serveRemote(connection: NWConnection, request: Request, source: Source) async {
        var upstream = URLRequest(url: source.url)
        upstream.httpMethod = request.method
        upstream.timeoutInterval = 30
        for (key, value) in source.headers { upstream.setValue(value, forHTTPHeaderField: key) }
        if upstream.value(forHTTPHeaderField: "User-Agent") == nil {
            upstream.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                              forHTTPHeaderField: "User-Agent")
        }
        if let rangeHeader = request.headers["range"] {
            upstream.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        // Chunked upstream streaming via delegate (AsyncBytes is per-byte and
        // too slow for FLAC). The fetcher buffers into a bounded channel:
        // past the high-water mark it suspends the upstream task, and the
        // consumer resumes it below the low-water mark, so a slow renderer
        // cannot make us buffer a whole FLAC in memory. Nothing is dropped.
        let fetcher = DlnaUpstreamFetcher()
        let session = URLSession(configuration: .ephemeral, delegate: fetcher, delegateQueue: nil)
        let task = session.dataTask(with: upstream)
        fetcher.attach(task: task)
        // Renderer disconnect (or proxy stop) cancels upstream immediately,
        // even while the consumer is blocked waiting for the next chunk.
        setDisconnectHook(connection) { [weak fetcher] in
            fetcher?.cancelFromConsumer()
        }
        defer { unregister(connection) }

        let http: HTTPURLResponse? = await withCheckedContinuation { continuation in
            fetcher.onResponse = { response in continuation.resume(returning: response) }
            task.resume()
        }
        guard let http else {
            task.cancel()
            session.invalidateAndCancel()
            await send(connection, status: 502, reason: "Bad Gateway", headers: [:], body: nil)
            return
        }
        // Pass an upstream 416 through as 416 (with its Content-Range),
        // not as a generic 502: the renderer asked past EOF.
        if http.statusCode == 416 {
            task.cancel()
            session.invalidateAndCancel()
            var headers: [String: String] = [:]
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
                headers["Content-Range"] = contentRange
            }
            await send(connection, status: 416, reason: "Range Not Satisfiable",
                       headers: headers, body: nil)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            task.cancel()
            session.invalidateAndCancel()
            await send(connection, status: 502, reason: "Bad Gateway", headers: [:], body: nil)
            return
        }
        let upstreamLength = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
        let mime = http.value(forHTTPHeaderField: "Content-Type")
            .map { $0.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? $0 }
            .flatMap { $0.hasPrefix("audio/") || $0 == "application/octet-stream" ? $0 : nil }
            ?? source.mimeType

        var status = http.statusCode
        var reason = status == 206 ? "Partial Content" : "OK"
        var headers = baseHeaders(mimeType: mime)
        var skip: Int64 = 0
        var limit: Int64?
        if http.statusCode == 206 {
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
                headers["Content-Range"] = contentRange
            }
            if let upstreamLength { headers["Content-Length"] = "\(upstreamLength)"; limit = upstreamLength }
        } else if let total = upstreamLength, total > 0,
                  // Re-parse now that the total is known: a suffix range
                  // (bytes=-N) cannot be resolved before Content-Length.
                  let clientRange = DlnaHttp.parseRangeHeader(request.headers["range"], totalLength: total) {
            // Upstream ignored Range: slice locally so renderer seek still works.
            guard clientRange.start < total else {
                task.cancel()
                session.invalidateAndCancel()
                await send(connection, status: 416, reason: "Range Not Satisfiable",
                           headers: ["Content-Range": "bytes */\(total)"], body: nil)
                return
            }
            let end = min(clientRange.end ?? (total - 1), total - 1)
            status = 206
            reason = "Partial Content"
            skip = clientRange.start
            limit = end - clientRange.start + 1
            headers["Content-Range"] = "bytes \(clientRange.start)-\(end)/\(total)"
            headers["Content-Length"] = "\(limit ?? 0)"
        } else if let upstreamLength {
            headers["Content-Length"] = "\(upstreamLength)"
            limit = upstreamLength
        }

        guard await sendHead(connection, status: status, reason: reason, headers: headers) else {
            task.cancel()
            session.invalidateAndCancel()
            connection.cancel()
            return
        }
        if request.method == "HEAD" {
            task.cancel()
            session.invalidateAndCancel()
            connection.cancel()
            return
        }
        var skipRemaining = skip
        var sent: Int64 = 0
        while let chunk = await fetcher.nextChunk() {
            var data = chunk
            if skipRemaining > 0 {
                if Int64(data.count) <= skipRemaining {
                    skipRemaining -= Int64(data.count)
                    continue
                }
                data = data.dropFirst(Int(skipRemaining))
                skipRemaining = 0
            }
            if let limit {
                let allowed = limit - sent
                if allowed <= 0 { break }
                if Int64(data.count) > allowed { data = data.prefix(Int(allowed)) }
            }
            sent += Int64(data.count)
            // Await each send's completion: the final chunk is fully handed
            // to the connection before we cancel it below.
            let ok = await sendAndWait(connection, Data(data))
            if !ok { break }
            if let limit, sent >= limit { break }
        }
        task.cancel()
        session.finishTasksAndInvalidate()
        connection.cancel()
    }

    // MARK: Response helpers

    private func baseHeaders(mimeType: String) -> [String: String] {
        [
            "Content-Type": mimeType,
            "Accept-Ranges": "bytes",
            "Connection": "close",
            "transferMode.dlna.org": "Streaming",
            "contentFeatures.dlna.org": "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000",
        ]
    }

    /// Sends the response head and waits for its completion, so a following
    /// cancel() cannot drop a head-only response (HEAD / 404 / 416).
    @discardableResult
    private func sendHead(_ connection: NWConnection, status: Int, reason: String,
                          headers: [String: String]) async -> Bool {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(key): \(value)\r\n"
        }
        head += "\r\n"
        return await sendAndWait(connection, Data(head.utf8))
    }

    private func send(_ connection: NWConnection, status: Int, reason: String,
                      headers: [String: String], body: Data?) async {
        var all = headers
        all["Content-Length"] = "\(body?.count ?? 0)"
        all["Connection"] = "close"
        _ = await sendHead(connection, status: status, reason: reason, headers: all)
        if let body, !body.isEmpty {
            _ = await sendAndWait(connection, body)
        }
        connection.cancel()
    }

    private func sendAndWait(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }
}

/// URLSession delegate feeding DlnaProxyServer with bounded backpressure.
///
/// Producer (delegate queue) never blocks: chunks queue in memory, but once
/// buffered bytes pass the high-water mark the upstream task is suspended;
/// the consumer resumes it once the buffer drains below the low-water mark.
/// Chunks already delivered by URLSession before suspend takes effect can
/// overshoot the bound slightly, but growth is capped instead of unbounded.
/// All shared state is lock-guarded and continuations are always resumed
/// outside the lock, so producer/consumer/disconnect cannot deadlock.
final class DlnaUpstreamFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let highWaterBytes = 4 * 1024 * 1024
    private static let lowWaterBytes = 1 * 1024 * 1024

    // LAN Bearer grants are scoped to a single endpoint. DLNA keeps its default redirect policy.
    var rejectRedirects = false

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(rejectRedirects ? nil : request)
    }

    /// Set before task.resume(); called exactly once (response or failure).
    var onResponse: ((HTTPURLResponse?) -> Void)?

    private let lock = NSLock()
    private var queue: [Data] = []
    private var bufferedBytes = 0
    private var finished = false
    private var dropBuffered = false
    private var waiter: CheckedContinuation<Data?, Never>?
    private var task: URLSessionDataTask?
    private var suspended = false
    private var responded = false

    func attach(task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    /// Renderer went away / proxy stopped: cancel upstream now and wake the
    /// consumer so its serve loop exits instead of waiting for more data.
    func cancelFromConsumer() {
        lock.lock()
        let task = self.task
        let waiter = self.waiter
        self.waiter = nil
        finished = true
        dropBuffered = true
        queue.removeAll()
        bufferedBytes = 0
        lock.unlock()
        task?.cancel()
        waiter?.resume(returning: nil)
    }

    /// Next buffered chunk, or nil at end of stream / after cancellation.
    /// Buffered chunks are drained before nil on a normal finish.
    func nextChunk() async -> Data? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if !queue.isEmpty {
                let chunk = queue.removeFirst()
                bufferedBytes -= chunk.count
                let resumeTask = takeResumeIfDrainedLocked()
                lock.unlock()
                resumeTask?.resume()
                continuation.resume(returning: chunk)
            } else if finished {
                lock.unlock()
                continuation.resume(returning: nil)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Caller must hold the lock. Returns the task to resume (outside the
    /// lock) when a suspended upstream has drained below the low-water mark.
    private func takeResumeIfDrainedLocked() -> URLSessionDataTask? {
        guard suspended, !finished, bufferedBytes < Self.lowWaterBytes else { return nil }
        suspended = false
        return task
    }

    private func deliverResponse(_ response: HTTPURLResponse?) {
        lock.lock()
        guard !responded else { lock.unlock(); return }
        responded = true
        let handler = onResponse
        lock.unlock()
        handler?(response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        deliverResponse(response as? HTTPURLResponse)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if dropBuffered {
            lock.unlock()
            return
        }
        if let waiter {
            // Consumer is waiting: hand off directly, buffer stays empty.
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: data)
            return
        }
        queue.append(data)
        bufferedBytes += data.count
        var suspendTask: URLSessionDataTask?
        if bufferedBytes >= Self.highWaterBytes, !suspended, !finished {
            suspended = true
            suspendTask = task ?? dataTask
        }
        lock.unlock()
        suspendTask?.suspend()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        deliverResponse(nil)
        lock.lock()
        finished = true
        suspended = false
        var waiter: CheckedContinuation<Data?, Never>?
        if queue.isEmpty {
            waiter = self.waiter
            self.waiter = nil
        }
        lock.unlock()
        waiter?.resume(returning: nil)
    }
}
