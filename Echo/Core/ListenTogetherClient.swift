import Foundation

/// 111 一起听 HTTP + WebSocket 客户端（对齐安卓 ListenTogetherApi / ListenTogetherWsUrl）
enum ListenTogetherAPIError: LocalizedError {
    case invalidBaseURL
    case roomNotFound
    case httpError(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL: return "服务器地址无效，请使用 http:// 或 https://"
        case .roomNotFound: return "房间不存在或已关闭"
        case .httpError(let code, let detail): return "服务器返回错误 (\(code))：\(detail)"
        case .invalidResponse: return "无法解析一起听服务器响应"
        }
    }
}

final class ListenTogetherClient: @unchecked Sendable {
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
            throw ListenTogetherAPIError.httpError(http.statusCode, body)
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
        onMessage: @escaping @Sendable (String) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void
    ) {
        disconnectWebSocket()
        guard let normalized = ListenTogetherInviteParser.normalizeBaseUrl(baseUrl) else {
            onDisconnect("WebSocket 地址无效")
            return
        }
        let wsBase: String
        if normalized.lowercased().hasPrefix("https://") {
            wsBase = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.lowercased().hasPrefix("http://") {
            wsBase = "ws://" + normalized.dropFirst("http://".count)
        } else {
            onDisconnect("WebSocket 协议无效")
            return
        }
        var components = URLComponents(string: "\(wsBase)/api/rooms/\(roomId)/ws")
        components?.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components?.url else {
            onDisconnect("无法构建 WebSocket URL")
            return
        }

        let task = session.webSocketTask(with: url)
        self.webSocketTask = task
        task.resume()

        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text):
                        onMessage(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            onMessage(text)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    if !Task.isCancelled {
                        onDisconnect(error.localizedDescription)
                    }
                    self?.webSocketTask = nil
                    break
                }
            }
        }
    }

    func sendWebSocketEvent(_ event: LTWControlEvent) async throws {
        guard let webSocketTask else {
            throw ListenTogetherAPIError.httpError(0, "WebSocket 未连接")
        }
        let data = try JSONEncoder().encode(event)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await webSocketTask.send(.string(text))
    }

    func disconnectWebSocket() {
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
        if http.statusCode == 404 {
            throw ListenTogetherAPIError.roomNotFound
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = String(data: data.prefix(240), encoding: .utf8) ?? ""
            throw ListenTogetherAPIError.httpError(http.statusCode, detail)
        }
        return try JSONDecoder().decode(Res.self, from: data)
    }
}
