import XCTest
@testable import DesktopPetCore

final class RandomTeleportEffectsTests: XCTestCase {
    func testRemovedDevelopIsIgnoredInSavedEffects() throws {
        let saved = Data(#"{"styles":["blink","develop"],"middles":["comet"]}"#.utf8)
        let effects = try JSONDecoder().decode(RandomTeleportEffects.self, from: saved)
        XCTAssertEqual(effects.styles, [.blink])
        XCTAssertEqual(effects.middles, [.comet])
        XCTAssertFalse(RandomTeleportEffects.all.styles.contains { $0.rawValue == "develop" })
    }

    func testOnlyEnabledStylesAreDrawnAndPairedEffectsStayTogether() {
        let effects = RandomTeleportEffects(styles: [.blink, .ink], middles: [])
        XCTAssertEqual(effects.pair(vanishRoll: 0, appearRoll: 1)?.vanish, .ink)
        XCTAssertEqual(effects.pair(vanishRoll: 1, appearRoll: 0)?.appear, .ink)
        XCTAssertEqual(effects.pair(vanishRoll: 0, appearRoll: 0)?.vanish, .blink)
        XCTAssertNil(RandomTeleportEffects(styles: [], middles: []).pair(vanishRoll: 0, appearRoll: 1))
    }

    func testCoordinatedPairingsAndOccasionalMixRespectSelection() {
        let pool = RandomTeleportEffects(styles: [.blink, .pixel, .scanline], middles: [])
        XCTAssertEqual(pool.pair(vanishRoll: 0, appearRoll: 0.3)?.appear, .blink)
        XCTAssertEqual(pool.pair(vanishRoll: 0.5, appearRoll: 0.75)?.appear, .scanline)
        XCTAssertEqual(pool.pair(vanishRoll: 0, appearRoll: 1)?.appear, .scanline)
        XCTAssertEqual(pool.pair(vanishRoll: 1, appearRoll: 0.75)?.appear, .pixel)
        let restricted = RandomTeleportEffects(styles: [.blink, .pixel], middles: [])
        XCTAssertEqual(restricted.pair(vanishRoll: 1, appearRoll: 0.75)?.appear, .pixel)
        let movementStyles = RandomTeleportEffects(styles: [.blink, .smear], middles: [])
        XCTAssertEqual(movementStyles.pair(vanishRoll: 0, appearRoll: 0.75)?.appear, .blink)
        XCTAssertEqual(movementStyles.pair(vanishRoll: 1, appearRoll: 0.75)?.appear, .smear)
    }

    func testEachSingleStyleCanBeTheOnlyEnabledEffect() {
        for style in TeleportEffectStyle.allCases {
            let pool = RandomTeleportEffects(styles: [style], middles: [])
            for roll in [0.0, 0.7, 0.95, 1] {
                XCTAssertEqual(pool.pair(vanishRoll: roll, appearRoll: roll)?.vanish, style)
                XCTAssertEqual(pool.pair(vanishRoll: roll, appearRoll: roll)?.appear, style)
            }
        }
    }

    func testDisabledBridgesNeverPlayAndFullSelectionPreservesOriginalDistribution() {
        let selected = RandomTeleportEffects(styles: [.ink], middles: [.comet])
        for i in 0...100 {
            let roll = Double(i) / 100
            let middle = selected.middle(vanish: .ink, appear: .ink, roll: roll)
            XCTAssertTrue([TravelMiddle.none, .comet].contains(middle))
            XCTAssertEqual(RandomTeleportEffects.all.middle(vanish: .ink, appear: .ink, roll: roll),
                           TeleportMath.pickTravelMiddle(vanishStyle: .ink, appearStyle: .ink, unitRandom: roll))
        }
    }

    func testBlinkPairRespectsShadowHopsSelection() {
        let disabled = RandomTeleportEffects(styles: [.blink], middles: [.comet, .vortex])
        XCTAssertEqual(disabled.middle(vanish: .blink, appear: .blink, roll: 0.5), .none)
        XCTAssertEqual(RandomTeleportEffects.all.middle(vanish: .blink, appear: .blink, roll: 0.5), .shadowHops)
    }
}
