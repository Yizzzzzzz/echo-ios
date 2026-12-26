import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class PlayerBackdropTests: XCTestCase {
    @MainActor
    func testStrengthMigration() throws {
        for (old, expected) in [(-2, 0), (100, 50), (200, 100), (500, 100)] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(old, forKey: "echo.bg.coverBlur.amount")
            for _ in 0..<2 {
                XCTAssertEqual(BackgroundSettingsStore.strength(defaults), Double(expected))
            }
        }
        XCTAssertEqual(PlayerBackdropImageCache.radius(50), 14, accuracy: 0.001)
        XCTAssertGreaterThan(PlayerBackdropImageCache.radius(1), 0.05)
    }

    func testMigrationOnlyOverridesLegacyOnce() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "echo.bg.playerCoverBlur")
        defaults.set(true, forKey: "echo.bg.dynamic")
        XCTAssertEqual(PlayerBackdrop.restore(from: defaults), .blur)
        defaults.set(PlayerBackdrop.off.rawValue, forKey: PlayerBackdrop.key)
        XCTAssertEqual(PlayerBackdrop.restore(from: defaults), .off)
    }

    func testLastToggleWinsAndReactiveRequiresMotion() {
        var mode = PlayerBackdrop.blur
        mode.reactiveEnabled = true
        XCTAssertTrue(mode.dynamicEnabled)
        XCTAssertFalse(mode.blurEnabled)
        mode.reactiveEnabled = false
        XCTAssertEqual(mode, .dynamic)
        mode.reactiveEnabled = true
        mode.dynamicEnabled = false
        XCTAssertEqual(mode, .off)
        mode.blurEnabled = true
        mode.dynamicEnabled = true
        XCTAssertEqual(mode, .dynamic)
        mode.reactiveEnabled = true
        mode.blurEnabled = true
        XCTAssertFalse(mode.reactiveEnabled)
        XCTAssertFalse(mode.dynamicEnabled)
        mode.blurEnabled = false
        XCTAssertEqual(mode, .off)
    }
}

extension PlayerBackdropTests {
    private typealias Request = PlayerBackdropRenderState.Request

