import Foundation

/// The Home month meter's hover magnifier: every tick is the same height at rest, and the
/// ticks around the pointer rise, most under it and less with each tick of distance, the
/// way an index scrubber swells under a finger. Pure numbers, so the view only draws.
public enum TickMagnifier {
    /// Every tick's height at rest, in points.
    public static let restHeight: Double = 20

    /// How much taller a tick stands by its distance, in ticks, from the one under the
    /// pointer: that tick itself first, then each neighbour out on both sides. From six
    /// ticks away there is no lift.
    public static let lifts: [Double] = [14, 10, 7, 4, 2, 1]

    /// The tallest a tick gets: the one under the pointer. The meter keeps this much room.
    public static var fullHeight: Double { restHeight + (lifts.first ?? 0) }

    /// The lift of a tick `distance` ticks from the pointer's, on either side.
    public static func lift(distance: Int) -> Double {
        let away = abs(distance)
        return away < lifts.count ? lifts[away] : 0
    }

    /// The height of `tick` while the pointer is over `hovered`; at rest with no pointer.
    public static func height(tick: Int, hovered: Int?) -> Double {
        guard let hovered else { return restHeight }
        return restHeight + lift(distance: tick - hovered)
    }

    /// The tick under a pointer at `x` in a meter `width` wide holding `count` ticks of
    /// equal width; `nil` outside the meter or when there is nothing to measure.
    public static func tick(at x: Double, width: Double, count: Int) -> Int? {
        guard count > 0, width > 0, x >= 0, x < width else { return nil }
        return min(count - 1, Int(x / width * Double(count)))
    }
}
