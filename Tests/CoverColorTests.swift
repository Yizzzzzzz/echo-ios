import XCTest
@testable import Echo

final class CoverColorTests: XCTestCase {
    func testEmptyInputReturnsNil() {
        XCTAssertNil(CoverColorExtractor.extractPalette(from: []))
        XCTAssertNil(CoverColorExtractor.extractPalette(from: [255, 0, 0]))
    }

    func testNearBlackWhiteAndGrayPixelsReturnNil() {
        var bytes: [UInt8] = []
        // 近黑
        for _ in 0..<8 { bytes.append(contentsOf: [10, 10, 10, 255]) }
        // 近白
        for _ in 0..<8 { bytes.append(contentsOf: [250, 250, 250, 255]) }
        // 低饱和灰
        for _ in 0..<8 { bytes.append(contentsOf: [128, 130, 129, 255]) }
        // 透明像素
        for _ in 0..<8 { bytes.append(contentsOf: [220, 40, 40, 0]) }

        XCTAssertNil(CoverColorExtractor.extractPalette(from: bytes))
    }

    func testExtractsDominantPrimaryAndDistinctSecondary() throws {
        var bytes: [UInt8] = []
        // 大量黑色背景（应被忽略）
        for _ in 0..<20 { bytes.append(contentsOf: [5, 5, 5, 255]) }
        // 主色：红色系
        for _ in 0..<16 { bytes.append(contentsOf: [210, 40, 50, 255]) }
        // 次色：蓝色系（色相与红色明显不同）
        for _ in 0..<8 { bytes.append(contentsOf: [40, 110, 210, 255]) }

        let palette = try XCTUnwrap(CoverColorExtractor.extractPalette(from: bytes))
        // 主色偏红：r 应明显大于 g 和 b
        XCTAssertGreaterThan(palette.primaryRGB.r, palette.primaryRGB.g)
        XCTAssertGreaterThan(palette.primaryRGB.r, palette.primaryRGB.b)
        // 次色偏蓝：b 应明显大于 r
        XCTAssertGreaterThan(palette.secondaryRGB.b, palette.secondaryRGB.r)
    }
}
