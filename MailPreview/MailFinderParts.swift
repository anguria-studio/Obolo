import AppKit
import SwiftUI
import OboloCore

// Small pieces the Find subscriptions screens share, where the design system has none.

/// The square for a mail source, with the source's real icon.
///
/// Gmail: Google's own mark from the preview's asset catalog, unaltered, on a light tile in
/// both themes (the board's tile; the multicolour mark loses its red against a dark fill).
/// Apple Mail: the Mail app's icon from the system, drawn as it is since an app icon has
/// its own shape, or the envelope symbol on the usual tile when Mail cannot be found.
struct MailSourceTile: View {
    let isGmail: Bool
    var size: CGFloat = 36

    var body: some View {
        let shape = SubscriptionIcon.shape(size: size)
        Group {
            if isGmail {
                Image(.mailSourceGmail)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(size * 0.18)
                    .frame(width: size, height: size)
                    .background(shape.fill(Self.lightTile))
                    .overlay(shape.strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
            } else if let icon = Self.mailIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "envelope").font(.system(size: size * 0.44, weight: .regular))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .frame(width: size, height: size)
                    .background(shape.fill(DS.Palette.bg300))
                    .overlay(shape.strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
            }
        }
        .accessibilityHidden(true)
    }

    /// The board's light tile: near-white in dark, white in light.
    private static let lightTile = Color(dark: 0xF2F2F0, light: 0xFFFFFF)

    /// The Mail app's icon, looked up once by bundle identifier.
    @MainActor private static let mailIcon: NSImage? = {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }()
}

/// A suggestion's tile: the app's own letter tile for a row that is not stored yet, or the
/// stored row's icon once it is.
struct CandidateTile: View {
    let name: String
    var stored: Subscription?
    /// A logo fetched for the suggestion, drawn as `SubscriptionIcon` draws a stored one.
    var logo: (logo: NSImage, dark: NSImage?)?
    var size: CGFloat = 32

    var body: some View {
        if let stored {
            SubscriptionIcon(subscription: stored, size: size)
        } else {
            SubscriptionIcon(subscription: Self.placeholder(name), size: size, unsavedLogo: logo)
        }
    }

    static func placeholder(_ name: String) -> Subscription {
        Subscription(id: Self.placeholderID, name: name.isEmpty ? "?" : name, categoryID: Self.placeholderID,
                     price: 0, currency: "EUR", cycle: .monthly)
    }

    private static let placeholderID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}

/// The small mono outline pill: "View ↗", "Show 3 more emails".
struct FinderPillStyle: ButtonStyle {
    var height: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, height: height)
    }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let height: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.ink)
                .padding(.horizontal, 10)
                .frame(height: height)
                .background(Capsule().fill(configuration.isPressed ? DS.Palette.bg400 : isHovering ? DS.Palette.bg300 : .clear))
                .overlay(Capsule().strokeBorder(isHovering ? DS.Palette.inkMuted : DS.Palette.lineStrong, lineWidth: DS.hairline))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Capsule())
                .onHover { isHovering = $0 }
        }
    }
}

/// "View ↗": opens an email in Gmail or Apple Mail.
struct ViewMailLink: View {
    let url: URL
    let subject: String
    var title = "View"

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(FinderPillStyle())
        .dsFocusRing(Capsule())
        .help(subject)
        .accessibilityLabel("\(title) email: \(subject)")
    }
}

/// A card row that is a button and nothing else (a group header): `bg300` under the
/// pointer, square edges (the card clips them).
struct FinderRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let lit = configuration.isPressed || isHovering || (isFocused && InputModality.shared.isKeyboard)
            configuration.label
                .background(Rectangle().fill(lit ? DS.Palette.bg300 : .clear))
                .animation(.easeOut(duration: 0.12), value: lit)
                .onHover { isHovering = $0 }
        }
    }
}

/// The chevron of an accordion row: right when closed, down when open.
struct FinderChevron: View {
    let isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(DS.Palette.inkMuted)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .animation(reduceMotion ? nil : .timingCurve(0.32, 0.72, 0, 1, duration: 0.18), value: isOpen)
            .frame(width: 14)
            .accessibilityHidden(true)
    }
}

struct FinderDivider: View {
    var body: some View {
        Rectangle().fill(DS.Palette.line).frame(height: DS.hairline)
    }
}

/// A button that is part of a row with other controls beside it: no fill of its own, so
/// the row's one hover background (`finderRowHover`) covers it and its neighbours alike.
struct FinderRowPartStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct FinderRowHover: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(Rectangle().fill(isHovering ? DS.Palette.bg300 : .clear))
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

extension View {
    /// One hover background for a whole card row, edge to edge, its trailing controls
    /// included; they keep their own hover and pressed look on top.
    func finderRowHover() -> some View {
        modifier(FinderRowHover())
    }

    /// A gentle opacity pulse for "still working" placeholders. Still under Reduce Motion.
    func finderPulse() -> some View {
        modifier(FinderPulse())
    }
}

private struct FinderPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion ? 0.7 : dim ? 0.35 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

/// The scan's 60-tick progress bar. With no total yet, every tick pulses together.
struct FinderTickBar: View {
    /// Lit ticks; nil while the amount of work is unknown.
    let lit: Int?
    var count = MailFinderPresentation.tickCount

    var body: some View {
        Group {
            if let lit {
                ticks { $0 < lit ? DS.Palette.accent : DS.Palette.bg400 }
            } else {
                ticks { _ in DS.Palette.bg400 }.finderPulse()
            }
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityLabel("Scan progress")
        .accessibilityValue(lit.map { "\(Int((Double($0) / Double(count) * 100).rounded())) percent" } ?? "Searching")
    }

    private func ticks(_ color: @escaping (Int) -> Color) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1).fill(color(index))
            }
        }
    }
}
