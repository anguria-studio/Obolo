import AppKit
import SwiftUI
import OboloCore
import OboloImport

// Small pieces the Import screens share, where the design system has none.

/// The square for files: a document on a `bg300` tile, as the Start screen's Files card
/// draws it, and above the results of files read on their own.
struct FileSourceTile: View {
    var size: CGFloat = 36
    /// Size / 4 unless set (the 34pt source row's tile is 8).
    var cornerRadius: CGFloat?
    /// The glyph's point size; size × 0.48 unless set.
    var glyph: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius ?? size / 4, style: .continuous)
        Image(systemName: "doc.text")
            .font(.system(size: glyph ?? size * 0.48, weight: .light))
            .foregroundStyle(DS.Palette.inkMuted)
            .frame(width: size, height: size)
            .background(shape.fill(DS.Palette.bg300))
            .overlay(shape.strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
            .accessibilityHidden(true)
    }
}

/// The square for the Mail source: the envelope on a `bg300` tile with a hairline, as the
/// Import boards draw it (36pt on the Start screen, 34pt in the source row over the scan).
struct MailSourceTile: View {
    var size: CGFloat = 36
    /// Size / 4 unless set (the 34pt source row's tile is 8).
    var cornerRadius: CGFloat?
    /// The glyph's point size; half the size unless set.
    var glyph: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius ?? size / 4, style: .continuous)
        Image(systemName: "envelope.open")
            .font(.system(size: glyph ?? size * 0.5, weight: .light))
            .foregroundStyle(DS.Palette.inkMuted)
            .frame(width: size, height: size)
            .background(shape.fill(DS.Palette.bg300))
            .overlay(shape.strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
            .accessibilityHidden(true)
    }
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

extension EnvironmentValues {
    /// Which Gmail account, if any, holds each email in the results
    /// (`MailFinderPresentation.gmailAccount(for:in:)`): VIEW ↗ opens a message there.
    @Entry var finderGmailLinks: MailFinderPresentation.GmailLinks = .none
}

/// "Open ↗" on a file chosen this session, in its default app; "View ↗" on an email in
/// Gmail, in the default browser.
struct ViewMailLink: View {
    let url: URL
    let subject: String
    var title = "View"
    var height: CGFloat = 26

    private var noun: String { url.isFileURL ? "file" : "email" }

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(FinderPillStyle(height: height))
        .dsFocusRing(Capsule())
        .help(subject)
        .accessibilityLabel("\(title) \(noun): \(subject)")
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
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
            .onAppear {
                guard !reduceMotion else { return }
                dim = true
            }
    }
}

/// The scan's 60-tick progress bar (`MailFinderPresentation.tickBar`): lit by the real
/// fraction; every tick pulsing together while an email scan's total is unknown; for one
/// file read, a band of accent sweeping left to right, drawn from a timeline that counts
/// from `startedAt` (the model holds only that moment), or still in `accent-tint` under
/// Reduce Motion.
struct FinderTickBar: View {
    let bar: MailFinderPresentation.TickBar
    /// When the read began, for the sweep.
    var startedAt: Date?
    /// What VoiceOver reads (`MailFinderPresentation.tickBarValue`).
    let value: String
    var count = MailFinderPresentation.tickCount
    /// The sweep's origin when no read start is known: the moment the bar appeared.
    @State private var appeared = Date()

    var body: some View {
        Group {
            switch bar {
            case .filled(let lit):
                ticks { $0 < lit ? DS.Palette.accent : DS.Palette.bg400 }
            case .searching:
                ticks { _ in DS.Palette.bg400 }.finderPulse()
            case .still:
                ticks { _ in DS.Palette.accentTint }
            case .sweep:
                TimelineView(.animation) { context in
                    let seconds = context.date.timeIntervalSince(startedAt ?? appeared)
                    HStack(spacing: 3) {
                        ForEach(0..<count, id: \.self) { index in
                            let shape = RoundedRectangle(cornerRadius: 1)
                            shape.fill(DS.Palette.bg400)
                                .overlay(shape.fill(DS.Palette.accent)
                                    .opacity(MailFinderPresentation.sweepLevel(tick: index, seconds: seconds)))
                        }
                    }
                }
            }
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityLabel("Scan progress")
        .accessibilityValue(value)
    }

    private func ticks(_ color: @escaping (Int) -> Color) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1).fill(color(index))
            }
        }
    }
}
