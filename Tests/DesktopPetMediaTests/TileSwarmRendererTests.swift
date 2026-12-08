import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class TileSwarmRendererTests: XCTestCase {
    func testOnlyDepartureFlashesOverThePet() throws {
        _ = NSApplication.shared
        let renderer = TileSwarmRenderer()
        defer { renderer.cancel() }
        let context = try XCTUnwrap(CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                                              bytesPerRow: 192, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let origin = CGRect(x: -8000, y: -8000, width: 48, height: 48)
        renderer.play(fromRect: origin, toRect: origin.offsetBy(dx: 160, dy: 20),
                      snapshot: try XCTUnwrap(context.makeImage())) {}
        let canvas = try XCTUnwrap(NSApp.windows.first { window in
            window.isVisible && window.contentView?.layer?.sublayers?.contains {
                $0.animation(forKey: "fly") != nil
            } == true
        })
        let layers = try XCTUnwrap(canvas.contentView?.layer?.sublayers)
        let flashes = layers.filter { $0.mask != nil && $0.animation(forKey: "o") != nil }
        XCTAssertEqual(flashes.map { $0.frame.offsetBy(dx: canvas.frame.minX, dy: canvas.frame.minY) }, [origin])
    }
}
