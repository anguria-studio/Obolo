import SwiftUI
import UIKit

/// A sideways drag on the days. It begins only sideways, and then the page does not scroll; a
/// drag up or down is the page's alone.
struct CalendarSwipe: UIGestureRecognizerRepresentable {
    enum Phase {
        case began
        /// Points since the last change.
        case changed(CGFloat)
        /// Points in all, and points per second at release.
        case ended(CGFloat, velocity: CGFloat)
    }

    let onPhase: (Phase) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .began:
            coordinator.last = x
            onPhase(.began)
        case .changed:
            onPhase(.changed(x - coordinator.last))
            coordinator.last = x
        case .ended:
            onPhase(.ended(x, velocity: pan.velocity(in: pan.view).x))
        case .cancelled, .failed:
            onPhase(.ended(0, velocity: 0))
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var last: CGFloat = 0

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }

        /// The page's scroll waits for this one to say the drag is not sideways.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
