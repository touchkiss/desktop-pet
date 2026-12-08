import AppKit
import XCTest
import DesktopPetCore
@testable import DesktopPet

@MainActor
final class TeleportAshTailTests: XCTestCase {
    func testSmearVanishHidesHostBeforeRestoringLiveFrame() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: -8000, y: -8000, width: 48, height: 48),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let pet = PetContentView(frame: CGRect(origin: .zero, size: window.frame.size))
        window.contentView = pet
        let frame = NSImage(size: pet.bounds.size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        pet.image = frame
        let renderer = TeleportEffectRenderer(host: pet)
        defer { renderer.cancel(); window.orderOut(nil) }
        let finished = expectation(description: "Smear has vanished")
        var staged = false
        renderer.setLiveImageSuppressed = { suppressed in
            if suppressed { staged = true }
            else if staged {
                XCTAssertTrue(pet.isHidden, "Restoring the live frame would expose the pet at the origin")
            }
        }
        renderer.playVanish(style: .smear, onPet: pet) { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(staged)
        XCTAssertTrue(pet.image === frame)
    }

    func testArrivalRemovesStagedPetBeforeRestoringLivePlayback() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: -8000, y: -8000, width: 48, height: 48),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let pet = PetContentView(frame: CGRect(origin: .zero, size: window.frame.size))
        window.contentView = pet
        pet.image = NSImage(size: pet.bounds.size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let renderer = TeleportEffectRenderer(host: pet)
        defer { renderer.cancel(); window.orderOut(nil) }
        for style in [TeleportEffectStyle.develop, .particles, .beam, .blink, .pixel, .smear, .scanline, .ink] {
            var canvas: NSWindow?
            renderer.setLiveImageSuppressed = { suppressed in
                if !suppressed, let canvas {
                    XCTAssertFalse(canvas.contentView?.layer?.sublayers?.contains { $0.name == "teleportOverlay" } == true,
                                   "Staged pet still visible when restoring playback for \(style)")
                }
            }
            let finished = expectation(description: "Arrival handoff")
            renderer.playAppear(style: style, onPet: pet) { finished.fulfill() }
            canvas = try XCTUnwrap(NSApp.windows.first { window in
                window.isVisible && window.contentView?.layer?.sublayers?.contains { $0.name == "teleportOverlay" } == true
            })
            await fulfillment(of: [finished], timeout: 5)
        }
    }

    func testAshHandsOffOnlyDustAndRetiresItWhileNextEffectPlays() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: -8000, y: -8000, width: 48, height: 48),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let pet = PetContentView(frame: CGRect(origin: .zero, size: window.frame.size))
        let frame = NSImage(size: pet.bounds.size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        window.contentView = pet
        pet.image = frame
        let renderer = TeleportEffectRenderer(host: pet)
        defer {
            renderer.cancel()
            window.orderOut(nil)
        }
        var suppressed = false
        renderer.setLiveImageSuppressed = { suppressed = $0 }
        let handoff = expectation(description: "Origin releases the live pet")
        renderer.playVanish(style: .particles, onPet: pet) { handoff.fulfill() }
        let origin = try XCTUnwrap(NSApp.windows.first {
            $0 is UnconstrainedOverlayWindow && $0.isVisible &&
                $0.contentView?.layer?.sublayers?.contains(where: { $0 is CAEmitterLayer }) == true
        })
        await fulfillment(of: [handoff], timeout: 4)
        XCTAssertFalse(suppressed)
        XCTAssertTrue(origin.isVisible)
        let remaining = try XCTUnwrap(origin.contentView?.layer?.sublayers)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining.first is CAEmitterLayer)
        let landed = expectation(description: "Arrival finishes with its own tail")
        renderer.playAppear(style: .particles, onPet: pet) { landed.fulfill() }
        XCTAssertTrue(origin.isVisible)
        XCTAssertTrue(suppressed)
        await fulfillment(of: [landed], timeout: 4)
        XCTAssertFalse(origin.isVisible)
        let arrival = try XCTUnwrap(NSApp.windows.first {
            $0 is UnconstrainedOverlayWindow && $0.isVisible &&
                $0.contentView?.layer?.sublayers?.contains(where: { $0 is CAEmitterLayer }) == true
        })
        renderer.cancel()
        XCTAssertFalse(arrival.isVisible)
        XCTAssertFalse(suppressed)
    }
}
