import Carbon.HIToolbox
import DesktopPetCore
import XCTest
@testable import DesktopPet

final class PetPreferenceTests: XCTestCase {
    func testLegacyLibraryEnablesExistingEffectsAndEmptySelectionRoundTrips() throws {
        var state = LibraryState.empty
        let encoded = try JSONEncoder().encode(state)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "randomEffects")
        let oldData = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try JSONDecoder().decode(LibraryState.self, from: oldData).randomEffects, .all)

        state.randomEffects = RandomTeleportEffects(styles: [], middles: [])
        let restored = try JSONDecoder().decode(LibraryState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored.randomEffects, state.randomEffects)
    }

    func testShortcutPersistsCustomBindingAndExplicitDisable() throws {
        let suite = "DesktopPetTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(VisibilityShortcut.load(from: defaults), .standard)
        let shortcut = VisibilityShortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | shiftKey))
        VisibilityShortcut.save(shortcut, to: defaults)
        XCTAssertEqual(VisibilityShortcut.load(from: defaults), shortcut)
        VisibilityShortcut.save(nil, to: defaults)
        XCTAssertNil(VisibilityShortcut.load(from: defaults))
    }

    func testVisibilityShortcutRequiresModifierAndReservesSummonCombination() {
        XCTAssertTrue(VisibilityShortcut.standard.isValid)
        XCTAssertFalse(VisibilityShortcut(keyCode: UInt32(kVK_ANSI_P), modifiers: 0).isValid)
        XCTAssertFalse(VisibilityShortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(controlKey | optionKey)).isValid)
    }
}
