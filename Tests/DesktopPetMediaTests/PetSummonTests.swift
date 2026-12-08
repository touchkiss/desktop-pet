import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class PetSummonTests: XCTestCase {
    func testSummonRevealsHiddenPetAndSupersedesAnActiveTrip() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(libraryURL: directory.appendingPathComponent("library.json"))
        store.update { $0.teleportEnabled = false }
        let defaults = UserDefaults.standard
        let savedX = defaults.object(forKey: "petOriginX")
        let savedY = defaults.object(forKey: "petOriginY")
        defer {
            defaults.set(savedX, forKey: "petOriginX")
            defaults.set(savedY, forKey: "petOriginY")
        }
        let engine = PlaylistEngine()
        let pet = PetWindowController(store: store, engine: engine)
        let teleport = TeleportController(store: store, pet: pet, engine: engine)
        let window = try XCTUnwrap(pet.window)
        defer { teleport.stop(); window.orderOut(nil) }

        window.orderFront(nil)
        teleport.previewTrip(style: .blink)
        window.orderOut(nil)
        teleport.setPetVisible(false)
        let cursor = NSEvent.mouseLocation
        teleport.summonToCursor()
        XCTAssertTrue(window.isVisible)
        XCTAssertLessThanOrEqual(hypot(window.frame.midX - cursor.x, window.frame.midY - cursor.y), 201)
        XCTAssertTrue(pet.effectHost.isHidden)
        teleport.syncFromStore()
        XCTAssertTrue(pet.effectHost.isHidden, "Disabling automatic travel must allow an explicit summon to finish")

        // The first summon is still in its hidden phase. A second request must take control now.
        window.orderOut(nil)
        teleport.summonToCursor()
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(pet.effectHost.isHidden)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertFalse(pet.effectHost.isHidden)
    }
}
