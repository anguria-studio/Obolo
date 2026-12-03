import SwiftUI
import UIKit

extension View {
    /// Makes the bar's last tab an action. The bar asks before it selects a tab, and is told
    /// no: a selection that is undone afterwards shows the tab's empty page for a moment.
    /// Goes on the content of a tab.
    func lastTabAction(_ action: @escaping () -> Void) -> some View {
        background(TabActionProbe(action: action).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct TabActionProbe: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Probe { Probe() }

    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.delegate.action = action
        probe.attach()
    }

    final class Probe: UIViewController {
        let delegate = Delegate()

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
            guard let bar = tabBarController, bar.delegate !== delegate else { return }
            delegate.original = bar.delegate
            bar.delegate = delegate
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
