import AppKit
import XCTest
import DesktopPetCore
@testable import DesktopPet

@MainActor
final class TeleportAshTailTests: XCTestCase {
    func testScanlineDepartureWipesLiveFrameWithoutCreatingAnEffectCanvas() async throws {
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
        var suppressed = false
        renderer.setLiveImageSuppressed = { suppressed = suppressed || $0 }
        let finished = expectation(description: "Scanline departure finished")
        renderer.playVanish(style: .scanline, onPet: pet) { finished.fulfill() }

        XCTAssertTrue(pet.image === frame)
        XCTAssertFalse(suppressed)
        XCTAssertFalse(NSApp.windows.contains { $0 is UnconstrainedOverlayWindow && $0.isVisible })
        XCTAssertNotNil(pet.layer?.mask?.animation(forKey: "sweep"))
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(pet.isHidden)
        XCTAssertNil(pet.layer?.mask)
    }

    func testBlinkUsesAShortStationaryOpacityTransitionAtBothEnds() throws {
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
        let renderer = TeleportEffectRenderer(host: pet)
        defer { renderer.cancel(); window.orderOut(nil) }
        for vanish in [true, false] {
            pet.image = frame
            if vanish {
                renderer.playVanish(style: .blink, onPet: pet) {}
            } else {
                renderer.playAppear(style: .blink, onPet: pet) {}
            }
            let overlay = try XCTUnwrap(NSApp.windows.lazy.filter(\.isVisible)
                .compactMap { $0.contentView?.layer?.sublayers?.first { $0.name == "teleportOverlay" } }.first)
            let layers = try XCTUnwrap(overlay.sublayers)
            XCTAssertEqual(layers.count, 1)
            let staged = try XCTUnwrap(layers.first)
            XCTAssertNotNil(staged.contents)
            XCTAssertFalse(staged is CAReplicatorLayer)
            let animations = (staged.animationKeys() ?? []).compactMap { staged.animation(forKey: $0) as? CAPropertyAnimation }
            XCTAssertEqual(animations.map(\.keyPath), ["opacity"])
            XCTAssertLessThanOrEqual(try XCTUnwrap(animations.first).duration, 0.15)
            renderer.cancel()
        }
    }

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
        for style in [TeleportEffectStyle.particles, .beam, .blink, .pixel, .smear, .scanline, .ink] {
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
        try assertSweepWithoutFlash(in: origin, departing: true)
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
        let arriving = try XCTUnwrap(NSApp.windows.first {
            $0 !== origin && $0.isVisible &&
                $0.contentView?.layer?.sublayers?.contains(where: { $0.name == "teleportOverlay" }) == true
        })
        try assertSweepWithoutFlash(in: arriving, departing: false)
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

    private func assertSweepWithoutFlash(in window: NSWindow, departing: Bool) throws {
        let overlay = try XCTUnwrap(window.contentView?.layer?.sublayers?.first { $0.name == "teleportOverlay" })
        let layers = try XCTUnwrap(overlay.sublayers)
        XCTAssertTrue(layers.contains { $0.mask?.animation(forKey: "wipe") != nil })
        XCTAssertFalse(layers.contains { $0.animation(forKey: "energy") != nil })
        let edge = try XCTUnwrap(layers.first { $0 is CAGradientLayer && $0.animation(forKey: "ride") != nil })
        XCTAssertGreaterThan(edge.bounds.height, edge.bounds.width)
        if departing {
            let glow = try XCTUnwrap(edge.animation(forKey: "o") as? CAKeyframeAnimation)
            let values = try XCTUnwrap(glow.values).map { try XCTUnwrap($0 as? NSNumber).doubleValue }
            let level = try XCTUnwrap(values.dropFirst().first)
            XCTAssertGreaterThan(level, 0)
            XCTAssertLessThanOrEqual(level, 0.65)
            XCTAssertEqual(values, [0, level, level, 0], "The departure edge should fade in, hold, and fade out")
        }
    }
}
