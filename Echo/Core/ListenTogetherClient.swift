import Foundation

/// 111 一起听 HTTP + WebSocket 客户端（对齐安卓 ListenTogetherApi / ListenTogetherWsUrl）
enum ListenTogetherAPIError: LocalizedError {
    case invalidBaseURL
    case httpError(Int, String)
    case invalidResponse

    static func friendly(_ detail: String, code: Int = 0) -> String {
        let text = detail.lowercased()
        if text.contains("member_secret") { return "上次会话仍在房间内，请重置身份后使用邀请链接加入" }
        if text.contains("controller offline") { return "房主离线，请稍后再试" }
        if text.contains("member control") { return "成员控制未获授权或歌曲已切换，请同步后重试" }
        if text.contains("local tracks") { return "本地歌曲无法共享" }
        if text.contains("secret") { return "邀请密钥无效，请粘贴完整邀请链接" }
        if code == 404 || text.contains("not found") || text.contains("closed") { return "房间不存在或已关闭" }
        if code == 401 || text.contains("token") { return "身份已过期，请重新加入房间" }
        if code == 403 || text.contains("permission") { return "房主未授权此操作" }
        if text.contains("shareable") { return "请先播放可分享的在线歌曲" }
        if code >= 500 || text.contains("1101") { return "一起听服务暂时异常，请稍后重试" }
        return detail.isEmpty ? "请求失败，请检查服务器和房间号" : String(detail.prefix(160))
    }

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL: return "服务器地址无效，请使用 http:// 或 https://"
        case .httpError(let code, let detail): return "服务器返回错误 (\(code))：\(detail)"
        case .invalidResponse: return "无法解析一起听服务器响应"
        }
    }
}

