import SwiftUI

/// How the phone's text follows Larger Text. Each size grows as the system's text style of
/// that size does, so at the default setting every face is drawn at the size the design gives
/// it. Some groups stop growing at a cap, set on their view with `dynamicTypeSize(...cap)`.
enum PhoneTextScale {
    /// The text style a size scales with: the one whose size at the default setting is nearest.
    static func style(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<11.5: .caption2 // 11
        case ..<12.5: .caption // 12
        case ..<14: .footnote // 13
        case ..<15.5: .subheadline // 15
        case ..<16.5: .callout // 16
        case ..<18.5: .body // 17
        case ..<21: .title3 // 20
        case ..<25: .title2 // 22
        case ..<31: .title // 28
        default: .largeTitle // 34
        }
    }

    /// Mono uppercase labels, the pills and the chart switch: tracked capitals crowd sooner.
    static let labelCap = DynamicTypeSize.accessibility1
    /// The big money figures: already large.
    static let figureCap = DynamicTypeSize.xxLarge
    /// Text drawn inside a chart's fixed geometry, where labels would collide.
    static let chartCap = DynamicTypeSize.xLarge
}
