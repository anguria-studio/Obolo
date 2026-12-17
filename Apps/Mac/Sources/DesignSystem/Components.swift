import AppKit
import SwiftUI
import OboloCore

/// The square in front of a subscription's name: its logo, or the letter that stands in
/// for one.
///
/// Four vocabularies, one diameter, so the All list's name column stays aligned whatever a row
/// chose: a fetched or dropped image, an emoji, an SF Symbol, or the first letter of the
/// name on a tinted square. 22pt unless a caller asks for another size; the glyph is
/// half the width of the square.
///
/// `.image` names a file in `LogoStore`, and a file that is missing — a document
/// restored onto a Mac that never fetched anything — falls back to the letter rather
/// than to a hole. That fallback is why every case still draws.
struct IconInitial: View {
    let subscription: Subscription
    var size: CGFloat = Token.Size.initialSmall

    var body: some View {
        ZStack {
            SubscriptionIcon.shape(size: size).fill(backing)
            glyph
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The logo on screen: the stored file this icon names, if it is there.
    private var image: NSImage? {
        guard case .image(let filename) = subscription.icon else { return nil }
        return LogoStore.shared.image(named: filename)
    }

    /// A logo sits on white rather than on the tint, the way a favicon does in a browser
    /// — most are opaque and cover it entirely, and the ones with transparency are
    /// almost always dark artwork that would disappear into a saturated circle.
    private var backing: Color {
        image == nil ? Token.color(subscription.tint) : .white
    }

    @ViewBuilder
    private var glyph: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                // Fills the square and is clipped by it: a wordmark that happens to be
                // wide loses its edges rather than floating in a letterbox.
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(SubscriptionIcon.shape(size: size))
        } else {
            switch subscription.icon {
            case .initial, .image, .letter:
                // `.image` lands here when the file is missing — see the note above.
                Text(Self.initial(of: subscription.name))
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(Token.onTint(subscription.tint))
            case .emoji(let emoji):
                // Emoji carry their own colour, so the tinted circle behind them would
                // only muddy them: the fill drops to a wash and the glyph does the work.
                Text(emoji)
                    .font(.system(size: size * 0.55))
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: size * 0.45, weight: .medium))
                    .foregroundStyle(Token.onTint(subscription.tint))
            }
        }
    }

    /// The first *character* of the name, uppercased through the current locale —
    /// `İ` in Turkish, not `I`. Grapheme-wise, so a name that starts with an emoji or
    /// a combining mark yields one whole character rather than half of one.
    static func initial(of name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "-" }
        return String(first).uppercased(with: .current)
    }
}

// MARK: - Menu pill

/// A pill that opens a native menu: its title, a chevron, and the items passed in.
///
/// One component for Settings' pickers, the form's currency and the form's Every, so the
/// border, height, padding, font, chevron, disabled colour, focus ring and accessibility
/// label are set in one place. Each `Size` draws exactly what its screen drew before.
struct DSMenuPill<Items: View>: View {
    enum Size {
        /// Settings: 26pt, mono 12.
        case small
        /// The form's rows: 28pt, mono 13, as tall as the date pills.
        case regular
        /// The form's currency menu: 30pt, mono 13.
        case large
        /// A currency symbol alone ("€"): 30pt, the symbol in mono 15, close to its chevron.
        case symbol
    }

    let title: String
    var size: Size = .regular
    /// The title stands for no choice yet ("Choose"): drawn `inkMuted`.
    var isPlaceholder = false
    /// What VoiceOver reads instead of the title.
    var accessibilityLabel: String?
    var accessibilityValue: String?
    @ViewBuilder let items: Items

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, size: Size = .regular, isPlaceholder: Bool = false, accessibilityLabel: String? = nil,
         accessibilityValue: String? = nil, @ViewBuilder items: () -> Items) {
        self.title = title
        self.size = size
        self.isPlaceholder = isPlaceholder
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.items = items()
    }

    var body: some View {
        pill
            .fixedSize()
            .dsFocusRing(Capsule())
            .accessibilityLabel(accessibilityLabel ?? title)
            .accessibilityValue(resolvedAccessibilityValue)
    }

    private var resolvedAccessibilityValue: String {
        if let accessibilityValue { return accessibilityValue }
        return accessibilityLabel != nil ? title : ""
    }

    @ViewBuilder
    private var pill: some View {
        switch size {
        case .small:
            // Settings' pill draws itself: a 1pt border that answers to hover and disabling.
            Menu { items } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(DSFonts.font(DSFonts.monoRegular, size: 12))
                        .tracking(0.5)
                        .foregroundStyle(!isEnabled ? DS.Palette.inkDisabled : isPlaceholder ? DS.Palette.inkMuted : DS.Palette.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(DS.Palette.inkMuted)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(height: 26)
                .overlay(
                    Capsule().strokeBorder(
                        !isEnabled ? DS.Palette.line : isHovering ? DS.Palette.inkMuted : DS.Palette.lineStrong,
                        lineWidth: 1
                    )
                )
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
        case .regular, .large, .symbol:
            // The form's pills are the secondary button, mono.
            Menu { items } label: {
                HStack(spacing: size == .symbol ? 2 : 6) {
                    if size == .symbol {
                        Text(title).font(DSFonts.font(DSFonts.monoRegular, size: 15))
                    } else {
                        Text(title).foregroundStyle(isPlaceholder ? DS.Palette.inkMuted : DS.Palette.ink)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10))
                        .foregroundStyle(DS.Palette.inkMuted)
                }
                .frame(minWidth: size == .symbol ? 24 : nil)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(DSSecondaryButtonStyle(height: size == .regular ? 28 : 30, mono: true))
        }
    }
}
