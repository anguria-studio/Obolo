import SwiftUI
import UIKit

extension View {
    /// Holds the whole window in `theme`: what is presented over it, panels, alerts and the
    /// keyboard included, and nothing that is open is built again.
    func phoneTheme(_ theme: PhoneTheme) -> some View {
        background(PhoneThemeHolder(theme: theme).accessibilityHidden(true))
    }
}

private struct PhoneThemeHolder: UIViewRepresentable {
    let theme: PhoneTheme

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.style = switch theme {
        case .dark: .dark
        case .light: .light
        case .system: .unspecified
        }
    }

    final class Probe: UIView {
        var style = UIUserInterfaceStyle.dark { didSet { apply() } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}
