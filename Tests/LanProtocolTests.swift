import XCTest
@testable import Echo

final class LanProtocolTests: XCTestCase {
    private let media = "12345678-1234-1234-1234-123456789abc"
    private func decode(_ s: String) throws -> LanMessage { try LanCodec.decode(Data(s.utf8)) }
    private func track(_ number: Int = 1) -> LTWTrack {
        LTWTrack.lan(Song(platform: .netease, platformId: "\(number)", title: "歌曲", artist: "Echo",
                          album: nil, coverURL: nil, duration: 120, raw: [:]))
    }

    func testAndroidEnvelopesAndMissingDefaults() throws {
        // LanCodecTest.kt, LanWebSocketTransportTest.kt and LanRoomEngine.loadMessage.
        let frames = [
            #"{"type":"HELLO","protocolVersion":9,"roomId":"room","name":"Member"}"#,
            #"{"type":"LAN_PERMISSIONS","permissions":{"seek":false}}"#,
            #"{"type":"NTP_REQUEST","t0":1.25,"probeGroupId":3,"probeGroupIndex":1}"#,
            #"{"type":"WELCOME","protocolVersion":9,"room":{"id":"room","name":"Room","members":[{"clientId":"a","username":"A","isAdmin":true}],"permissions":{"next":false,"seek":true}},"clientId":"a","mediaPort":9000,"mediaToken":"token"}"#,
            #"{"type":"ROOM_EVENT","event":{"type":"LOAD_AUDIO_SOURCE","revision":5,"loadGeneration":5,"trackTimeSeconds":3.25,"track":{"stableKey":"netease:1","channelId":"netease","audioId":"1","name":"Song","artist":"A"},"streamResource":{"mediaId":"12345678-1234-1234-1234-123456789abc","mimeType":"audio/mpeg"}}}"#,
            #"{"type":"LAN_QUEUE_EDIT","queueEdit":{"type":"STEP","placement":"next","requestId":"a_1"}}"#,
            #"{"type":"LAN_OUTPUT_READY","revision":5,"loadGeneration":5,"mediaId":"12345678-1234-1234-1234-123456789abc","clientCompensationMs":10.5,"clientNudgeMs":-10}"#
        ]
        for frame in frames {
            let value = try decode(frame)
            XCTAssertEqual(try LanCodec.decode(LanCodec.encode(value)), value)
        }
        XCTAssertEqual(try decode(frames[3]).room?.permissions, LanPermissions(seek: false))
        XCTAssertEqual(try decode(frames[3]).room?.members.first?.volume, 1)
        XCTAssertEqual(try decode(frames[4]).event?.track?.durationMs, 0)
        XCTAssertEqual(try decode(#"{"type":"NEW","future":3}"#).type, "NEW")
        XCTAssertThrowsError(try decode(#"{"type":"PLAY","trackTimeSeconds":1e999}"#))
        XCTAssertThrowsError(try LanCodec.encode(LanMessage(type: "HELLO", name: String(repeating: "中", count: 30_000))))
        XCTAssertThrowsError(try decode(#"{"type":"LAN_QUEUE_STATE","queueState":{"currentId":"1"}}"#))
        XCTAssertFalse(LanSessionPolicy.validName(String(repeating: "🎧", count: 13)))
    }

    func testDecodedRoomAndMemberVolumesStayInRange() throws {
        let message = try decode("""
        {"type":"WELCOME","room":{"id":"r","name":"R","volume":1e38,"members":[
            {"clientId":"a","username":"A","volume":-1e38},
            {"clientId":"b","username":"B","volume":1e38},
            {"clientId":"c","username":"C","volume":0.25}
        ]}}
        """)
        let room = try XCTUnwrap(message.room)
        XCTAssertEqual(room.volume, 1)
        XCTAssertEqual(room.members.map(\.volume), [0, 1, 0.25])
        XCTAssertThrowsError(try decode(#"{"type":"WELCOME","room":{"id":"r","name":"R","volume":"NaN"}}"#))
    }

    func testCloudChannelsCanStartLanQueue() throws {
        let platforms: [Platform] = [.qq, .kugou, .kuwo, .migu, .netease, .bilibili]
        let tracks = platforms.map { platform in
            let song = Song(platform: platform, platformId: "1", title: "歌曲", artist: "Echo",
                            album: nil, coverURL: nil, duration: 120, raw: [:])
            return LTWTrack.lan(LTWTrack(song: song).toSong())
        }
        XCTAssertEqual(tracks.map(\.stableKey), ["lx-tx:1", "lx-kg:1", "lx-kw:1", "lx-mg:1", "netease:1", "bilibili:1"])
        var queue = LanRoomQueue()
        _ = try queue.edit(LanQueueEdit(type: "INITIAL", tracks: tracks, currentIndex: 0), host: true, allowed: true)
        XCTAssertEqual(queue.state.entries.map(\.track), tracks)
    }

    func testPairsRequireSixteenGoodGroupsAndSelectLowestRtt() {
        var clock = LanNtpEstimator()
        for group in 0...16 {
            let rtt = group == 4 ? 2.0 : 10.0
            for part in 0...1 {
                let t = Double(100 * group + 25 * part)
                let arrival = t + (part == 1 && group < 2 ? (group == 0 ? 61 : 60) : 55)
                let m = LanMessage(type: "NTP_RESPONSE", t0: t, t1: arrival, t2: arrival + 1,
                                   probeGroupId: group, probeGroupIndex: part)
                XCTAssertEqual(clock.response(m, received: t + 1 + rtt), group > 0 && part == 1)
            }
            XCTAssertEqual(clock.synced, group == 16)
        }
        XCTAssertEqual(clock.offset, 54)
        XCTAssertEqual(clock.rtt, 9.5, accuracy: 0.001)
    }

    func testScheduleCompensationAndLateJoin() {
        XCTAssertEqual(LanSchedule.executionDelay(rtt: 20, compensation: 800, committed: true), 1400)
        let plan = LanSchedule.play(now: 100, offset: 30, nudge: 50, lead: 20, target: 1000, position: 4)
        XCTAssertEqual(plan.hostTime, 900)
        XCTAssertEqual(plan.position, 4)
        let late = LanSchedule.play(now: 1200, offset: 0, nudge: 0, lead: 0, target: 1000, position: 4)
        XCTAssertEqual(late.hostTime, 1450)
        XCTAssertEqual(late.position, 4.45, accuracy: 0.001)
    }

    func testChunkAckOrderDuplicatesAndTimeout() throws {
        let rows = (1...700).map { LanQueueEntry(id: String($0), track: track($0)) }
        let m = LanMessage(type: "LAN_QUEUE_STATE", queueState: LanQueueState(revision: 1, entries: rows, currentId: "1"))
        let frames = try LanCodec.frames(m)
        XCTAssertGreaterThan(frames.count, 2)
        var sender = LanQueueSender()
        var receiver = LanQueueAssembler()
        try sender.enqueue(frames)
        var result: LanMessage?
        var replies = [LanQueueAck]()
        for (i, frame) in frames.enumerated() {
            let time = Double(i * 30)
            XCTAssertEqual(try sender.poll(time), frame)
            let chunk = try XCTUnwrap(frame.queueChunk)
            XCTAssertLessThanOrEqual(try LanCodec.encode(frame).count, 65_536)
            sender.acknowledge(LanQueueAck(transferId: "wrong", index: i), now: time)
            XCTAssertNil(try sender.poll(time + 1))
            XCTAssertEqual(sender.retryAfter(now: time + 1), 4999)
            result = try receiver.accept(chunk, now: time) { if let ack = $0.queueAck { replies.append(ack) } }
            XCTAssertEqual(replies.last?.index, i)
            sender.acknowledge(try XCTUnwrap(replies.last), now: time)
            XCTAssertNil(try sender.poll(time + 24))
            XCTAssertEqual(sender.retryAfter(now: time + 24), i + 1 < frames.count ? 1 : nil)
            XCTAssertNil(sender.retryAfter(now: time + 25))
        }
        XCTAssertEqual(result, m)
        let first = try XCTUnwrap(frames.first?.queueChunk)
        var duplicates = 0
        XCTAssertNil(try receiver.accept(first, now: 1000) { _ in duplicates += 1 })
        XCTAssertEqual(duplicates, 1)
        receiver = LanQueueAssembler()
        _ = try receiver.accept(first, now: 0) { _ in }
        XCTAssertThrowsError(try receiver.accept(first, now: 15_000) { _ in XCTFail() })
        try sender.enqueue(frames)
        _ = try sender.poll(2000)
        XCTAssertThrowsError(try sender.poll(7000))
    }

    private final class Wire {
        var now = 100.0
        var sent = [(String, LanMessage)]()
        lazy var engine = LanRoomEngine(id: "room", name: "Room", owner: "host", permissions: LanPermissions(),
                                        clock: { [unowned self] in self.now },
                                        send: { [unowned self] in self.sent.append(($0, $1)) })
        func last(_ type: String, peer: String = "guest") -> LanMessage? {
            sent.last { $0.0 == peer && $0.1.type == type }?.1
        }
    }

    private func loadedRoom() throws -> Wire {
        let wire = Wire()
        let engine = wire.engine
        XCTAssertTrue(engine.join("guest", name: "Member", volume: 1, port: 8888, token: "private"))
        try engine.start(tracks: [track(), track(2)], index: 0, repeatMode: 2, shuffle: false, at: 2, playing: true)
        let resource = LanStreamResource(mediaId: media, mimeType: "audio/mp4")
        let publication = LanMessage(type: "LAN_STREAM_PUBLISHED", streamResource: resource, loadGeneration: 1)
        engine.request("guest", publication)
        XCTAssertNil(engine.stream)
        engine.request("host", publication)
        return wire
    }

    func testSeekUsesRoomDurationAndCapsAtOneDay() throws {
        let wire = try loadedRoom()
        var claimed = track()
        claimed.durationMs = .max
        let seek = LanMessage(type: "PLAY", track: claimed, trackTimeSeconds: 100_000, intent: "SEEK")
        wire.engine.request("guest", seek)
        XCTAssertEqual(wire.engine.room.playback.positionSeconds, 120)
        for duration: Int64 in [0, .max] {
            let other = Wire()
            var current = track()
            current.durationMs = duration
            try other.engine.start(tracks: [current], index: 0, repeatMode: 0, shuffle: false, at: 0, playing: false)
            other.engine.request("host", seek)
            XCTAssertEqual(other.engine.room.playback.positionSeconds, 86_400)
        }
    }

    func testBothBarriersWithFakeTransport() throws {
        let wire = try loadedRoom()
        let engine = wire.engine
        let event = try XCTUnwrap(wire.sent.first { $0.0 == "guest" && $0.1.event?.type == "LOAD_AUDIO_SOURCE" }?.1)
        XCTAssertEqual(event.admission(nil), .wait)
        XCTAssertEqual(event.admission(engine.queue.state), .apply)
        let load = try XCTUnwrap(event.event)
        var listener = LanPlaybackBarrier()
        XCTAssertTrue(listener.load(LanMessage(type: load.type, streamResource: load.streamResource, revision: load.revision,
                                               track: load.track, trackTimeSeconds: load.trackTimeSeconds, loadGeneration: load.loadGeneration)))
        XCTAssertNil(listener.ready(1, synced: false))
        let ready = try XCTUnwrap(listener.ready(1, synced: true))
        engine.request("guest", ready)
        XCTAssertNil(wire.last("LAN_ARM_PLAYBACK"))
        engine.request("host", ready)
        let arm = try XCTUnwrap(wire.last("LAN_ARM_PLAYBACK"))
        XCTAssertTrue(listener.arm(arm))
        let output = try XCTUnwrap(listener.outputReady(1, latency: 60, nudge: -10))
        engine.request("guest", output)
        var stale = output
        stale.revision = 0
        engine.request("host", stale)
        XCTAssertNil(wire.last("SCHEDULED_ACTION"))
        engine.request("host", output)
        let action = try XCTUnwrap(wire.last("SCHEDULED_ACTION"))
        XCTAssertEqual(action.serverTimeToExecute, 1100)
        XCTAssertEqual(action, wire.last("SCHEDULED_ACTION", peer: "host"))
        XCTAssertTrue(listener.schedule(action, synced: true))
        var unarmed = LanPlaybackBarrier()
        XCTAssertFalse(unarmed.schedule(action, synced: true))
        wire.now = 2100
        engine.request("guest", LanMessage(type: "PAUSE"))
        XCTAssertEqual(engine.room.playback.positionSeconds, 3)
        XCTAssertTrue(listener.hold(try XCTUnwrap(wire.last("LAN_HOLD"))))
        XCTAssertEqual(listener.mediaId, media)
        XCTAssertNil(listener.failed("SYNC_FAILED"))
        var late = action
        late.intent = "FALLBACK"
        late.revision = listener.revision
        XCTAssertFalse(listener.schedule(late, synced: true))
        XCTAssertFalse(listener.schedule(action, synced: true))
        engine.request("guest", LanMessage(type: "SYNC"))
        XCTAssertEqual(wire.last("LAN_PAUSED_STATE")?.trackTimeSeconds, 3)
        XCTAssertTrue(listener.hold(LanMessage(type: "LAN_HOLD", mediaId: media, revision: 3, track: track(2))))
        XCTAssertNil(listener.mediaId)
    }

    func testNaturalEndSchedulesPauseAtZeroWithoutReloading() throws {
        let wire = Wire()
        let engine = wire.engine
        try engine.start(tracks: [track()], index: 0, repeatMode: 0, shuffle: false, at: 7, playing: true)
        let resource = LanStreamResource(mediaId: media, mimeType: "audio/mpeg")
        engine.request("host", LanMessage(type: "LAN_STREAM_PUBLISHED", streamResource: resource, loadGeneration: 1))
        var listener = LanPlaybackBarrier()
        XCTAssertTrue(listener.load(LanMessage(type: "LOAD_AUDIO_SOURCE", streamResource: resource, revision: 1,
                                               track: track(), trackTimeSeconds: 7, loadGeneration: 1)))
        engine.request("host", try XCTUnwrap(listener.ready(1, synced: true)))
        XCTAssertTrue(listener.arm(try XCTUnwrap(wire.last("LAN_ARM_PLAYBACK", peer: "host"))))
        engine.request("host", try XCTUnwrap(listener.outputReady(1, latency: 0, nudge: 0)))
        XCTAssertTrue(listener.schedule(try XCTUnwrap(wire.last("SCHEDULED_ACTION", peer: "host")), synced: true))
        wire.sent.removeAll()
        engine.request("host", LanMessage(type: "LAN_TRACK_FINISHED", mediaId: media, revision: 1,
                                          audioSource: track().stableKey, lastInPlaylist: true))
        XCTAssertNil(wire.last("LAN_HOLD", peer: "host"))
        XCTAssertTrue(listener.schedule(try XCTUnwrap(wire.last("SCHEDULED_ACTION", peer: "host")), synced: true))
        XCTAssertEqual(listener.stage, .paused)
        XCTAssertEqual(listener.position, 0)
        XCTAssertEqual(listener.revision, 2)
    }

    func testArmTimeoutFallbackAndLoadTimeoutDiffer() throws {
        let wire = try loadedRoom()
        for id in ["host", "guest"] { wire.engine.request(id, LanMessage(type: "AUDIO_SOURCE_READY", mediaId: media, loadGeneration: 1)) }
        wire.now += 30_001
        wire.engine.tick()
        let fallback = try XCTUnwrap(wire.last("SCHEDULED_ACTION"))
        XCTAssertEqual(fallback.intent, "FALLBACK")
        XCTAssertNil(fallback.loadGeneration)
        XCTAssertEqual(fallback.revision, 2)
        wire.engine.request("guest", LanMessage(type: "LAN_LOAD_FAILED", mediaId: media, revision: 2, loadGeneration: 2, code: "SYNC_FAILED"))
        XCTAssertFalse(wire.engine.room.playback.playing)
        let other = try loadedRoom()
        other.now += 30_001
        other.engine.tick()
        XCTAssertEqual(other.last("LAN_ERROR")?.code, "LOAD_TIMEOUT")
        XCTAssertNil(other.last("SCHEDULED_ACTION"))
    }

    func testPermissionsQueueEditsAndLeave() throws {
        let wire = try loadedRoom()
        let engine = wire.engine
        engine.request("host", LanMessage(type: "LAN_PERMISSIONS", permissions: LanPermissions(playPause: false, seek: false)))
        engine.request("guest", LanMessage(type: "PAUSE"))
        XCTAssertEqual(wire.last("LAN_ERROR")?.code, "DENIED")
        let step = LanMessage(type: "LAN_QUEUE_EDIT", queueEdit: LanQueueEdit(type: "STEP", placement: "next", requestId: "test"))
        engine.request("guest", step)
        XCTAssertEqual(wire.last("LAN_QUEUE_EDIT_RESULT")?.queueEditResult?.code, "DENIED")
        engine.request("guest", LanMessage(type: "LAN_MEMBER_VOLUME", clientId: "guest", volume: 0.3))
        XCTAssertEqual(engine.room.members.last?.volume, 0.3)
        engine.request("guest", LanMessage(type: "SET_GLOBAL_VOLUME", volume: 0.2))
        XCTAssertEqual(engine.room.volume, 1)
        engine.request("host", LanMessage(type: "LAN_PERMISSIONS", permissions: LanPermissions(volume: true)))
        engine.request("guest", step)
        XCTAssertEqual(engine.queue.current?.track, track(2))
        XCTAssertEqual(wire.last("LAN_QUEUE_EDIT_RESULT")?.queueEditResult?.revision, 2)
        engine.leave("guest")
        XCTAssertFalse(engine.room.playback.preparing)
        XCTAssertEqual(engine.room.members.count, 1)
    }

    func testLivenessReactivationAndClose() {
        var live = LanPeerLiveness(silence: 15_000)
        XCTAssertEqual(live.check(now: 15_000, last: 0), .healthy)
        XCTAssertEqual(live.check(now: 16_000, last: 0), .probe)
        XCTAssertEqual(live.check(now: 60_000, last: 0), .probe)
        XCTAssertEqual(live.check(now: 65_000, last: 0), .expired)
        XCTAssertNil(LanSessionPolicy.retryDelay(closeCode: 4000, attempt: 1, jitter: 0))
        XCTAssertEqual(LanSessionPolicy.retryDelay(closeCode: 1006, attempt: 32, jitter: 0), 10)
    }

    func testAddressBonjourAndExclusion() throws {
        let address = try XCTUnwrap(LanAddress("192.168.1.5:8123"))
        XCTAssertEqual(address.socket?.absoluteString, "ws://192.168.1.5:8123/ws")
        XCTAssertEqual(LanAddress("ws://[::1]:9030/ws")?.port, 9030)
        XCTAssertNil(LanAddress("http://a@host:9"))
        XCTAssertNil(LanAddress("host:99999"))
        XCTAssertNil(LanAddress("https://host:80"))
        XCTAssertEqual(LanDiscoveredRoom(txt: ["room":"a","version":"9","name":"房间"], service: "Echo", address: address)?.name, "房间")
        XCTAssertNil(LanDiscoveredRoom(txt: ["room":"a","version":"8"], service: "Echo", address: address))
        for route: ListeningRoute in [.cloud, .lan, .dlna] {
            XCTAssertEqual(ListeningAdmission.check(route, cloud: false, lan: false, dlna: false), .allowed)
            if route != .cloud { XCTAssertEqual(ListeningAdmission.check(route, cloud: true, lan: false, dlna: false), .blocked(.cloud)) }
            if route != .lan { XCTAssertEqual(ListeningAdmission.check(route, cloud: false, lan: true, dlna: false), .blocked(.lan)) }
            if route != .dlna { XCTAssertEqual(ListeningAdmission.check(route, cloud: false, lan: false, dlna: true), .blocked(.dlna)) }
        }
    }

    func testPrivateIdentityAndMetadataRoundTrip() throws {
        let hash = String(repeating: "f", count: 64)
        let local = Song(platform: .netease, platformId: "local-1", title: "本地", artist: "Echo", album: "album",
                         coverURL: URL(fileURLWithPath: "/private/cover.png"), duration: 10,
                         raw: ["localHash":hash, "localFile":"private.mp3"])
        let wire = LTWTrack.lan(local)
        XCTAssertEqual(wire.stableKey, "local:" + hash)
        XCTAssertNil(wire.coverUrl)
        XCTAssertNil(wire.mediaUri)
        let lines = [LyricLine(id: 0, time: 1, text: "🎧听",
                               words: [LyricWord(time: 1, duration: 0.5, text: "🎧"), LyricWord(time: 1.5, duration: 0.5, text: "听")],
                               translation: "listen", romanization: "ting", endTime: 2)]
        let p = LanSharedPresentation.make(local, lines: lines, offset: -0.5, cover: nil)
        let decoded = try JSONDecoder().decode(LanSharedPresentation.self, from: p.encoded())
        XCTAssertEqual(decoded.lyricOffsetMs, -500)
        XCTAssertEqual(decoded.lyrics.first?.words?.first?.charCount, 2)
        XCTAssertEqual(decoded.lines, lines)
        var q = LanRoomQueue()
        XCTAssertThrowsError(try q.edit(LanQueueEdit(type: "INSERT", tracks: [wire], placement: "end"), host: false, allowed: true))
    }

    func testQueueOccurrenceIDsAndStaleReorder() throws {
        var q = LanRoomQueue()
        _ = try q.edit(LanQueueEdit(type: "INITIAL", tracks: [track(),track(),track(2)], currentIndex: 1), host: true, allowed: true)
        XCTAssertEqual(q.current?.id, "2")
        _ = try q.edit(LanQueueEdit(type: "MOVE", targetId: "2", placement: "prepend"), host: false, allowed: true)
        XCTAssertEqual(q.state.entries.map(\.id), ["2","1","3"])
        XCTAssertThrowsError(try q.edit(LanQueueEdit(type: "REORDER", baseRevision: 1, ids: ["1","2","3"]), host: false, allowed: true))
        _ = try q.edit(LanQueueEdit(type: "REMOVE", ids: ["2"]), host: true, allowed: true)
        XCTAssertEqual(q.current?.id, "1")
        _ = try q.edit(LanQueueEdit(type: "MODE", repeatMode: 1), host: true, allowed: true)
        XCTAssertEqual(q.next("next", natural: true)?.id, "1")
        XCTAssertEqual(q.next("next")?.id, "3")
    }

    func testTransferBudgetAndStaleReadiness() throws {
        let wire = Wire()
        try wire.engine.start(tracks: [track()], index: 0, repeatMode: 2, shuffle: false, at: 0, playing: false)
        let complete = LanStreamResource(mediaId: media, mimeType: "audio/mpeg", byteLength: 1024,
                                         sha256: String(repeating: "f", count: 64))
        wire.engine.request("host", LanMessage(type: "LAN_STREAM_PUBLISHED", streamResource: complete, loadGeneration: 1))
        wire.now += 29_000
        wire.engine.request("host", LanMessage(type: "LAN_TRANSFER_PROGRESS", mediaId: media, loadGeneration: 1, receivedBytes: 100, totalBytes: 1024))
        wire.now += 2000
        wire.engine.tick()
        XCTAssertTrue(wire.engine.room.playback.preparing)
        wire.engine.request("host", LanMessage(type: "AUDIO_SOURCE_READY", mediaId: media, loadGeneration: 0))
        XCTAssertTrue(wire.engine.room.playback.preparing)
        wire.engine.request("host", LanMessage(type: "AUDIO_SOURCE_READY", mediaId: media, loadGeneration: 1))
        XCTAssertEqual(wire.last("SCHEDULED_ACTION", peer: "host")?.scheduledAction?.type, "PAUSE")
        XCTAssertNil(wire.last("LAN_ARM_PLAYBACK", peer: "host"))
    }

    func testNudgeBoundsResetAndLargeCompensation() throws {
        XCTAssertEqual(LanSessionPolicy.maxNudgeMs, 5_000)
        XCTAssertEqual(LanSessionPolicy.maxNudgeDeltaMs, 10_000)
        XCTAssertEqual(LanSessionPolicy.maxEngineCompensationMs, 5_500)

        XCTAssertEqual(LanSessionPolicy.clampedNudge(-6_000), -5_000)
        XCTAssertEqual(LanSessionPolicy.clampedNudge(-5_000), -5_000)
        XCTAssertEqual(LanSessionPolicy.clampedNudge(0), 0)
        XCTAssertEqual(LanSessionPolicy.clampedNudge(5_000), 5_000)
        XCTAssertEqual(LanSessionPolicy.clampedNudge(6_000), 5_000)

        XCTAssertEqual(LanSessionPolicy.appliedNudge(current: 5_000, delta: 500), 5_000)
        XCTAssertEqual(LanSessionPolicy.appliedNudge(current: -5_000, delta: -500), -5_000)
        XCTAssertEqual(LanSessionPolicy.appliedNudge(current: 5_000, delta: -5_000), 0)
        XCTAssertEqual(LanSessionPolicy.appliedNudge(current: -5_000, delta: 5_000), 0)
        XCTAssertEqual(LanSessionPolicy.appliedNudge(current: 5_000, delta: -10_000), -5_000)
        XCTAssertEqual(LanSessionPolicy.appliedNudge(current: -5_000, delta: 10_000), 5_000)

        // 房主端补偿上限 5500ms（超限钳制在 5500ms，起播提前量 = 5500 + 600 = 6100ms）
        let wire = try loadedRoom()
        let engine = wire.engine
        for id in ["host", "guest"] {
            engine.request(id, LanMessage(type: "AUDIO_SOURCE_READY", mediaId: media, loadGeneration: 1))
        }
        engine.request("guest", LanMessage(type: "LAN_OUTPUT_READY", mediaId: media, revision: 1,
                                           loadGeneration: 1, clientCompensationMs: 6_500, clientNudgeMs: 5_000))
        engine.request("host", LanMessage(type: "LAN_OUTPUT_READY", mediaId: media, revision: 1,
                                          loadGeneration: 1, clientCompensationMs: 100, clientNudgeMs: 0))
        let action = try XCTUnwrap(wire.last("SCHEDULED_ACTION"))
        XCTAssertEqual(action.serverTimeToExecute, wire.now + 6_100)
    }

    @MainActor
    func testLanManagerNudgeBoundsAndReset() {
        let manager = LanListenTogetherManager.shared
        let originalNudge = manager.nudgeMs
        let defaultsKey = "echo.lan.nudge"
        let originalStored = UserDefaults.standard.object(forKey: defaultsKey)
        defer {
            manager.resetNudge()
            if originalNudge != 0 {
                manager.nudge(originalNudge)
            }
            if let originalStored {
                UserDefaults.standard.set(originalStored, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }

        manager.resetNudge()
        XCTAssertEqual(manager.nudgeMs, 0)
        manager.nudge(6_000)
        XCTAssertEqual(manager.nudgeMs, 5_000)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: defaultsKey), 5_000)
        manager.resetNudge()
        XCTAssertEqual(manager.nudgeMs, 0)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: defaultsKey), 0)
        manager.nudge(-6_000)
        XCTAssertEqual(manager.nudgeMs, -5_000)
        manager.resetNudge()
        XCTAssertEqual(manager.nudgeMs, 0)
    }

    func testLanVolumeOrderingCancelsAndFlushes() {
        var order = LanVolumeOrderState()

        // 房间音量变更时取消所有排队中的成员音量
        order.queueMember("a", 0.3)
        XCTAssertEqual(order.cancelQueuedMembersForRoomChange(), ["a"])
        XCTAssertNil(order.takeQueuedMember("a"))

        // 成员音量变更前冲刷排队中的房间音量，且仅返回一次
        order.queueRoom(0.5)
        XCTAssertEqual(order.flushQueuedRoomForMemberChange(), 0.5)
        XCTAssertNil(order.flushQueuedRoomForMemberChange())

        // 防抖提交按最新意图序列号及 pending 一致性判定
        order.noteRoomIntent()
        order.noteMemberIntent("a")
        XCTAssertFalse(order.debouncedRoomApplies(value: 0.5, pending: 0.5))
        XCTAssertTrue(order.debouncedMemberApplies(id: "a", value: 0.3, pending: 0.3))
        XCTAssertFalse(order.debouncedMemberApplies(id: "a", value: 0.3, pending: 0.2))
        XCTAssertFalse(order.debouncedMemberApplies(id: "a", value: 0.3, pending: nil))

        order.noteRoomIntent()
        XCTAssertFalse(order.debouncedMemberApplies(id: "a", value: 0.3, pending: 0.3))
        XCTAssertTrue(order.debouncedRoomApplies(value: 0.5, pending: 0.5))
        XCTAssertFalse(order.debouncedRoomApplies(value: 0.5, pending: 0.4))
        XCTAssertFalse(order.debouncedRoomApplies(value: 0.5, pending: nil))
    }
}
