import Foundation
import SwiftUI

/// The day grids' horizontal offset, in points from rest, with its own clock.
///
/// SwiftUI does not say where an animation has got to, and a press or a swipe in the
/// middle of a slide has to start from exactly there; so the offset is a function of
/// time that the pager samples each frame. It always comes home to 0: either along
/// cubic-bezier(.32,.72,0,1) over 0.3 s, or on a critically damped spring that starts
/// with the fingers' velocity and never overshoots.
@MainActor @Observable
final class MonthSlide {
    enum Kind { case curve, spring }

    private struct Run {
        let start: Date
        let from: CGFloat
        let velocity: CGFloat
        let kind: Kind
    }

    /// The offset while nothing runs: 0 at rest, or wherever the fingers have it.
    private(set) var resting: CGFloat = 0
    private var run: Run?
    private var generation = 0

    var isAnimating: Bool { run != nil }

    var current: CGFloat { value(at: .now) }

    private static let duration: TimeInterval = 0.3
    /// Critically damped: settles in about half a second and, released towards the
    /// month it coasts to, does not cross 0.
    private static let stiffness: Double = 14
    private static let springLength: TimeInterval = 1.0
    private static let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.32, y: 0.72), endControlPoint: UnitPoint(x: 0, y: 1))

    func value(at date: Date) -> CGFloat {
        guard let run else { return resting }
        let t = max(0, date.timeIntervalSince(run.start))
        switch run.kind {
        case .curve:
            guard t < Self.duration else { return 0 }
            return run.from * (1 - CGFloat(Self.curve.value(at: t / Self.duration)))
        case .spring:
            let w = Self.stiffness
            let x = (Double(run.from) + (Double(run.velocity) + w * Double(run.from)) * t) * exp(-w * t)
            return abs(x) < 0.25 ? 0 : CGFloat(x)
        }
    }

    /// Stops wherever the grid is, for fingers that land mid-slide.
    func hold() {
        resting = current
        run = nil
        generation += 1
    }

    func drag(by dx: CGFloat, limit: CGFloat) {
        resting = min(limit, max(-limit, resting + dx))
    }

    /// Eases from `from` (points from rest) home to 0.
    func settle(from: CGFloat, velocity: CGFloat, kind: Kind) {
        resting = 0
        generation += 1
        guard abs(from) > 0.5 else {
            run = nil
            return
        }
        run = Run(start: .now, from: from, velocity: velocity, kind: kind)
        let generation = generation
        let length = kind == .curve ? Self.duration : Self.springLength
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(length + 0.05))
            guard let self, self.generation == generation else { return }
            self.run = nil
        }
    }
}
