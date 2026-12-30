import XCTest
@testable import Echo

final class Batch105Tests: XCTestCase {
    private func song(_ id: String) -> Song {
        Song(platform: .netease, platformId: id, title: "Track", artist: "A",
             album: nil, coverURL: nil, duration: 120, raw: [:])
    }

    private var retry = PlaybackProbeRetry()

    private func consume(_ id: String = "a", platform: Platform = .netease, scripts: Bool = true,
                         online: Bool = true, playing: Bool = true, listener: Bool = false,
                         casting: Bool = false, restricted: Bool = false, canUseLX: Bool = true) -> Bool {
        retry.consume(songID: id, platform: platform, hasScripts: scripts, online: online,
                      wantsPlayback: playing, listener: listener, casting: casting,
                      restricted: restricted, canUseLX: canUseLX)
    }

    func testProbeOnceUntilSuccessOrManualReplay() {
        XCTAssertTrue(consume())
        XCTAssertFalse(consume())
        retry.reset()
        XCTAssertTrue(consume())
        XCTAssertTrue(consume("b"))
        XCTAssertFalse(consume("b"))
        retry.reset()
        XCTAssertTrue(consume("b"))
    }

    func testExcludedFailuresDoNotConsumeProbe() {
        XCTAssertFalse(consume(scripts: false))
        XCTAssertFalse(consume(online: false))
        XCTAssertFalse(consume(playing: false))
        XCTAssertFalse(consume(listener: true))
        XCTAssertFalse(consume(casting: true))
        XCTAssertFalse(consume(restricted: true))
        XCTAssertFalse(consume(platform: .ximalaya))
        XCTAssertFalse(consume(platform: .bilibili))
        XCTAssertFalse(consume(canUseLX: false))
        XCTAssertTrue(consume())
    }

    func testProbeBeforeSkippingStillAllowsFourSkips() {
        let songs = (0..<6).map { song(String($0)) }
        var run = PlaybackFailureRun()
        for i in 0..<5 {
            XCTAssertTrue(consume(songs[i].id))
            XCTAssertFalse(consume(songs[i].id))
            let action = run.exhaustedSource(in: songs, current: i, mode: .sequence, excluding: [],
                                             enabled: true, wantsPlayback: true, privateFM: false, casting: false)
            XCTAssertEqual(action, i == 4 ? .limitReached : .skip(to: i + 1))
        }
    }

    func testLocateFirstOccurrenceAndExactQueueRow() {
        let a = song("a"), b = song("b")
        let items = [a, b, a]
        let rows = songRows(items)
        XCTAssertEqual(Set(rows.map(\.id)).count, items.count)
        XCTAssertEqual(SongListRowID.target(in: items, currentID: a.id), rows[0].id)
        XCTAssertEqual(SongListRowID.target(in: items, currentID: a.id, currentIndex: 2), rows[2].id)
        XCTAssertNil(SongListRowID.target(in: items, currentID: nil))
        XCTAssertNil(SongListRowID.target(in: items, currentID: "missing"))
        XCTAssertNil(SongListRowID.target(in: items, currentID: a.id, currentIndex: 1))
        XCTAssertNil(SongListRowID.target(in: items, currentID: a.id, currentIndex: 3))
        XCTAssertNil(SongListRowID.target(in: [], currentID: a.id))
    }

    func testStaleQueueOffsetsAndDestinations() {
        let offsets = IndexSet([0, 2])
        XCTAssertTrue(validSongListEdit(count: 3, offsets: offsets, destination: 3))
        XCTAssertFalse(validSongListEdit(count: 2, offsets: offsets))
        XCTAssertFalse(validSongListEdit(count: 0, offsets: offsets))
        XCTAssertFalse(validSongListEdit(count: 3, offsets: offsets, destination: 4))
        XCTAssertFalse(validSongListEdit(count: 3, offsets: offsets, destination: -1))
    }

    func testResumedLengthOverflow() {
        XCTAssertEqual(CachingResourceLoaderDelegate.combinedLength(offset: 10, count: 20), 30)
        XCTAssertEqual(CachingResourceLoaderDelegate.combinedLength(offset: 1, count: .max - 1), Int64.max)
        XCTAssertNil(CachingResourceLoaderDelegate.combinedLength(offset: 1, count: .max))
        XCTAssertNil(CachingResourceLoaderDelegate.combinedLength(offset: 0, count: -1))
    }

    func testUnrepresentableMediaTimes() {
        for value in [Double.infinity, .nan, .greatestFiniteMagnitude] {
            XCTAssertEqual(XimalayaResumePolicy.formatTime(value), "00:00")
            XCTAssertEqual(DlnaSoap.formatTime(value), "0:00:00")
            XCTAssertEqual(PlayStatsAggregator.roundedMinutes(value), 0)
        }
        XCTAssertEqual(PlayStatsAggregator.roundedMinutes(90), 2)
    }
}

