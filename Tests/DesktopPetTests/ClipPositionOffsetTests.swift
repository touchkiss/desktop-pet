import XCTest
@testable import DesktopPetCore

final class ClipPositionOffsetTests: XCTestCase {
    func testOffsetsRoundTripAndInvalidValuesAreSanitized() throws {
        let value = ClipPositionOffset(x: -12.5, y: 7)
        XCTAssertEqual(try JSONDecoder().decode(ClipPositionOffset.self, from: JSONEncoder().encode(value)), value)
        XCTAssertEqual(ClipPositionOffset(x: .nan, y: .infinity), .zero)
    }

    func testOffsetScalesWithGlobalAndPresentationButNotClipScale() {
        XCTAssertEqual(ClipPositionOffset(x: 10, y: -5).scaled(globalScale: 0.8, presentationMultiplier: 2), CGPoint(x: 16, y: -8))
    }

    func testWindowSwitchKeepsLogicalAnchorWithoutAccumulatingOffsets() {
        let size = CGSize(width: 100, height: 100)
        let base = CGRect(x: 100, y: 200, width: 100, height: 100)
        let shifted = ClipPositionGeometry.frame(current: base, size: size, previousOffset: .zero, nextOffset: CGPoint(x: 12, y: -8))
        XCTAssertEqual(shifted.origin, CGPoint(x: 112, y: 192))
        XCTAssertEqual(ClipPositionGeometry.frame(current: shifted, size: size, previousOffset: CGPoint(x: 12, y: -8), nextOffset: CGPoint(x: 12, y: -8)), shifted)
        XCTAssertEqual(ClipPositionGeometry.frame(current: shifted, size: size, previousOffset: CGPoint(x: 12, y: -8), nextOffset: .zero), base)
    }

    func testSizeChangePreservesBottomCenterAndAppliesNewOffset() {
        let next = ClipPositionGeometry.frame(current: CGRect(x: 112, y: 192, width: 100, height: 100), size: CGSize(width: 200, height: 150), previousOffset: CGPoint(x: 12, y: -8), nextOffset: CGPoint(x: -5, y: 10))
        XCTAssertEqual(next, CGRect(x: 45, y: 210, width: 200, height: 150))
    }
}