    @MainActor
    func testDimmingDoesNotInvalidateBitmapAndBackgroundPreferencesReset() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = BackgroundSettingsStore(defaults: defaults, directory: directory)
        XCTAssertEqual(store.coverBlurAmount, 50)
        store.coverBlurAmount = -1
        XCTAssertEqual(store.coverBlurAmount, 0)
        store.coverBlurAmount = 150
        XCTAssertEqual(store.coverBlurAmount, 100)
        var loads = 0
        let renderer = PlayerBackdropRenderState(cached: { _, _ in nil }, load: { _, _ in
            loads += 1
            return UIImage()
        })
        let url = URL(fileURLWithPath: "/test/cover")
        for darkness in [0.0, 0.4, 0.8] {
            store.coverBlurDarken = darkness
            await renderer.render(.current(store, url: url))
        }
        XCTAssertEqual(loads, 1)
        store.focus = .top
        store.contentMode = .fitBlurred
        let restored = BackgroundSettingsStore(defaults: defaults, directory: directory)
        XCTAssertEqual(restored.focus, .top)
        XCTAssertEqual(restored.contentMode, .fitBlurred)
        restored.restoreDefaults()
        XCTAssertEqual(restored.contentMode, .fill)
        XCTAssertEqual(restored.focus, .center)
        XCTAssertEqual(restored.coverBlurAmount, 50)
    }

    @MainActor
    func testSameCoverRetainedAcrossTwentyModeCycles() async {
        let url = URL(string: "https://example.org/a")!
        let image = UIImage()
        var loads = 0
        var memory: UIImage? = image
        let state = PlayerBackdropRenderState(cached: { _, _ in memory }, load: { _, _ in
            loads += 1
            return nil
        })
        for _ in 0..<20 {
            for mode in [PlayerBackdrop.blur, .dynamic, .reactive, .blur] {
                let key = Request(mode: mode, url: url, blur: 30)
                await state.render(key)
                memory = nil
                XCTAssertEqual(state.image(for: key) === image, mode == .blur)
            }
        }
        XCTAssertEqual(loads, 0)
    }

    @MainActor
    func testCacheMissBoundedRetryReentryAndParameterChange() async {
        var loads = 0
        let image = UIImage()
        let state = PlayerBackdropRenderState(cached: { _, _ in nil }, load: { _, _ in
            loads += 1
            return loads >= 5 ? image : nil
        }, retryDelays: [.zero, .zero])
        let key = Request(mode: .blur, url: URL(string: "https://example.org/a"), blur: 30)
        await state.render(key)
        XCTAssertEqual(state.failed, key)
        XCTAssertEqual(loads, 3)
        XCTAssertFalse(state.coverDidLoad(URL(string: "https://example.org/b")!, for: key))
        XCTAssertTrue(state.coverDidLoad(key.url!, for: key))
        XCTAssertFalse(state.coverDidLoad(key.url!, for: key))
        await state.render(key)
        XCTAssertNil(state.failed)
        XCTAssertTrue(state.image(for: key) === image)
        await state.render(key)
        XCTAssertEqual(loads, 5)
        let changed = Request(mode: .blur, url: key.url, blur: 31)
        XCTAssertNil(state.image(for: changed))
        await state.render(changed)
        XCTAssertEqual(loads, 6)
    }

    @MainActor
    func testCoverArrivalDuringFinalAttemptIsNotLost() async {
        let url = URL(string: "https://example.org/cover")!
        let key = Request(mode: .blur, url: url, blur: 30)
        let image = UIImage()
        var loads = 0
        var notify: (() -> Void)?
        let state = PlayerBackdropRenderState(cached: { _, _ in nil }, load: { _, _ in
            loads += 1
            notify?()
            return loads == 2 ? image : nil
        }, retryDelays: [])
        notify = { [weak state] in
            XCTAssertEqual(state?.coverDidLoad(url, for: key), false)
        }
        await state.render(key)
        XCTAssertTrue(state.image(for: key) === image)
        XCTAssertEqual(loads, 2)
    }

    @MainActor
    func testLateResultCannotOverwriteNewRequest() async {
        let first = Request(mode: .blur, url: URL(string: "https://example.org/first"), blur: 30)
        let second = Request(mode: .blur, url: URL(string: "https://example.org/second"), blur: 30)
        let started = expectation(description: "首个渲染任务已挂起")
        var resume: CheckedContinuation<UIImage?, Never>?
        let newest = UIImage()
        let state = PlayerBackdropRenderState(cached: { _, _ in nil }, load: { url, _ in
            if url == first.url {
                return await withCheckedContinuation {
                    resume = $0
                    started.fulfill()
                }
            }
            return newest
        })
        let stale = Task { await state.render(first) }
        await fulfillment(of: [started], timeout: 2)
        guard let continuation = resume else {
            stale.cancel()
            XCTFail("首个渲染任务未启动")
            return
        }
        await state.render(second)
        continuation.resume(returning: UIImage())
        await stale.value
        XCTAssertTrue(state.image(for: second) === newest)
        XCTAssertNil(state.image(for: first))
    }
}

extension PlayerBackdropTests {
    @MainActor
    func testPreviewScaleAndGlassSizes() {
        XCTAssertTrue(BackgroundSettingsView.previewScale(width: 0, screen: .zero).isFinite)
        XCTAssertEqual(BackgroundSettingsView.previewScale(width: 300, screen: CGSize(width: 400, height: 800)),
                       0.3, accuracy: 0.001)
        let mini = EchoGlassActionButtonStyle.padding(for: .mini)
        let small = EchoGlassActionButtonStyle.padding(for: .small)
        let regular = EchoGlassActionButtonStyle.padding(for: .regular)
        XCTAssertLessThan(mini.width, small.width)
        XCTAssertLessThan(small.height, regular.height)
    }
}
