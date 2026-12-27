import Foundation
import Network
import CoreMedia

enum LanClock {
    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds * 1000 }
}

enum LanHTTP {
    static func direct() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpMaximumConnectionsPerHost = 2
        return config
    }
}

@MainActor
final class LanWebSocketClient: NSObject, URLSessionWebSocketDelegate {
    var received: ((LanMessage, Double) -> Void)?
    var ended: ((Int) -> Void)?
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var queued = 0

    func connect(_ url: URL, hello: LanMessage) {
        let session = URLSession(configuration: LanHTTP.direct(), delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.webSocketTask(with: url)
        socket = task
        task.maximumMessageSize = LanCodec.frameLimit
        task.resume()
        send(hello)
        read(task)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak task] in
            if let self, let task, task === self.socket, !self.welcomed { self.finish(task, 0) }
        }
    }

    private var welcomed = false

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didOpenWithProtocol protocol: String?) {}

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        DispatchQueue.main.async { [weak self] in self?.finish(webSocketTask, closeCode.rawValue) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func read(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            let receivedAt = LanClock.now
            DispatchQueue.main.async {
                guard let self, self.socket === task else { return }
                guard case .success(.string(let string)) = result,
                      let message = try? LanCodec.decode(Data(string.utf8)) else { self.failed(task); return }
                if message.type == "WELCOME" { self.welcomed = true }
                self.received?(message, receivedAt)
                if self.socket === task { self.read(task) }
            }
        }
    }

    func send(_ message: LanMessage) {
        guard let task = socket else { return }
        guard let data = try? LanCodec.encode(message), queued + data.count <= 262_144 else { failed(task); return }
        queued += data.count
        task.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, task === self.socket else { return }
                self.queued -= data.count
                if error != nil { self.failed(task) }
            }
        }
    }

    private func failed(_ task: URLSessionWebSocketTask) {
        // Allow didClose to deliver the private room-destroyed code first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.finish(task, task.closeCode.rawValue) }
    }

    private func finish(_ task: URLSessionWebSocketTask, _ code: Int) {
        guard socket === task else { return }
        close()
        ended?(code)
    }

    func close() {
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
    }
}

@MainActor
final class LanWebSocketServer {
    private final class Peer {
        let socket: NWConnection
        let connectedAt = LanClock.now
        var joined = false
        var seen = LanClock.now
        var window = LanClock.now
        var count = 0
        var queued = 0
        var liveness = LanPeerLiveness(silence: 60_000)
        init(_ socket: NWConnection) { self.socket = socket }
    }
    private var peers = [String: Peer]()
    private let listener: NWListener
    private let roomID: String
    var join: ((String, String, Float) -> Bool)?
    var request: ((String, LanMessage) -> Void)?
    var leave: ((String) -> Void)?
    var failed: (() -> Void)?
    var ready: ((Int) -> Void)?

