/// The effect pool for autonomous trips. Explicit previews and summons select their styles separately.
public struct RandomTeleportEffects: Codable, Equatable, Sendable {
    public var styles: Set<TeleportEffectStyle>
    public var middles: Set<TravelMiddle>

    public static let all = RandomTeleportEffects(
        styles: Set(TeleportEffectStyle.allCases),
        middles: Set(TravelMiddle.allCases.filter { $0 != .none })
    )

    public init(styles: Set<TeleportEffectStyle>, middles: Set<TravelMiddle>) {
        self.styles = styles
        self.middles = middles
    }

    public func pair(vanishRoll: Double, appearRoll: Double) -> (vanish: TeleportEffectStyle, appear: TeleportEffectStyle)? {
        let choices = TeleportEffectStyle.allCases.filter(styles.contains)
        guard !choices.isEmpty else { return nil }
        func draw(from pool: [TeleportEffectStyle], roll: Double) -> TeleportEffectStyle {
            let index = Int(TeleportMath.clamp01(roll) * Double(pool.count))
            return pool[min(pool.count - 1, index)]
        }
        let vanish = draw(from: choices, roll: vanishRoll)
        let roll = TeleportMath.clamp01(appearRoll)
        if roll < 0.65 { return (vanish, vanish) }
        if roll < 0.85 {
            let partner: TeleportEffectStyle
            switch vanish {
            case .smear: partner = .blink
            case .blink: partner = .smear
            case .pixel: partner = .scanline
            case .scanline: partner = .pixel
            default: partner = vanish
            }
            return (vanish, styles.contains(partner) ? partner : vanish)
        }
        let appear = draw(from: choices, roll: (roll - 0.85) / 0.15)
        return TeleportMath.resolveStylePair(vanishDraw: vanish, appearDraw: appear)
    }

    public func middle(vanish: TeleportEffectStyle, appear: TeleportEffectStyle, roll: Double) -> TravelMiddle {
        let candidate = TeleportMath.pickTravelMiddle(vanishStyle: vanish, appearStyle: appear, unitRandom: roll)
        return middles.contains(candidate) ? candidate : .none
    }

    private enum CodingKeys: CodingKey { case styles, middles }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        styles = Set(try fields.decode([String].self, forKey: .styles).compactMap(TeleportEffectStyle.init(rawValue:)))
        middles = Set(try fields.decode([String].self, forKey: .middles).compactMap(TravelMiddle.init(rawValue:)))
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(styles.map(\.rawValue).sorted(), forKey: .styles)
        try fields.encode(middles.map(\.rawValue).sorted(), forKey: .middles)
    }
}
