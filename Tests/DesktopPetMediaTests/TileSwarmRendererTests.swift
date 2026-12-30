import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class TileSwarmRendererTests: XCTestCase {
    func testCrossDisplayTripStagesSynchronizedCanvasesOnBothDisplays() throws {
        _ = NSApplication.shared
        let screens = NSScreen.screens
        guard screens.count >= 2 else { throw XCTSkip("Requires two displays") }
        let renderer = TileSwarmRenderer()
        defer { renderer.cancel() }
        let context = try XCTUnwrap(CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                                              bytesPerRow: 192, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let endpoints = screens.prefix(2).map {
            CGRect(x: $0.visibleFrame.midX - 24, y: $0.visibleFrame.midY - 24, width: 48, height: 48)
        }
        renderer.play(fromRect: endpoints[0], toRect: endpoints[1], snapshot: try XCTUnwrap(context.makeImage())) {}

        let canvases = NSApp.windows.filter { window in
            window.isVisible && window.contentView?.layer?.sublayers?.contains {
                $0.animation(forKey: "fly") != nil
            } == true
        }
        var referencePosition: CGPoint?
        var referenceStart: CFTimeInterval?
        for index in endpoints.indices {
            let canvas = try XCTUnwrap(canvases.first {
                screens[index].frame.contains($0.frame) && $0.frame.contains(endpoints[index])
            }, "Missing a canvas entirely on display \(index + 1)")
            let root = try XCTUnwrap(canvas.contentView?.layer)
            let motion = try XCTUnwrap(root.sublayers?.lazy.compactMap {
                $0.animation(forKey: "fly") as? CAKeyframeAnimation
            }.first)
            let arcPoint = try XCTUnwrap((motion.values as? [CGPoint])?.dropLast(10).last)
            let globalPosition = CGPoint(x: arcPoint.x + canvas.frame.minX, y: arcPoint.y + canvas.frame.minY)
            if let referencePosition, let referenceStart {
                XCTAssertEqual(globalPosition.x, referencePosition.x, accuracy: 0.001)
                XCTAssertEqual(globalPosition.y, referencePosition.y, accuracy: 0.001)
                XCTAssertEqual(root.beginTime, referenceStart, accuracy: 0.001)
            } else {
                referencePosition = globalPosition
                referenceStart = root.beginTime
            }
        }
    }

    func testDepartureShattersOutwardBeforeFunnelingIntoTheStream() async throws {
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
        let root = try XCTUnwrap(canvas.contentView?.layer)
        let tiles = try XCTUnwrap(root.sublayers).filter { $0.animation(forKey: "fly") != nil }
        XCTAssertEqual(tiles.count, 100)
        let center = CGPoint(x: origin.midX - canvas.frame.minX, y: origin.midY - canvas.frame.minY)
        for tile in tiles {
            let flight = try XCTUnwrap(tile.animation(forKey: "fly") as? CAKeyframeAnimation)
            let positions = try XCTUnwrap(flight.values as? [CGPoint])
            let departure = try XCTUnwrap(positions.first)
            let shattered = try XCTUnwrap(positions.dropFirst().first)
            XCTAssertEqual(tile.position, departure)
            XCTAssertGreaterThan(hypot(shattered.x - center.x, shattered.y - center.y),
                                 hypot(departure.x - center.x, departure.y - center.y))
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(flight.keyTimes?.dropFirst().first).doubleValue * flight.duration, 0.12)
        }

        let firstTile = try XCTUnwrap(tiles.first)
        let flight = try XCTUnwrap(firstTile.animation(forKey: "fly") as? CAKeyframeAnimation)
        let breakProgress = try XCTUnwrap(flight.keyTimes?.dropFirst().first).doubleValue
        let shattered = try XCTUnwrap((flight.values as? [CGPoint])?.dropFirst().first)
        root.speed = 0
        root.timeOffset = flight.beginTime + breakProgress * flight.duration
        CATransaction.flush()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let position = firstTile.presentation()?.position,
               hypot(position.x - shattered.x, position.y - shattered.y) < 0.1 {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The first tile should be visibly displaced at the end of the shatter")
    }

    func testTripHasDepartureFlashAndNoLandingRing() throws {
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
        let shapes = layers.compactMap { $0 as? CAShapeLayer }
        let closedShapes = shapes.filter { shape in
            var isClosed = false
            shape.path?.applyWithBlock { element in
                if element.pointee.type == .closeSubpath { isClosed = true }
            }
            return isClosed
        }
        XCTAssertTrue(closedShapes.isEmpty, "The trip should not draw a closed ring at the landing point")
    }
}
