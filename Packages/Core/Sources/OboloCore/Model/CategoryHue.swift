import Foundation

/// Twelve category hues with similar intensity, distinct from the orange action colour.
///
/// Separate from `Tint`, which subscriptions keep.
public enum CategoryHue: String, Codable, Hashable, Sendable, CaseIterable {
    case rose
    case magenta
    case violet
    case blue
    case sky
    case teal
    case mint
    case green
    case lime
    case olive
    case slate
    case gray

    public var displayName: String {
        switch self {
        case .rose: "Rose"
        case .magenta: "Magenta"
        case .violet: "Violet"
        case .blue: "Blue"
        case .sky: "Sky"
        case .teal: "Teal"
        case .mint: "Mint"
        case .green: "Green"
        case .lime: "Lime"
        case .olive: "Olive"
        case .slate: "Slate"
        case .gray: "Grey"
        }
    }

    /// The hue's sRGB value as 0xRRGGBB: the design's twelve-hue palette, matched in
    /// intensity (OKLCH L .64–.78, C .14) and kept clear of the orange accent. The same
    /// in both themes. The Mac's `DS.category` and the iPhone's palette both read it.
    public var hex: UInt32 {
        switch self {
        case .rose: 0xF58397
        case .magenta: 0xC86EB0
        case .violet: 0xA793F4
        case .blue: 0x5C8AE1
        case .sky: 0x37BFFA
        case .teal: 0x179FA5
        case .mint: 0x28CDA7
        case .green: 0x46A359
        case .lime: 0xA5C65B
        case .olive: 0xB09803
        case .slate: 0x8EA1B4
        case .gray: 0x7A7A80
        }
    }

    /// The hues a new category cycles through when nobody picked one; grey and slate
    /// are left for the categories that mean "everything else".
    public static let roundRobin: [CategoryHue] = [
        .blue, .green, .violet, .sky, .rose, .teal, .lime, .magenta, .mint, .olive
    ]

    /// The hue at `index` in the round-robin, wrapping.
    public static func roundRobin(_ index: Int) -> CategoryHue {
        let count = roundRobin.count
        return roundRobin[((index % count) + count) % count]
    }
}