@MainActor
final class ListenTogetherClient {
    private var heartbeat: Task<Void, Never>?
    private var awaitingPong = false
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func testServerAvailability(baseUrl: String) async throws -> String {
        guard let normalized = ListenTogetherInviteParser.normalizeBaseUrl(baseUrl),
              let url = URL(string: "\(normalized)/healthz") else {
            throw ListenTogetherAPIError.invalidBaseURL
        }
        let req = URLRequest(url: url, timeoutInterval: 10)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ListenTogetherAPIError.invalidResponse
        }
        let body = String(data: data.prefix(512), encoding: .utf8) ?? ""
        guard (200...299).contains(http.statusCode) else {
            throw ListenTogetherAPIError.httpError(http.statusCode, ListenTogetherAPIError.friendly(body, code: http.statusCode))
        }
        if body.localizedCaseInsensitiveContains("neriplayer-listen-together-worker") {
            return "服务器可用（neriplayer-listen-together-worker）"
        }
        return "HTTP \(http.statusCode) 已响应（非标准 worker 标识：\(body.prefix(60))）"
    }

    func createRoom(
        baseUrl: String,
        userUuid: String,
        nickname: String,
        initialSnapshot: LTWInitialSnapshot
    ) async throws -> LTWRoomResponse {
        try await post(
            baseUrl: baseUrl,
            path: "/api/rooms",
            body: LTWCreateRoomRequest(
                userUuid: userUuid,
                nickname: nickname,
                initialSnapshot: initialSnapshot
            ),
            bearerToken: nil
        )
    }

    func joinRoom(
        baseUrl: String,
        roomId: String,
        userUuid: String,
        nickname: String,
        memberSecret: String? = nil,
        joinSecret: String? = nil,
        bearerToken: String? = nil
    ) async throws -> LTWRoomResponse {
        try await post(
            baseUrl: baseUrl,
            path: "/api/rooms/\(roomId)/join",
            body: LTWJoinRoomRequest(
                userUuid: userUuid,
                nickname: nickname,
                memberSecret: memberSecret,
                joinSecret: joinSecret
            ),
            bearerToken: bearerToken
        )
    }

    func getRoomState(
        baseUrl: String,
        roomId: String,
        bearerToken: String?
    ) async throws -> LTWStateResponse {
        guard let normalized = ListenTogetherInviteParser.normalizeBaseUrl(baseUrl),
              let url = URL(string: "\(normalized)/api/rooms/\(roomId)/state") else {
            throw ListenTogetherAPIError.invalidBaseURL
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "GET"
        if let bearerToken, !bearerToken.isEmpty {
            req.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: req)
        return try decodeResponse(data: data, response: response)
    }

    func leaveRoom(
        baseUrl: String,
        roomId: String,
        token: String
    ) async throws -> LTWLeaveRoomResponse {
        try await post(
            baseUrl: baseUrl,
            path: "/api/rooms/\(roomId)/leave",
            body: LTWLeaveRoomRequest(),
            bearerToken: token
        )
    }

    func sendControlEvent(
        baseUrl: String,
        roomId: String,
        token: String,
        event: LTWControlEvent
    ) async throws -> LTWControlResponse {
        try await post(
            baseUrl: baseUrl,
            path: "/api/rooms/\(roomId)/control",
            body: event,
            bearerToken: token
        )
    }

    // MARK: - WebSocket (URLSessionWebSocketTask)

    func connectWebSocket(
        baseUrl: String,
        roomId: String,
        token: String,
        wsUrl: String?,
        onMessage: @escaping (LTWSocketEnvelope) -> Void,
        onHeartbeat: @escaping () -> Void,
        onDisconnect: @escaping (String) -> Void
    ) {
        disconnectWebSocket()
        guard let base = ListenTogetherInviteParser.normalizeBaseUrl(baseUrl),
              var parts = URLComponents(string: "\(base)/api/rooms/\(roomId)/ws") else {
            onDisconnect("WebSocket 地址无效")
            return
        }
        parts.scheme = parts.scheme?.lowercased() == "https" ? "wss" : "ws"
        if let wsUrl, let provided = URLComponents(string: wsUrl),
           provided.host != nil, provided.scheme == "wss" || (provided.scheme == "ws" && parts.scheme == "ws") {
            parts = provided
        }
        if parts.queryItems?.contains(where: { $0.name == "token" }) != true {
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "token", value: token)]
        }
        guard let url = parts.url else { onDisconnect("WebSocket 地址无效"); return }
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 2 * 1024 * 1024
        webSocketTask = task
        task.resume()
        awaitingPong = false
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(16))
                    guard let self, self.webSocketTask === task else { return }
                    guard !self.awaitingPong else { throw URLError(.timedOut) }
                    self.awaitingPong = true
                    try await task.send(.string(#"{"type":"ping"}"#))
                    guard self.webSocketTask === task else { return }
                    onHeartbeat()
                } catch {
                    guard !Task.isCancelled, self?.webSocketTask === task else { return }
                    self?.disconnectWebSocket()
                    onDisconnect(error.localizedDescription)
                    return
                }
            }
        }
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self, self.webSocketTask === task else { return }
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    let envelope = try JSONDecoder().decode(LTWSocketEnvelope.self, from: data)
                    if ["pong", "np_pong"].contains(envelope.type) { self.awaitingPong = false }
                    onMessage(envelope)
                } catch {
                    guard !Task.isCancelled, self?.webSocketTask === task else { return }
                    self?.disconnectWebSocket()
                    onDisconnect(error.localizedDescription)
                    return
                }
            }
        }
    }

    func disconnectWebSocket() {
        heartbeat?.cancel()
        heartbeat = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
    }

    // MARK: - Helpers

    private func post<Req: Encodable, Res: Decodable>(
        baseUrl: String,
        path: String,
        body: Req,
        bearerToken: String?
    ) async throws -> Res {
        guard let normalized = ListenTogetherInviteParser.normalizeBaseUrl(baseUrl),
              let url = URL(string: "\(normalized)\(path)") else {
            throw ListenTogetherAPIError.invalidBaseURL
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let bearerToken, !bearerToken.isEmpty {
            req.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: req)
        return try decodeResponse(data: data, response: response)
    }

    private func decodeResponse<Res: Decodable>(data: Data, response: URLResponse) throws -> Res {
        guard let http = response as? HTTPURLResponse else {
            throw ListenTogetherAPIError.invalidResponse
        }
        let status = try? JSONDecoder().decode(Status.self, from: data)
        guard (200...299).contains(http.statusCode), status?.ok != false else {
            let reason = ListenTogetherAPIError.friendly(status?.error ?? "", code: http.statusCode)
            throw ListenTogetherAPIError.httpError(http.statusCode, reason)
        }
        do { return try JSONDecoder().decode(Res.self, from: data) }
        catch { throw ListenTogetherAPIError.invalidResponse }
    }

    private struct Status: Decodable {
        let ok: Bool?
        let error: String?
    }
}
