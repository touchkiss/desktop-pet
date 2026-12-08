import Foundation
import CoreGraphics

/// Translation in display points before global/idle scaling, independent of clip size.
public struct ClipPositionOffset: Codable, Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public static let zero = ClipPositionOffset(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x.isFinite ? min(2000, max(-2000, x)) : 0
        self.y = y.isFinite ? min(2000, max(-2000, y)) : 0
    }

    private enum CodingKeys: String, CodingKey { case x, y }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try values.decodeIfPresent(Double.self, forKey: .x) ?? 0,
                  y: try values.decodeIfPresent(Double.self, forKey: .y) ?? 0)
    }

    public func scaled(globalScale: Double, presentationMultiplier: Double = 1) -> CGPoint {
        let scale = PetClipPresentationPolicy.effectiveScale(clipScale: 1, globalScale: globalScale)
        let extra = presentationMultiplier.isFinite ? max(1, presentationMultiplier) : 1
        return CGPoint(x: x * scale * extra, y: y * scale * extra)
    }
}

public enum ClipPositionGeometry {
    /// Remove the last applied translation before applying the next; repeated refreshes cannot drift.
    public static func frame(current: CGRect, size: CGSize, previousOffset: CGPoint, nextOffset: CGPoint) -> CGRect {
        CGRect(x: current.midX - previousOffset.x - size.width / 2 + nextOffset.x,
               y: current.minY - previousOffset.y + nextOffset.y,
               width: size.width, height: size.height)
    }
}