    init(roomID: String, name: String) throws {
        self.roomID = roomID
        let params = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = LanCodec.frameLimit
        params.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: params, on: .any)
        let fields = ["room": roomID, "name": name, "version": "9"].mapValues { Data($0.utf8) }
        listener.service = NWListener.Service(name: "Echo-" + roomID.prefix(8), type: LanDiscovery.type, domain: nil,
                                              txtRecord: NetService.data(fromTXTRecord: fields))
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .ready: self.ready?(Int(self.listener.port?.rawValue ?? 0))
                case .failed: self.failed?()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] socket in
            DispatchQueue.main.async { self?.accept(socket) }
        }
        listener.start(queue: .main)
    }

    private func accept(_ socket: NWConnection) {
        guard peers.count < 20 else { socket.cancel(); return }
        let id = UUID().uuidString.lowercased()
        let peer = Peer(socket)
        peers[id] = peer
        socket.stateUpdateHandler = { [weak self] state in
            if case .failed = state { DispatchQueue.main.async { self?.disconnect(id) } }
        }
        socket.start(queue: .main)
        read(id, peer)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.peers[id]?.joined == false { self?.disconnect(id) }
        }
    }

    private func read(_ id: String, _ peer: Peer) {
        peer.socket.receiveMessage { [weak self, weak peer] data, context, _, error in
            let now = LanClock.now
            DispatchQueue.main.async {
                guard let self, let peer, self.peers[id] === peer else { return }
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                guard error == nil, let metadata, metadata.opcode != .close else { self.disconnect(id); return }
                if now - peer.window >= 1000 { peer.count = 0; peer.window = now }
                peer.count += 1
                guard peer.count <= 100 else { self.disconnect(id); return }
                if metadata.opcode == .text, let data, let m = try? LanCodec.decode(data) {
                    peer.seen = now
                    self.handle(id, peer, m, now)
                } else if metadata.opcode != .ping && metadata.opcode != .pong {
                    self.disconnect(id)
                }
                if self.peers[id] != nil { self.read(id, peer) }
            }
        }
    }

    private func handle(_ id: String, _ peer: Peer, _ m: LanMessage, _ now: Double) {
        if !peer.joined {
            guard now - peer.connectedAt <= 5000, m.type == "HELLO", let name = m.name, LanSessionPolicy.validName(name) else { disconnect(id); return }
            guard m.protocolVersion == LanCodec.version else {
                send(id, LanMessage(type: "LAN_ERROR", code: "VERSION"))
                disconnect(id)
                return
            }
            guard m.roomId == nil || m.roomId == roomID else { disconnect(id, destroyed: true); return }
            peer.joined = join?(id, name, m.volume ?? 1) == true
            if !peer.joined { disconnect(id) }
            return
        }
        if m.type == "NTP_REQUEST" {
            guard m.t0 != nil, m.probeGroupId != nil, (0...1).contains(m.probeGroupIndex ?? -1) else { disconnect(id); return }
            send(id, LanMessage(type: "NTP_RESPONSE", t0: m.t0, t1: now, t2: LanClock.now,
                                probeGroupId: m.probeGroupId, probeGroupIndex: m.probeGroupIndex))
        }
        request?(id, m)
    }

    func tick() {
        for (id, peer) in peers where peer.joined {
            switch peer.liveness.check(now: LanClock.now, last: peer.seen) {
            case .healthy: break
            case .probe: send(id, LanMessage(type: "LIVENESS_PING"))
            case .expired: disconnect(id)
            }
        }
    }

    func send(_ id: String, _ m: LanMessage) {
        guard let peer = peers[id] else { return }
        guard let data = try? LanCodec.encode(m), peer.queued + data.count <= 262_144 else {
            DispatchQueue.main.async { [weak self] in self?.disconnect(id) }
            return
        }
        peer.queued += data.count
        let context = NWConnection.ContentContext(identifier: "lan", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        peer.socket.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            DispatchQueue.main.async {
                self?.peers[id]?.queued -= data.count
                if error != nil { self?.disconnect(id) }
            }
        })
    }

    func disconnect(_ id: String, destroyed: Bool = false) {
        guard let peer = peers.removeValue(forKey: id) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .close)
        if destroyed { meta.closeCode = .privateCode(4000) }
        else if let code = try? NWProtocolWebSocket.CloseCode(rawValue: 1008) { meta.closeCode = code }
        let context = NWConnection.ContentContext(identifier: "close", metadata: [meta])
        let socket = peer.socket
        socket.send(content: Data(), contentContext: context, isComplete: true,
                    completion: .contentProcessed { _ in socket.cancel() })
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { socket.cancel() }
        if peer.joined && !destroyed { leave?(id) }
    }

    func stop() {
        listener.cancel()
        for id in Array(peers.keys) { disconnect(id, destroyed: true) }
    }
}

@MainActor
final class LanQueueChannel {
    var write: ((LanMessage) -> Void)?
    var failure: ((String) -> Void)?
    private var receiver = LanQueueAssembler()
    private var sender = LanQueueSender()
    private var timer: Task<Void, Never>?

    func expire() { receiver.expire(LanClock.now) }
    func stop() { timer?.cancel(); write = nil; failure = nil }

    func receive(_ m: LanMessage, at time: Double, hosting: Bool) -> LanMessage? {
        if let ack = m.queueAck, m.type == "LAN_QUEUE_ACK" {
            guard sender.acknowledge(ack, now: time) else { return nil }
            later(25_000_000)
            return nil
        }
        guard m.type == "LAN_QUEUE_CHUNK" else { return m }
        guard let chunk = m.queueChunk, chunk.kind == (hosting ? "EDIT" : "STATE") else { failure?("DENIED"); return nil }
        let write = self.write
        do { return try receiver.accept(chunk, now: time) { write?($0) } }
        catch LanCodec.Failure.timeout { failure?("QUEUE_TIMEOUT") }
        catch { failure?("INVALID") }
        return nil
    }

    func enqueue(_ m: LanMessage) {
        do { try sender.enqueue(LanCodec.frames(m)); pump() }
        catch { failure?("QUEUE_LIMIT") }
    }

    private func later(_ nanos: UInt64) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: nanos) } catch { return }
            guard !Task.isCancelled else { return }
            self?.pump()
        }
    }

    private func pump() {
        do {
            var now = LanClock.now
            while let frame = try sender.poll(now) {
                write?(frame)
                now = LanClock.now
            }
            // 与 poll 共用时间戳，早醒时按剩余时间重排，留 1 毫秒余量。
            if let delay = sender.retryAfter(now: now) {
                later(UInt64((delay + 1) * 1_000_000))
            }
        } catch { failure?("NETWORK") }
    }
}
