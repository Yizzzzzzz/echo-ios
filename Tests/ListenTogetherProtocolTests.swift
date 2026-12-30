import XCTest
@testable import Echo

final class ListenTogetherProtocolTests: XCTestCase {
    // hancat 实测建房、入房和暂停响应，凭据与标识符均已替换。
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private let created = #"""
        {"ok":true,"roomId":"ABC123","userUuid":"controller-test","userId":"controller-test","nickname":"EchoTest","role":"controller","memberSecret":"test-memberSecret","joinSecret":"test-joinSecret","token":"test-token",
        "state":{"roomId":"ABC123","version":1,"schemaVersion":2,"controllerUserUuid":"controller-test","controllerUserId":"controller-test","controllerHeartbeatAt":1798296030093,
        "settings":{"allowMemberControl":true,"autoPauseOnMemberChange":true,"shareAudioLinks":true},
        "members":[{"userUuid":"controller-test","userId":"controller-test","nickname":"EchoTest","role":"controller","joinedAt":1798296030093}],
        "queue":[{"stableKey":"netease:123456","channelId":"netease","audioId":"123456","subAudioId":null,"playlistContextId":null,"mediaUri":null,"streamUrl":null,"streamUrls":[],"name":"Test","artist":"Echo","album":null,"durationMs":100000,"coverUrl":null}],"currentIndex":0,
        "track":{"stableKey":"netease:123456","channelId":"netease","audioId":"123456","subAudioId":null,"playlistContextId":null,"mediaUri":null,"streamUrl":null,"streamUrls":[],"name":"Test","artist":"Echo","album":null,"durationMs":100000,"coverUrl":null},
        "playback":{"state":"paused","basePositionMs":0,"baseTimestampMs":1798296030093,"playbackRate":1,"repeatMode":0,"shuffleEnabled":false},
        "controllerOfflineSince":null,"roomStatus":"active","closedReason":null,"updatedAt":1798296030093},
        "wsUrl":"wss://neriplayer.hancat.work/api/rooms/ABC123/ws?token=test-token"}
        """#

    private let joined = #"""
        {"ok":true,"roomId":"ABC123","userUuid":"listener-test","userId":"listener-test","nickname":"EchoTest","role":"listener","memberSecret":"test-memberSecret","joinSecret":"test-joinSecret","autoPauseOnJoin":true,"token":"test-token",
        "state":{"roomId":"ABC123","version":3,"schemaVersion":2,"controllerUserUuid":"controller-test","controllerUserId":"controller-test","controllerHeartbeatAt":1798296030093,
        "settings":{"allowMemberControl":true,"autoPauseOnMemberChange":true,"shareAudioLinks":true},
        "members":[{"userUuid":"controller-test","userId":"controller-test","nickname":"EchoTest","role":"controller","joinedAt":1798296030093},{"userUuid":"listener-test","userId":"listener-test","nickname":"EchoTest","role":"listener","joinedAt":1798296030819}],
        "queue":[{"stableKey":"netease:123456","channelId":"netease","audioId":"123456","subAudioId":null,"playlistContextId":null,"mediaUri":null,"streamUrl":null,"streamUrls":[],"name":"Test","artist":"Echo","album":null,"durationMs":100000,"coverUrl":null}],"currentIndex":0,
        "track":{"stableKey":"netease:123456","channelId":"netease","audioId":"123456","subAudioId":null,"playlistContextId":null,"mediaUri":null,"streamUrl":null,"streamUrls":[],"name":"Test","artist":"Echo","album":null,"durationMs":100000,"coverUrl":null},
        "playback":{"state":"paused","basePositionMs":0,"baseTimestampMs":1798296030819,"playbackRate":1,"repeatMode":0,"shuffleEnabled":false},
        "controllerOfflineSince":null,"roomStatus":"active","closedReason":null,"updatedAt":1798296030819},
        "wsUrl":"wss://neriplayer.hancat.work/api/rooms/ABC123/ws?token=test-token"}
        """#

    private let paused = #"""
        {"ok":true,"applied":{"type":"PAUSE","roomId":"ABC123","version":4,
        "state":{"roomId":"ABC123","version":4,"schemaVersion":2,"controllerUserUuid":"controller-test","controllerUserId":"controller-test","controllerHeartbeatAt":1798296031325,
        "settings":{"allowMemberControl":true,"autoPauseOnMemberChange":true,"shareAudioLinks":true},
        "members":[{"userUuid":"controller-test","userId":"controller-test","nickname":"EchoTest","role":"controller","joinedAt":1798296030093},{"userUuid":"listener-test","userId":"listener-test","nickname":"EchoTest","role":"listener","joinedAt":1798296030819}],
        "queue":[{"stableKey":"netease:123456","channelId":"netease","audioId":"123456","subAudioId":null,"playlistContextId":null,"mediaUri":null,"streamUrl":null,"streamUrls":[],"name":"Test","artist":"Echo","album":null,"durationMs":100000,"coverUrl":null}],"currentIndex":0,
        "track":{"stableKey":"netease:123456","channelId":"netease","audioId":"123456","subAudioId":null,"playlistContextId":null,"mediaUri":null,"streamUrl":null,"streamUrls":[],"name":"Test","artist":"Echo","album":null,"durationMs":100000,"coverUrl":null},
        "playback":{"state":"paused","basePositionMs":0,"baseTimestampMs":1798296031325,"playbackRate":1,"repeatMode":0,"shuffleEnabled":false},
        "controllerOfflineSince":null,"roomStatus":"active","closedReason":null,"updatedAt":1798296031325},
        "expectedPositionMs":0,"nowMs":1798296031325,
        "causedBy":{"userUuid":"controller-test","userId":"controller-test","nickname":"EchoTest","eventId":"event-test","type":"PAUSE"}}}
        """#

    func testWorkerRoomAndControlResponses() throws {
        let host = try decode(LTWRoomResponse.self, created)
        XCTAssertEqual(host.role, "controller")
        XCTAssertEqual(host.state?.controllerUserUuid, host.userUuid)
        XCTAssertEqual(host.state?.schemaVersion, 2)
        XCTAssertEqual(host.state?.track?.audioId, "123456")
        XCTAssertEqual(host.state?.track?.name, "Test")
        XCTAssertTrue(host.wsUrl?.hasPrefix("wss://") == true)
        let listener = try decode(LTWRoomResponse.self, joined)
        XCTAssertEqual(listener.role, "listener")
        XCTAssertEqual(listener.state?.members.count, 2)
        XCTAssertEqual(listener.autoPauseOnJoin, true)
        let applied = try XCTUnwrap(decode(LTWControlResponse.self, paused).applied)
        XCTAssertEqual(applied.causedBy?.type, "PAUSE")
        XCTAssertEqual(applied.state?.playback.basePositionMs, 0)
        XCTAssertEqual(applied.state?.version, applied.version)
    }

    func testSocketEnvelopesWithWorkerState() throws {
        let room = try decode(LTWRoomResponse.self, joined)
        let state = String(decoding: try JSONEncoder().encode(room.state), as: UTF8.self)
        for type in ["hello", "welcome", "state", "event", "room_state_updated"] {
            let json = #"{"type":"\#(type)","state":\#(state),"expectedPositionMs":1300}"#
            let envelope = try decode(LTWSocketEnvelope.self, json)
            XCTAssertEqual(envelope.state, room.state)
            XCTAssertEqual(envelope.expectedPositionMs, 1300)
        }
        let ack = try decode(LTWSocketEnvelope.self, #"{"type":"control_ack","result":\#(paused)}"#)
        XCTAssertEqual(ack.result?.applied?.type, "PAUSE")
        let closed = try decode(LTWSocketEnvelope.self, #"{"type":"room_closed","roomId":"ABC123"}"#)
        XCTAssertNil(closed.state)
        let request = try decode(LTWSocketEnvelope.self,
            #"{"type":"member_control_requested","causedBy":{"type":"REQUEST_SEEK"},"positionMs":5000}"#)
        XCTAssertEqual(request.causedBy?.type, "REQUEST_SEEK")
    }

    func testSnapshotAndControlEncoding() throws {
        let state = try XCTUnwrap(decode(LTWRoomResponse.self, created).state)
        let initial = LTWInitialSnapshot(queue: state.queue, currentIndex: 0, track: state.track,
                                         settings: .init(), isPlaying: true, positionMs: 42,
                                         repeatMode: 2, shuffleEnabled: false)
        let data = try JSONEncoder().encode(initial)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["playback"])
        XCTAssertEqual(object["positionMs"] as? Int, 42)
        XCTAssertEqual((object["track"] as? [String: Any])?["name"] as? String, "Test")
        let event = LTWControlEvent(type: "UPDATE_SETTINGS", eventId: "1", clientTimeMs: 42,
                                    clientInstanceId: "echo", clientSequence: 2, roomSettings: .init())
        XCTAssertEqual(try JSONDecoder().decode(LTWControlEvent.self, from: JSONEncoder().encode(event)), event)
    }

    func testSharedURLsAndPlatformMapping() throws {
        let urls = ["file:///private/audio", "data:text/plain,bad", "https://example.org/a",
                    "https://example.org/a", "http://example.org/b"].compactMap { URL(string: $0) }
        for platform in Platform.allCases {
            let song = Song(platform: platform, platformId: "BV123", title: "Echo", artist: "Test",
                            album: nil, coverURL: urls[0], duration: 3, raw: ["cid": "123"])
            let track = LTWTrack(song: song, streamURLs: urls)
            XCTAssertEqual(track.toSong().id, song.id)
            XCTAssertEqual(track.streamUrl, "https://example.org/a")
            XCTAssertEqual(track.links.count, 2)
            XCTAssertNil(track.coverUrl)
            XCTAssertTrue(track.sanitized(shareLinks: false).links.isEmpty)
            var unsafe = track
            unsafe.streamUrl = "file:///tmp/bad"
            unsafe.streamUrls = ["javascript:bad"]
            XCTAssertTrue(unsafe.links.isEmpty)
        }
    }

    func testMixedQueueFiltersLocalAndReindexes() throws {
        let local = Song(platform: .netease, platformId: "local-test", title: "Local", artist: "Test",
                         album: nil, coverURL: nil, duration: nil, raw: ["localFile": "song.mp3"])
        let remote = try decode(LTWTrack.self,
            #"{"channelId":"lx-tx","audioId":"42","stableKey":"lx-tx:42","name":"Song","artist":"Test","streamUrl":"https://example.org/a"}"#)
        XCTAssertEqual(remote.toSong().platform, .qq)
        XCTAssertEqual(remote.links.count, 1)
        let songs = [local, remote.toSong()]
        XCTAssertNil(LTWTrack.cloudQueue(songs, index: 0, urls: []))
        let result = try XCTUnwrap(LTWTrack.cloudQueue(songs, index: 1, urls: remote.links))
        XCTAssertEqual(result.index, 0)
        XCTAssertEqual(result.tracks.map(\.stableKey), ["lx-tx:42"])
    }

    func testDriftAndLoopGate() {
        var playback = LTWPlaybackState(state: "playing", basePositionMs: 100, baseTimestampMs: 200, playbackRate: 1.5)
        XCTAssertEqual(playback.expectedPositionMs(nowMs: 1200), 1600)
        playback.state = "paused"
        XCTAssertEqual(playback.expectedPositionMs(nowMs: 1200), 100)
        XCTAssertFalse(LTWSync.shouldSeek(10, 11.5))
        XCTAssertTrue(LTWSync.shouldSeek(10, 11.501))
        XCTAssertNil(LTWSync.outgoing("PLAY", host: true, allowed: true, applying: true))
        XCTAssertNil(LTWSync.outgoing("PLAY", host: false, allowed: false, applying: false))
        XCTAssertEqual(LTWSync.outgoing("SET_QUEUE", host: false, allowed: true, applying: false), "REQUEST_SET_QUEUE")
        XCTAssertEqual(LTWSync.outgoing("SEEK", host: true, allowed: true, applying: false), "SEEK")
    }

    func testInviteRoundTrip() throws {
        let url = try XCTUnwrap(ListenTogetherInviteParser.buildInviteURL(roomId: "abc123", inviterNickname: "测试",
            baseUrl: ListenTogetherServerPreset.defaultServerURL, joinSecret: "test-only"))
        let invite = try XCTUnwrap(ListenTogetherInviteParser.parse(rawText: "一起听 \(url.absoluteString)"))
        XCTAssertEqual(invite.roomId, "ABC123")
        XCTAssertEqual(invite.joinSecret, "test-only")
        XCTAssertEqual(invite.baseUrl, "https://neriplayer.hancat.work")
    }

    func testServerPresetMigrationMatrix() {
        XCTAssertEqual(ListenTogetherServerPreset.allCases, [.defaultServer, .custom])
        XCTAssertEqual(ListenTogetherServerPreset.defaultServer.displayName, "默认服务器")
        XCTAssertEqual(ListenTogetherServerPreset.custom.displayName, "自定义服务器")
        XCTAssertEqual(ListenTogetherServerPreset.defaultServerURL, "https://neriplayer.hancat.work")
        XCTAssertEqual(ListenTogetherServerPreset.defaultServer.presetURL, "https://neriplayer.hancat.work")
        XCTAssertNil(ListenTogetherServerPreset.custom.presetURL)

        // 旧 authorLegacy / defaultServer / nil / 未知 -> defaultServer
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: nil, storedCustomURL: nil),
            .init(preset: .defaultServer, customServerURL: "")
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "authorLegacy", storedCustomURL: nil),
            .init(preset: .defaultServer, customServerURL: "")
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "authorLegacy", storedCustomURL: "https://saved.example.com"),
            .init(preset: .defaultServer, customServerURL: "https://saved.example.com")
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "defaultServer", storedCustomURL: ""),
            .init(preset: .defaultServer, customServerURL: "")
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "legacyUnknown", storedCustomURL: "https://keep.example.com"),
            .init(preset: .defaultServer, customServerURL: "https://keep.example.com")
        )

        // 旧 userWorkers -> custom；customServerURL 始终使用旧 workers 地址，若存在不同的休眠自定义地址则单独保留
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "userWorkers", storedCustomURL: nil),
            .init(preset: .custom, customServerURL: ListenTogetherServerPreset.legacyUserWorkersURL)
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "userWorkers", storedCustomURL: "   "),
            .init(preset: .custom, customServerURL: ListenTogetherServerPreset.legacyUserWorkersURL)
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "userWorkers", storedCustomURL: "https://my.workers.dev"),
            .init(
                preset: .custom,
                customServerURL: ListenTogetherServerPreset.legacyUserWorkersURL,
                preservedCustomServerURL: "https://my.workers.dev"
            )
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(
                storedPresetRaw: "userWorkers",
                storedCustomURL: ListenTogetherServerPreset.legacyUserWorkersURL
            ),
            .init(
                preset: .custom,
                customServerURL: ListenTogetherServerPreset.legacyUserWorkersURL,
                preservedCustomServerURL: nil
            )
        )

        // 旧 custom -> 保持 custom；缺键回退旧 workers 地址，显式空串/纯空白保持空串，已有地址保持不变
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "custom", storedCustomURL: "https://custom.example.org"),
            .init(preset: .custom, customServerURL: "https://custom.example.org")
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "custom", storedCustomURL: nil),
            .init(preset: .custom, customServerURL: ListenTogetherServerPreset.legacyUserWorkersURL)
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "custom", storedCustomURL: ""),
            .init(preset: .custom, customServerURL: "")
        )
        XCTAssertEqual(
            ListenTogetherServerPreset.migrate(storedPresetRaw: "custom", storedCustomURL: "   "),
            .init(preset: .custom, customServerURL: "")
        )
    }
}

private final class FailedInviteProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
    override func stopLoading() {}
}

extension ListenTogetherProtocolTests {
    @MainActor
    func testFailedInviteKeepsServer() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailedInviteProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let manager = ListenTogetherManager(session: session)
        let preset = manager.serverPreset
        let custom = manager.customServerURL
        await manager.joinRoom(roomId: "ABC123", overrideBaseUrl: "https://invite.invalid")
        XCTAssertNotNil(manager.errorMessage)
        XCTAssertFalse(manager.isInRoom)
        XCTAssertEqual(manager.serverPreset, preset)
        XCTAssertEqual(manager.customServerURL, custom)
    }

    func testWorkerNickname() {
        XCTAssertEqual(LTWIdentity.nickname("Echo 听众"), "Echo听众")
        XCTAssertEqual(LTWIdentity.nickname(" 🎧 A_1、中文é!"), "A1中文")
        XCTAssertEqual(LTWIdentity.nickname(" ! ", host: true), "Echo房主")
        XCTAssertEqual(LTWIdentity.nickname(""), "Echo听众")
        XCTAssertEqual(LTWIdentity.nickname(String(repeating: "字", count: 25)).count, 24)
        XCTAssertEqual(LTWIdentity.nickname(String(repeating: "𠀀", count: 13)).utf16.count, 24)
    }

    func testRejoinSecretsAreScopedAndCleared() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = "https://example.org"
        let first = LTWMemberSecrets(defaults: defaults, userUuid: "u1")
        first[server + "/", "abc123"] = "member"
        let next = LTWMemberSecrets(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), userUuid: "u1")
        XCTAssertEqual(next[server, "ABC123"], "member")
        XCTAssertNil(next["https://other.example.org", "ABC123"])
        XCTAssertNil(next[server, "DEF456"])
        XCTAssertNil(LTWMemberSecrets(defaults: defaults, userUuid: "u2")[server, "ABC123"])
        next[server, "ABC123"] = nil
        XCTAssertNil(first[server, "ABC123"])
        first[server, "DEF456"] = "another"
        first.clear()
        XCTAssertNil(next[server, "DEF456"])
    }

    func testWelcomeAndControlFollowPolicy() {
        func follow(_ cause: LTWCause?, listener: Bool = false, committed: Bool = false) -> Bool {
            LTWSync.shouldFollow(listener: listener, cause: cause, userUuid: "me", committed: committed)
        }
        XCTAssertFalse(follow(nil))
        XCTAssertTrue(follow(nil, listener: true))
        XCTAssertFalse(follow(LTWCause(userUuid: "me", type: "HEARTBEAT")))
        XCTAssertTrue(follow(LTWCause(userUuid: "other", type: "PAUSE")))
        XCTAssertTrue(follow(LTWCause(userUuid: "me", type: "SEEK"), committed: true))
        XCTAssertTrue(follow(LTWCause(userUuid: "me", type: "MEMBER_LEFT")))
    }

    func testLateLinkAndSupersededSeek() {
        XCTAssertFalse(LTWSync.needsReload(changed: false, newLinks: true, resolved: true))
        XCTAssertTrue(LTWSync.needsReload(changed: false, newLinks: true, resolved: false))
        XCTAssertTrue(LTWSync.needsReload(changed: true, newLinks: false, resolved: true))
        XCTAssertEqual(LTWSync.pendingAfterSeek(32, completed: 12), 32)
        XCTAssertEqual(LTWSync.pendingAfterSeek(0, completed: nil), 0)
        XCTAssertNil(LTWSync.pendingAfterSeek(32, completed: 32))
    }

    func testSharedLinksRejectLocalDestinations() throws {
        for host in ["localhost.", "audio.localhost", "audio.local", "127.0.0.1", "127.1", "2130706433",
                     "10.1.1.1", "169.254.169.254", "172.16.0.1", "172.31.255.255", "192.168.0.1",
                     "[::1]", "[fc00::1]", "[fe80::1]", "[::ffff:127.0.0.1]"] {
            XCTAssertFalse(LTWMedia.webURL(try XCTUnwrap(URL(string: "http://\(host)/audio"))), host)
        }
        XCTAssertTrue(LTWMedia.webURL(try XCTUnwrap(URL(string: "https://172.32.0.1/audio"))))
    }
}
