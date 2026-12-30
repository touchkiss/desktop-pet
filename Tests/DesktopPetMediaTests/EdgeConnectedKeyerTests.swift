import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DesktopPet

final class EdgeConnectedKeyerTests: XCTestCase {
    func testRemovesScreenEnclosedByForeground() throws {
        let alpha = try keyMiddleRow(of: [
            "GGGGGGG",
            "GFFFFFG",
            "GFGDDFG",
            "GFFFFFG",
            "GGGGGGG"
        ])

        XCTAssertEqual(alpha, [0, 255, 0, 0, 0, 255, 0])
    }

    func testPreservesInteriorGreensThatDifferFromTheScreen() throws {
        let alpha = try keyMiddleRow(of: [
            "GGGGGGG",
            "GFFFFFG",
            "GFMFSFG",
            "GFFFFFG",
            "GGGGGGG"
        ])

        XCTAssertEqual(alpha, [0, 255, 255, 255, 255, 255, 0])
    }

    func testUsesDefaultKeyWhenTheScreenIsCompletelyEnclosed() throws {
        let alpha = try keyMiddleRow(of: [
            "FFFFF",
            "FBGBF",
            "FFFFF"
        ])

        XCTAssertEqual(alpha, [255, 0, 0, 0, 255])
    }

    func testRekeyRetainsTransparentAndPartiallyTransparentPixels() throws {
        let alpha = try keyMiddleRow(of: [
            "TFFFFFT",
            "TFPGFFT",
            "TFFFFFT"
        ])

        XCTAssertEqual(alpha, [0, 255, 128, 0, 255, 255, 0])
    }

    func testEnclosedScreenRemovesTwoLayersOfDarkerGreenFringe() throws {
        let alpha = try keyMiddleRow(of: [
            "GGGGGGGGG",
            "GFFFFFFFG",
            "GFWWGWWFG",
            "GFFFFFFFG",
            "GGGGGGGGG"
        ])

        XCTAssertEqual(alpha, [0, 255, 0, 0, 0, 0, 0, 255, 0])
    }

    func testRekeyContainsCleanupAroundAnExistingInteriorHole() throws {
        let alpha = try keyMiddleRow(of: [
            "FFFFFFFFF",
            "FMHTWSFFF",
            "FFFFFFFFF"
        ], rekeying: true)

        XCTAssertEqual(alpha[2...4], [0, 0, 0])
        XCTAssertGreaterThan(alpha[1], 0)
        XCTAssertGreaterThan(alpha[5], 0)
    }

    func testRekeyFindsAnOpaqueHoleFilledWithPaleScreenGreen() throws {
        let alpha = try keyMiddleRow(of: [
            "FFFFFFFFF",
            "FSAQQQAFM",
            "FFFFFFFFF"
        ], rekeying: true)

        XCTAssertEqual(alpha[2...6], [0, 0, 0, 0, 0])
        XCTAssertGreaterThan(alpha[1], 0)
        XCTAssertEqual(alpha[7], 255)
    }

    private func keyMiddleRow(of rows: [String], rekeying: Bool = false) throws -> [UInt8] {
        let colors: [Character: [UInt8]] = [
            "G": [0, 193, 7, 255],
            "D": [8, 173, 10, 255],
            "B": [0, 255, 0, 255],
            "F": [125, 85, 70, 255],
            "M": [85, 115, 69, 255],
            "S": [65, 230, 96, 255],
            "W": [18, 118, 13, 255],
            "H": [87, 208, 82, 255],
            "Q": [112, 255, 116, 255],
            "A": [139, 247, 140, 255],
            "T": [0, 0, 0, 0],
            "P": [62, 42, 35, 128]
        ]
        let width = rows[0].count
        let height = rows.count
        let pixels = rows.flatMap { row in row.flatMap { colors[$0]! } }
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        pixels.withUnsafeBytes { bytes in
            context.data!.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        let image = try XCTUnwrap(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        try EdgeConnectedKeyer.keyPNG(at: url, settings: .default, rekeying: rekeying)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let keyed = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(keyed, in: CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<width).map { buffer[(height / 2 * width + $0) * 4 + 3] }
    }
}