final class Batch105SourceTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        let suite = "echo.test.batch105.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private static let valid: LxScriptBatchImporter.DefaultFetcher = { _ in
        (Data("lx.send('inited', {});".utf8), 200, "text/javascript")
    }

    private func catalog(_ slugs: [String]) throws -> Data {
        try JSONEncoder().encode(slugs.map { ["type": "dir", "name": $0] } + [["type": "file", "name": "readme"]])
    }

    func testDirectoryDiscoveryAndSafety() throws {
        let names = LxDefaultSources.fallback.map(\.slug) + ["doubao"]
        let data = try catalog(names + ["doubao", "../evil", "", "test/a", "%2f", "x?", "空", "foo.bar"])
        let sources = try XCTUnwrap(LxDefaultSources.parseCatalog(data))
        XCTAssertEqual(sources.count, 18)
        XCTAssertEqual(sources.map(\.slug), names)
        for invalid in ["[]", "{}", "bad", #"[{"name":"x"}]"#, #"[{"type":"file","name":"x"}]"#] {
            XCTAssertNil(LxDefaultSources.parseCatalog(Data(invalid.utf8)))
        }
    }

    func testFutureSlugAndExactMirrorsOnly() {
        let source = LxDefaultSource(slug: "New_1-2")
        for url in source.candidateURLs {
            XCTAssertEqual(LxDefaultSources.slug(forURL: url.absoluteString), source.slug)
        }
        for link in ["https://example.org/New_1-2/latest.js", source.canonicalURL + "?custom",
                     source.canonicalURL + "#fragment", source.canonicalURL.replacingOccurrences(of: "New_1-2", with: "../test"),
                     source.canonicalURL.replacingOccurrences(of: "master", with: "mybranch")] {
            XCTAssertFalse(LxDefaultSources.isDefaultURL(link))
        }
        XCTAssertTrue(LxDefaultSources.pendingDefaultSources(defaults: [source], deletedSlugs: [source.slug],
                                                           skippedSlugs: [], existingScripts: []).isEmpty)
    }

    @MainActor
    func testBatchDeletionAndCachedRestoreAfterRestart() async throws {
        let defaults = try makeDefaults()
        let data = try catalog(["doubao", "future", "kept"])
        let store = LxScriptStore(userDefaults: defaults, catalogFetcher: { data }, fetcher: Self.valid)
        await store.ensureDefaultSources()
        let custom = try store.importScript(text: "// custom", name: "Custom")
        let first = try XCTUnwrap(store.scripts.first)
        let second = try XCTUnwrap(store.scripts.first { $0.name == "future" })
        store.setEnabled(id: first.id, enabled: false)
        store.setEnabled(id: custom.id, enabled: false)
        let writes = store.persistCount
        let version = store.orderVersion
        store.delete(ids: [first.id, second.id, custom.id])
        store.delete(ids: [UUID()])
        XCTAssertEqual(store.persistCount, writes + 1)
        XCTAssertEqual(store.orderVersion, version + 1)
        XCTAssertEqual(store.scripts.map(\.name), ["kept"])
        XCTAssertEqual(defaults.stringArray(forKey: "echo.lx.defaults.deleted.v1"), ["doubao", "future"])
        XCTAssertEqual(defaults.stringArray(forKey: "echo.lx.scripts.manualOff.v1"), [])

        let resumed = LxScriptStore(userDefaults: defaults, catalogFetcher: { throw URLError(.timedOut) }, fetcher: Self.valid)
        await resumed.ensureDefaultSources()
        XCTAssertEqual(resumed.scripts.map(\.name), ["kept"])
        await resumed.restoreDefaultSources()
        XCTAssertEqual(resumed.scripts.map(\.name), ["kept", "doubao", "future"])
        XCTAssertEqual(defaults.stringArray(forKey: "echo.lx.defaults.deleted.v1"), [])
        await resumed.restoreDefaultSources()
        XCTAssertTrue(resumed.restoreNotice?.contains("未能获取最新目录") == true)
    }

    @MainActor
    func testDiscoveryEvenWhenAllPreviousDefaultsExist() async throws {
        let defaults = try makeDefaults()
        let initial = LxScriptStore(userDefaults: defaults, catalogFetcher: { Data("[]".utf8) }, fetcher: Self.valid)
        await initial.ensureDefaultSources()
        XCTAssertEqual(initial.scripts.count, 17)
        let names = LxDefaultSources.fallback.map(\.slug) + ["doubao"]
        let data = try catalog(names)
        let startup = LxScriptStore(userDefaults: defaults, catalogFetcher: { data }, fetcher: Self.valid)
        await startup.ensureDefaultSources()
        XCTAssertEqual(startup.scripts.map(\.name), names)
        let next = try catalog(names + ["future"])
        let restore = LxScriptStore(userDefaults: defaults, catalogFetcher: { next }, fetcher: Self.valid)
        await restore.restoreDefaultSources()
        XCTAssertNil(restore.restoreNotice)
        XCTAssertEqual(restore.scripts.last?.name, "future")
        await restore.restoreDefaultSources()
        XCTAssertEqual(restore.restoreNotice, "所有默认音源均已存在")
    }

    @MainActor
    func testDeleteDuringDirectoryRequestWinsOverRestore() async throws {
        let data = try catalog(["future", "again", "new"])
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let store = LxScriptStore(userDefaults: try makeDefaults(), catalogFetcher: {
            signal.finish()
            for await _ in resume {}
            return data
        }, fetcher: Self.valid)
        let original = try store.importScript(text: "//", sourceURL: LxDefaultSource(slug: "future").canonicalURL)
        let link = LxDefaultSource(slug: "again").canonicalURL
        let deleted = try store.importScript(text: "//", sourceURL: link)
        store.delete(id: deleted.id)
        let restore = Task { await store.restoreDefaultSources() }
        for await _ in started {}
        let reimported = try store.importScript(text: "//", sourceURL: link)
        store.delete(ids: [original.id, reimported.id])
        release.finish()
        await restore.value
        XCTAssertEqual(store.scripts.map(\.name), ["new"])
        XCTAssertFalse(store.hasPendingDefaultSources)
    }

    @MainActor
    func testManualProbeWaitsForStartupAndChecksDisabledScripts() async throws {
        let store = LxScriptStore(userDefaults: try makeDefaults())
        let enabled = try store.importScript(text: "//", name: "Active")
        let off = try store.importScript(text: "//", name: "Off")
        store.setEnabled(id: off.id, enabled: false)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let coordinator = LxProbeCoordinator(store: store, isOnline: { true }, yieldToPlayback: {}) {
            scripts, _, beforeEach, report in
            if beforeEach != nil {
                signal.finish()
                for await _ in resume {}
            }
            for script in scripts { await report(script.id, .available(10, ["KG"])) }
        }
        let startup = Task { await coordinator.probeOnStartupIfNeeded() }
        for await _ in started {}
        let releaseStartup = Task { @MainActor in release.finish() }
        let results = await coordinator.probeManually()
        await releaseStartup.value
        let startupResults = await startup.value
        XCTAssertEqual(Set(startupResults.keys), [enabled.id])
        XCTAssertEqual(Set(results.keys), [enabled.id, off.id])
        XCTAssertEqual(store.scripts.first { $0.id == off.id }?.enabled, false)
    }

    private let flower = #"const {EVENT_NAMES,request,on,send} = globalThis['\x6c\x78']; send(EVENT_NAMES.inited,{sources:{kg:{}}});"#
    private let grass = #"const {send,EVENT_NAMES,on} = globalThis["\x6C\x78"]; send(EVENT_NAMES.inited,{sources:{kg:{}}});"#

    private var lxVariants: [String] {
        [flower, grass,
         #"globalThis['\u006c\u0078'].send('inited',{sources:{kg:{}}});"#,
         #"globalThis.\u006C\u0078.send('inited',{sources:{kg:{}}});"#,
         #"const {send} = self.lx; send('inited',{sources:{kg:{}}});"#,
         #"const api = global.lx; api.send('inited',{sources:{kg:{}}});"#,
         #"const api = (window.lx); api.send('inited',{sources:{kg:{}}});"#,
         #"(api => api.send('inited',{sources:{kg:{}}}))(lx);"#]
    }

    func testEscapedLXValidation() {
        for text in lxVariants + [#"globalThis['lx'].send('inited', {})"#, #"globalThis["lx"].EVENT_NAMES"#] {
            XCTAssertNoThrow(try LxScriptBatchImporter.validateScriptText(text, contentType: nil))
        }
        for text in ["<html>" + flower, #"{"lx":"EVENT_NAMES"}"#, "const EVENT_NAMES = {};", "console.log('hello')", "console.log('lx inited')",
                     #"<html>self.lx.send('inited')</html>"#, #"["global.lx.EVENT_NAMES"]"#,
                     #"globalThis['\u006c\u0078x'].send('inited', {})"#, "const api = self.lxOther; api.send('inited', {})",
                     #"globalThis['\x6c\x78'].foo()"#, "const unrelatedlx = 'inited';"] {
            XCTAssertThrowsError(try LxScriptBatchImporter.validateScriptText(text, contentType: nil))
        }
    }

    #if canImport(JavaScriptCore)
    func testEscapedLXProbeAndThrowingExceptionDescription() async {
        for text in lxVariants {
            let result = await LxScriptEngine.probe(LxScript(id: UUID(), name: "LX", text: text, enabled: true))
            guard case .available(_, ["KG"]) = result else { return XCTFail("握手失败 \(result)") }
        }
        let throwing = "lx.EVENT_NAMES; const err = {toString(){throw this}}; throw err;"
        let result = await LxScriptEngine.probe(LxScript(id: UUID(), name: "异常", text: throwing, enabled: true))
        guard case .unavailable = result else { return XCTFail("应安全拒绝异常脚本") }
    }
    #endif
}
