import XCTest
@testable import DesktopPetCore

final class RandomTeleportEffectsTests: XCTestCase {
    func testOnlyEnabledStylesAreDrawnAndPairedEffectsStayTogether() {
        let effects = RandomTeleportEffects(styles: [.blink, .ink], middles: [])
        XCTAssertEqual(effects.pair(vanishRoll: 0, appearRoll: 1)?.vanish, .ink)
        XCTAssertEqual(effects.pair(vanishRoll: 1, appearRoll: 0)?.appear, .ink)
        XCTAssertEqual(effects.pair(vanishRoll: 0, appearRoll: 0)?.vanish, .blink)
        XCTAssertNil(RandomTeleportEffects(styles: [], middles: []).pair(vanishRoll: 0, appearRoll: 1))
    }

    func testCoordinatedPairingsAndOccasionalMixRespectSelection() {
        let pool = RandomTeleportEffects(styles: [.blink, .smear, .develop], middles: [])
        XCTAssertEqual(pool.pair(vanishRoll: 0, appearRoll: 0.3)?.appear, .blink)
        XCTAssertEqual(pool.pair(vanishRoll: 0, appearRoll: 0.75)?.appear, .smear)
        XCTAssertEqual(pool.pair(vanishRoll: 0, appearRoll: 1)?.appear, .develop)
        XCTAssertEqual(pool.pair(vanishRoll: 1, appearRoll: 0.75)?.appear, .develop)
        let restricted = RandomTeleportEffects(styles: [.blink, .develop], middles: [])
        XCTAssertEqual(restricted.pair(vanishRoll: 0, appearRoll: 0.75)?.appear, .blink)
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
        let selected = RandomTeleportEffects(styles: [.blink], middles: [.comet])
        for i in 0...100 {
            let roll = Double(i) / 100
            let middle = selected.middle(vanish: .blink, appear: .blink, roll: roll)
            XCTAssertTrue([TravelMiddle.none, .comet].contains(middle))
            XCTAssertEqual(RandomTeleportEffects.all.middle(vanish: .blink, appear: .blink, roll: roll),
                           TeleportMath.pickTravelMiddle(vanishStyle: .blink, appearStyle: .blink, unitRandom: roll))
        }
    }
}
