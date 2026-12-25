import XCTest
@testable import Echo

final class PlayerBackdropTests: XCTestCase {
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
