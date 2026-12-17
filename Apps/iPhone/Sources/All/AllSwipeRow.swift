import SwiftUI
import UIKit

extension AllSwipeAction {
    var fill: Color { self == .delete ? DesignSystem.Palette.danger : DesignSystem.Palette.bg400 }
    var ink: Color { self == .delete ? DesignSystem.Palette.dangerInk : DesignSystem.Palette.ink }
}

/// A card that a sideways swipe to the left slides over its two actions. Where it rests is the
/// list's to say (`isOpen`), so that only one is open; a finger moves it in between. It never
/// goes past the list's edge.
struct AllSwipeRow<Card: View>: View {
    let actions: [AllSwipeAction]
    let isOpen: Bool
    /// A finger has taken the card.
    let onBegin: () -> Void
    /// The finger lifted: where it comes to rest. `.full` also asks for the last action.
    let onRest: (CardSwipe.Rest) -> Void
    let onAction: (AllSwipeAction) -> Void
    /// Where it is on the screen, while it is open.
    let onFrame: (CGRect) -> Void
    @ViewBuilder let card: Card

    /// Where the finger has it, while one does.
    @State private var drag: CGFloat?
    @State private var frame: CGRect = .zero
    @State private var isPastFull = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var offset: CGFloat { drag ?? (isOpen ? -CardSwipe.openWidth : 0) }

    var body: some View {
        card
            .offset(x: offset)
            .background(alignment: .trailing) {
                if offset < 0 { actionViews(reveal: -offset) }
            }
            // Not over the screen's margin: the card goes under the list's edge.
            .clipped()
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { next in
                frame = next
                if isOpen { onFrame(next) }
            }
            .onChange(of: isOpen) { _, open in
                if open { onFrame(frame) } else { isPastFull = false }
            }
            .gesture(CardPan(isOpen: isOpen, onBegin: began, onChange: moved, onEnd: ended))
    }

    private func actionViews(reveal: CGFloat) -> some View {
        let widths = CardSwipe.widths(reveal: reveal, isFull: isPastFull)
        return HStack(spacing: CardSwipe.spacing) {
            if let first = actions.first, actions.count > 1 {
                button(first)
                    .frame(width: widths.first)
                    .opacity(isPastFull ? 0 : 1)
            }
            if let last = actions.last {
                button(last).frame(width: widths.last)
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    private func button(_ action: AllSwipeAction) -> some View {
        Button { onAction(action) } label: {
            VStack(spacing: 4) {
                Image(systemName: action.symbol).phoneSymbol(22)
                Text(action.title)
                    .font(DesignSystem.font(.sansMedium, 12))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(action.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(action.fill))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(minHeight: 64)
    }

    // MARK: The finger

    private var settle: Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.86)
    }

    private func began() {
        onBegin()
        drag = offset
    }

    private func moved(_ translation: CGFloat) {
        let next = CardSwipe.offset(translation: translation, isOpen: isOpen, width: frame.width)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { drag = next }
        let full = CardSwipe.isFull(next, width: frame.width)
        guard full != isPastFull else { return }
        if full { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.25, dampingFraction: 0.8)) { isPastFull = full }
    }

    private func ended(_ translation: CGFloat?) {
        // Cancelled by the system: back where it was.
        guard let translation else {
            withAnimation(settle) {
                drag = nil
                isPastFull = false
            }
            return
        }
        let rest = CardSwipe.rest(after: CardSwipe.offset(translation: translation, isOpen: isOpen, width: frame.width), width: frame.width)
        if rest == .open, !isOpen { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        withAnimation(settle) {
            drag = nil
            isPastFull = false
            onRest(rest)
        }
    }
}

/// A pan that only begins on a clearly sideways drag: an upward or downward one is left to the
/// list, which waits for this one to give up. UIKit's, because a SwiftUI drag inside a scroll
/// view takes the vertical drags too.
private struct CardPan: UIGestureRecognizerRepresentable {
    let isOpen: Bool
    let onBegin: () -> Void
    let onChange: (CGFloat) -> Void
    /// The translation it ended at; `nil` when it was cancelled.
    let onEnd: (CGFloat?) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        context.coordinator.isOpen = isOpen
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isOpen = isOpen
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began:
            onBegin()
            onChange(translation)
        case .changed: onChange(translation)
        case .ended: onEnd(translation)
        case .cancelled, .failed: onEnd(nil)
        default: break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            // The velocity says where it is going; a slow drag has only its translation.
            let dx = abs(velocity.x) + abs(velocity.y) > 1 ? velocity.x : translation.x
            let dy = abs(velocity.x) + abs(velocity.y) > 1 ? velocity.y : translation.y
            return CardSwipe.takesDrag(dx: dx, dy: dy, isOpen: isOpen)
        }

        /// The list's own pan waits for this one to fail, which a vertical drag makes it do at once.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
