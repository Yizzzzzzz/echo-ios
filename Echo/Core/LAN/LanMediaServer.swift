import Foundation
import CryptoKit
import Network

struct LanMediaSource: Sendable {
    enum Storage: Sendable {
        case file(URL, Int64, Date?)
        case data(Data)
        case upstream(URL, [String: String], bearer: Bool)
    }
    let storage: Storage
    let mime: String

    static func audio(_ audio: ResolvedAudio, complete: Bool) async throws -> (LanStreamResource, Self) {
        let url = audio.url
        let ext = url.pathExtension.lowercased()
        let mime = ext == "aac" ? "audio/aac" : DlnaHttp.mimeType(forExtension: ext) ?? "application/octet-stream"
        guard ext != "webm", !url.isAudioPlaylist else { throw LanError.format }
        var descriptor = LanStreamResource(mediaId: UUID().uuidString.lowercased(), mimeType: mime)
        if url.isFileURL {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let length = values.fileSize, length > 0 else { throw LanError.source }
            descriptor.byteLength = Int64(length)
            if complete && length <= 1_073_741_824 {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var hash = SHA256()
                while let bytes = try file.read(upToCount: 262_144), !bytes.isEmpty {
                    try Task.checkCancellation()
                    hash.update(data: bytes)
                }
                descriptor.sha256 = hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
            return (descriptor, Self(storage: .file(url, Int64(length), values.contentModificationDate), mime: mime))
        }
        guard LTWMedia.webURL(url) else { throw LanError.source }
        return (descriptor, Self(storage: .upstream(url, audio.headers, bearer: false), mime: mime))
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// Same HTTP implementation for the LAN registry and the loopback-only AVPlayer
/// proxy. Paths are opaque registry keys, never file paths or client-supplied URLs.
@MainActor
final class LanMediaServer {
    private let loopback: Bool
    private var listener: NWListener?
    private var sources = [String: LanMediaSource]()
    private var tokens = [String: String]()
    private var sockets = [UUID: NWConnection]()
    private var active = [UUID: (String, Task<Void, Never>)]()
    private var published = [String]()
    private var audioIDs = [String]()
    private(set) var port = 0
    var ready: ((Int) -> Void)?
    var failed: (() -> Void)?
    var transferred: ((String, Int64) -> Void)?
    var invalidated: ((String) -> Void)?

    init(loopback: Bool) { self.loopback = loopback }

    func start() throws {
        let params = NWParameters.tcp
        if loopback { params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let server = try NWListener(using: params)
        listener = server
        server.stateUpdateHandler = { [weak self, weak server] state in
            DispatchQueue.main.async {
                guard let self, let server, server === self.listener else { return }
                switch state {
                case .ready:
                    guard self.port == 0 else { return }
                    self.port = Int(server.port?.rawValue ?? 0)
                    guard self.port > 0 else { self.failed?(); return }
                    let start = self.ready
                    self.ready = nil
                    start?(self.port)
                case .failed: self.failed?()
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async { self?.accept(connection) }
        }
        server.start(queue: DispatchQueue.global(qos: .userInitiated))
    }

    func grant(_ id: String) -> String {
        revoke(id)
        let token = UUID().uuidString.lowercased()
        tokens[token] = id
        return token
    }

    func revoke(_ id: String) {
        tokens = tokens.filter { $0.value != id }
        for (key, value) in active where value.0 == id { close(key) }
    }

    func register(_ id: String, _ source: LanMediaSource) {
        sources["/media/" + id] = source
        audioIDs.append(id)
        if audioIDs.count > 2 { sources["/media/" + audioIDs.removeFirst()] = nil }
    }

    func publish(_ data: Data, mime: String) -> LanFileResource {
        let resource = LanFileResource(mediaId: UUID().uuidString.lowercased(), sha256: LanMediaSource.digest(data),
                                       byteLength: Int64(data.count), mimeType: mime)
        // Metadata and audio have separate lifetimes. Retain two generations of each MIME.
        let keys = published.filter { sources["/media/" + $0]?.mime == mime }
        for old in keys.dropLast() {
            sources["/media/" + old] = nil
            published.removeAll { $0 == old }
        }
        published.append(resource.mediaId)
        sources["/media/" + resource.mediaId] = LanMediaSource(storage: .data(data), mime: mime)
        return resource
    }

    func proxy(_ resource: LanStreamResource, endpoint: LanMediaEndpoint) throws -> URL {
        guard loopback, port > 0, let upstream = endpoint.url(resource.mediaId) else { throw LanError.network }
        let ext = resource.mimeType == "application/octet-stream" ? "bin" : DlnaHttp.fileExtension(forMimeType: resource.mimeType)
        let path = "/media/\(resource.mediaId)/stream.\(ext)"
        guard let url = URL(string: "http://127.0.0.1:\(port)" + path) else { throw LanError.network }
        // 每次 LOAD 都会新建播放项，同曲重载也要先释放旧的 Range 请求。
        resetProxy()
        sources[path] = LanMediaSource(storage: .upstream(upstream, endpoint.headers, bearer: true), mime: resource.mimeType)
        return url
    }

    func resetProxy() {
        guard loopback else { return }
        for key in Array(sockets.keys) { close(key) }
        sources.removeAll()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for key in Array(sockets.keys) { close(key) }
        sources.removeAll()
        tokens.removeAll()
        published.removeAll()
        audioIDs.removeAll()
        port = 0
    }

    private func close(_ key: UUID) {
        active.removeValue(forKey: key)?.1.cancel()
        sockets.removeValue(forKey: key)?.cancel()
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, sockets.count < 40 else { connection.cancel(); return }
        let key = UUID()
        sockets[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { DispatchQueue.main.async { self?.close(key) } }
        }
        connection.start(queue: DispatchQueue.global(qos: .userInitiated))
        receive(key, Data())
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.active[key] == nil { self?.close(key) }
        }
    }

    private func receive(_ key: UUID, _ buffer: Data) {
        sockets[key]?.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            DispatchQueue.main.async {
                guard let self, let data, error == nil, buffer.count + data.count <= 16_384 else { self?.close(key); return }
                let bytes = buffer + data
                if let end = bytes.range(of: Data("\r\n\r\n".utf8)) {
                    self.serve(key, String(decoding: bytes[..<end.lowerBound], as: UTF8.self))
                } else if !done { self.receive(key, bytes) } else { self.close(key) }
            }
        }
    }

    private func serve(_ key: UUID, _ header: String) {
        guard let socket = sockets[key] else { return }
        let lines = header.components(separatedBy: "\r\n")
        let request = (lines.first ?? "").split(separator: " ").map(String.init)
        func reject(_ status: Int) {
            Task { _ = await LanHTTP.head(socket, status); close(key) }
        }
        guard request.count == 3, ["GET","HEAD"].contains(request[0]) else { reject(405); return }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers.values.allSatisfy({ !$0.contains("\r") && !$0.contains("\n") }) else { reject(405); return }
        let auth = headers["authorization"] ?? ""
        let peer: String
        if loopback { peer = "local" }
        else if auth.lowercased().hasPrefix("bearer "), let id = tokens[String(auth.dropFirst(7))] { peer = id }
        else { reject(401); return }
        let path = request[1]
        guard let source = sources[path] else { reject(404); return }
        guard active.count < 24, active.values.filter({ $0.0 == peer }).count < 4 else { reject(503); return }
        let id = String(path.dropFirst(7).prefix(36))
        let range = headers["if-range"] == nil ? headers["range"] : nil
        let task = Task { [weak self] in
            let expired = await LanHTTP.serve(socket, source: source, method: request[0], range: range) { [weak self] bytes in
                DispatchQueue.main.async { self?.transferred?(id, bytes) }
            }
            if !Task.isCancelled && expired { self?.invalidated?(id) }
            self?.close(key)
        }
        active[key] = (peer, task)
        socket.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, done, error in
            if done || error != nil { DispatchQueue.main.async { self?.close(key) } }
        }
    }
}

struct LanMediaEndpoint: Sendable {
    let address: LanAddress
    let port: Int
    let token: String
    var headers: [String: String] { ["Authorization": "Bearer " + token] }
    func url(_ id: String) -> URL? { address.media(id, port: port) }
}

extension LanHTTP {
    static func send(_ socket: NWConnection, _ data: Data) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            socket.send(content: data, completion: .contentProcessed { error in continuation.resume(returning: error == nil) })
        }
    }

    @discardableResult
    static func head(_ socket: NWConnection, _ code: Int, mime: String = "text/plain",
                     length: Int64? = 0, contentRange: String? = nil) async -> Bool {
        let reasons = [200: "OK", 206: "Partial Content", 401: "Unauthorized", 404: "Not Found",
                       405: "Method Not Allowed", 416: "Range Not Satisfiable", 502: "Bad Gateway", 503: "Service Unavailable"]
        var text = "HTTP/1.1 \(code) \(reasons[code] ?? "Error")\r\n"
        text += "Connection: close\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nContent-Type: \(mime)\r\n"
        if let length { text += "Content-Length: \(length)\r\n" }
        if let contentRange, !contentRange.contains("\r"), !contentRange.contains("\n") { text += "Content-Range: \(contentRange)\r\n" }
        if code == 401 { text += "WWW-Authenticate: Bearer\r\n" }
        if code == 503 { text += "Retry-After: 1\r\n" }
        return await send(socket, Data((text + "\r\n").utf8))
    }

    static func serve(_ socket: NWConnection, source: LanMediaSource, method: String, range: String?,
                      progress: @escaping (Int64) -> Void) async -> Bool {
        switch source.storage {
        case let .upstream(url, headers, bearer):
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.httpMethod = method
            request.allHTTPHeaderFields = headers
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue(range, forHTTPHeaderField: "Range")
            return await relay(socket, request, bearer: bearer, mime: source.mime, progress: progress)
        case .data(let bytes):
            if await head(socket, 200, mime: source.mime, length: Int64(bytes.count)), method == "GET" { _ = await send(socket, bytes) }
        case let .file(url, total, modified):
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  values.fileSize == Int(total), values.contentModificationDate == modified,
                  let file = try? FileHandle(forReadingFrom: url) else { await head(socket, 404); return true }
            defer { try? file.close() }
            let slice = DlnaHttp.parseRangeHeader(range, totalLength: total)
            let start = slice?.start ?? 0
            guard start < total else { await head(socket, 416, contentRange: "bytes */\(total)"); return false }
            let end = min(total - 1, slice?.end ?? total - 1)
            var left = end - start + 1
            guard await head(socket, slice == nil ? 200 : 206, mime: source.mime, length: left,
                             contentRange: slice == nil ? nil : "bytes \(start)-\(end)/\(total)"), method == "GET" else { return false }
            do {
                try file.seek(toOffset: UInt64(start))
                while left > 0, !Task.isCancelled {
                    guard let bytes = try file.read(upToCount: Int(min(left, 65_536))), !bytes.isEmpty else { return true }
                    guard await send(socket, bytes) else { break }
                    left -= Int64(bytes.count)
                    progress(Int64(bytes.count))
                }
            } catch { return true }
        }
        return false
    }

    private static func relay(_ socket: NWConnection, _ request: URLRequest, bearer: Bool, mime: String,
                              progress: @escaping (Int64) -> Void) async -> Bool {
        for retry in 0...3 {
            if Task.isCancelled { return false }
            let fetcher = DlnaUpstreamFetcher()
            fetcher.rejectRedirects = bearer
            let session = URLSession(configuration: direct(), delegate: fetcher, delegateQueue: nil)
            let task = session.dataTask(with: request)
            fetcher.attach(task: task)
            defer { fetcher.cancelFromConsumer(); session.invalidateAndCancel() }
            let response: HTTPURLResponse? = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    fetcher.onResponse = { continuation.resume(returning: $0) }
                    task.resume()
                }
            } onCancel: { task.cancel() }
            guard let response else { await head(socket, 502); return false }
            let code = response.statusCode
            if code == 503 && retry < 3 {
                try? await Task.sleep(nanoseconds: 500_000_000 << retry)
                continue
            }
            let contentRange = response.value(forHTTPHeaderField: "Content-Range")
            guard code == 200 || code == 206 else {
                await head(socket, code == 416 || code == 503 ? code : 502, contentRange: contentRange)
                return !bearer && [401,403,404,410].contains(code)
            }
            let type = response.mimeType?.lowercased() ?? ""
            let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
            if let length, length < 0 { await head(socket, 502); return false }
            var skip: Int64 = 0
            var left = length
            var range = contentRange
            if code == 200, let total = length,
               let slice = DlnaHttp.parseRangeHeader(request.value(forHTTPHeaderField: "Range"), totalLength: total) {
                guard slice.start < total else { await head(socket, 416, contentRange: "bytes */\(total)"); return false }
                let end = min(total - 1, slice.end ?? total - 1)
                skip = slice.start
                left = end - skip + 1
                range = "bytes \(skip)-\(end)/\(total)"
            }
            guard await head(socket, range == nil ? code : 206, mime: type.hasPrefix("audio/") ? type : mime,
                             length: left, contentRange: range), request.httpMethod != "HEAD" else { return false }
            await withTaskCancellationHandler {
                while !Task.isCancelled, let data = await fetcher.nextChunk() {
                    let discard = min(Int64(data.count), skip)
                    skip -= discard
                    let part = data.dropFirst(Int(discard)).prefix(Int(min(left ?? .max, Int64(data.count))))
                    if part.isEmpty { continue }
                    guard await send(socket, part) else { return }
                    progress(Int64(part.count))
                    if let count = left {
                        left = count - Int64(part.count)
                        if left == 0 { return }
                    }
                }
            } onCancel: { fetcher.cancelFromConsumer() }
            return false
        }
        return false
    }
}

