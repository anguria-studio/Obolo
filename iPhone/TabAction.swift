import SwiftUI
import UIKit

extension View {
    /// Makes the bar's last tab an action, with an optional long-press handler on that
    /// trailing button. The bar asks before it selects a tab, and is told no: a selection
    /// that is undone afterwards shows the tab's empty page for a moment.
    /// Goes on the content of a tab.
    func lastTabAction(_ action: @escaping () -> Void, onLongPress: (() -> Void)? = nil) -> some View {
        background(TabActionProbe(action: action, onLongPress: onLongPress).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct TabActionProbe: UIViewControllerRepresentable {
    let action: () -> Void
    let onLongPress: (() -> Void)?

    func makeUIViewController(context: Context) -> Probe { Probe() }

    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.delegate.action = action
        probe.onLongPress = onLongPress
        probe.attach()
    }

    final class Probe: UIViewController, UIGestureRecognizerDelegate {
        let delegate = Delegate()
        var onLongPress: (() -> Void)?
        private weak var attachedTabBar: UITabBar?
        private var longPressRecognizer: UILongPressGestureRecognizer?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attach()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attach()
        }

        /// In front of SwiftUI's own delegate, which still gets everything else.
        func attach() {
            guard let bar = tabBarController else { return }
            if bar.delegate !== delegate {
                delegate.original = bar.delegate
                bar.delegate = delegate
            }
            attachLongPress(to: bar.tabBar)
        }

        private func attachLongPress(to tabBar: UITabBar) {
            guard attachedTabBar !== tabBar else { return }
            if let existing = longPressRecognizer, let previous = attachedTabBar {
                previous.removeGestureRecognizer(existing)
            }
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            recognizer.minimumPressDuration = 0.38
            recognizer.cancelsTouchesInView = true
            recognizer.delegate = self
            tabBar.addGestureRecognizer(recognizer)
            attachedTabBar = tabBar
            longPressRecognizer = recognizer
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let onLongPress else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onLongPress()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === longPressRecognizer,
                  onLongPress != nil,
                  let tabBar = attachedTabBar,
                  !tabBar.isHidden,
                  tabBar.bounds.width > 0
            else { return false }
            let point = gestureRecognizer.location(in: tabBar)
            let isRTL = tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let hitWidth = min(84, tabBar.bounds.width * 0.28)
            return isRTL ? point.x <= hitWidth : point.x >= tabBar.bounds.width - hitWidth
        }
    }

    final class Delegate: NSObject, UITabBarControllerDelegate {
        var action: () -> Void = {}
        weak var original: (any UITabBarControllerDelegate)?

        func tabBarController(_ controller: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            guard tab !== controller.tabs.last else {
                action()
                return false
            }
            return original?.tabBarController?(controller, shouldSelectTab: tab) ?? true
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
    }
}
