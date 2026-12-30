import SwiftUI
import UIKit
import XCTest
@testable import Echo

final class CoverColorTests: XCTestCase {
    func testImageDrawingUsesValidPixelBuffer() throws {
        XCTAssertNil(CoverColorExtractor.extractPalette(from: UIImage()))
        let size = CGSize(width: 8, height: 8)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let palette = try XCTUnwrap(CoverColorExtractor.extractPalette(from: image))
        XCTAssertGreaterThan(palette.primaryRGB.r, palette.primaryRGB.b)
    }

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

    func testCardAndUnselectedCapsuleAlwaysResolveOpaqueLevel1() {
        let styles: [UIUserInterfaceStyle] = [.light, .dark]
        for style in styles {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let expected = UIColor(EchoSurfaceTokens.level1).resolvedColor(with: traits)
            var er: CGFloat = 0, eg: CGFloat = 0, eb: CGFloat = 0, ea: CGFloat = 0
            XCTAssertTrue(expected.getRed(&er, green: &eg, blue: &eb, alpha: &ea))

            for coverActive in [false, true] {
                for reduceTransparency in [false, true] {
                    let candidates: [Color] = [
                        EchoSurfaceTokens.card(coverActive: coverActive, reduceTransparency: reduceTransparency),
                        EchoSurfaceTokens.unselectedCapsule(coverActive: coverActive, reduceTransparency: reduceTransparency)
                    ]
                    for color in candidates {
                        let resolved = UIColor(color).resolvedColor(with: traits)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
                        XCTAssertEqual(a, 1.0, accuracy: 0.001)
                        XCTAssertEqual(r, er, accuracy: 0.001)
                        XCTAssertEqual(g, eg, accuracy: 0.001)
                        XCTAssertEqual(b, eb, accuracy: 0.001)
                        XCTAssertEqual(a, ea, accuracy: 0.001)
                    }
                }
            }
        }
    }
}