extension LanMediaEndpoint {
    func fetch(_ resource: LanFileResource) async throws -> Data {
        guard resource.validPresentationFile, let url = url(resource.mediaId) else { throw LanCodec.Failure.invalid }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.allHTTPHeaderFields = headers
        for attempt in 0...2 {
            try Task.checkCancellation()
            let fetcher = DlnaUpstreamFetcher()
            fetcher.rejectRedirects = true
            let session = URLSession(configuration: LanHTTP.direct(), delegate: fetcher, delegateQueue: nil)
            let task = session.dataTask(with: request)
            fetcher.attach(task: task)
            defer { fetcher.cancelFromConsumer(); session.invalidateAndCancel() }
            let response: HTTPURLResponse? = await withTaskCancellationHandler {
                await withCheckedContinuation { c in
                    fetcher.onResponse = { c.resume(returning: $0) }
                    task.resume()
                }
            } onCancel: { task.cancel() }
            if response?.statusCode == 503 && attempt < 2 {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }
            guard response?.statusCode == 200 else { throw LanError.network }
            var bytes = Data()
            try await withTaskCancellationHandler {
                while let chunk = await fetcher.nextChunk() {
                    try Task.checkCancellation()
                    guard bytes.count + chunk.count <= resource.byteLength else { throw LanCodec.Failure.limit }
                    bytes.append(chunk)
                }
            } onCancel: { fetcher.cancelFromConsumer() }
            try Task.checkCancellation()
            guard bytes.count == resource.byteLength, LanMediaSource.digest(bytes) == resource.sha256 else { throw LanCodec.Failure.invalid }
            return bytes
        }
        throw LanError.network
    }
}
