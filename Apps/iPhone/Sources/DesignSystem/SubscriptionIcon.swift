import OboloCore
import SwiftUI
import UIKit

/// A subscription's icon: its logo if this phone has it, otherwise its letter, emoji or
/// symbol on a quiet tile.
struct SubscriptionIcon: View {
    let subscription: Subscription
    var size: CGFloat = 38
    /// A logo that was fetched but is not saved yet.
    var unsaved: FormLogo.Found?

    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: (size / 4).rounded(), style: .continuous) }

    var body: some View {
        Group {
            if let logo = logo?.image(isDark: colorScheme == .dark) {
                // In dark the site's own dark icon sits on the tile; any other logo on white,
                // with an edge in light, where white is the ground too.
                Image(uiImage: logo.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: logo.isOnTile ? .fit : .fill)
                    .padding(logo.isOnTile ? size * 0.14 : 0)
                    .frame(width: size, height: size)
                    .background(logo.isOnTile ? DesignSystem.Palette.bg300 : .white)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: logo.isOnTile || colorScheme == .light ? 1 : 0))
            } else if case .letter(let color) = subscription.icon {
                // Picked on purpose: the colour, as on the Mac.
                Text(verbatim: Self.letter(of: subscription.name))
                    .font(DesignSystem.fixedFont(.monoMedium, (size * 0.37).rounded()))
                    .foregroundStyle(DesignSystem.letterInk(color))
                    .frame(width: size, height: size)
                    .background(shape.fill(DesignSystem.letter(color)))
            } else {
                mark
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .lineLimit(1)
                    .frame(width: size, height: size)
                    .background(shape.fill(DesignSystem.Palette.bg300))
                    .overlay(shape.strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
            }
        }
        .opacity(subscription.status.isBilling ? 1 : 0.4)
        .accessibilityHidden(true)
    }

    private var logo: SubscriptionLogos.Logo? {
        if let unsaved, FormLogo.takesLogo(subscription.icon) { return SubscriptionLogos.logo(unsaved) }
        guard case .image(let name) = subscription.icon else { return nil }
        return SubscriptionLogos.shared.logo(named: name)
    }

    /// The Mac's letter for a name.
    static func letter(of name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    @ViewBuilder
    private var mark: some View {
        switch subscription.icon {
        case .emoji(let value): Text(value).font(.system(size: size * 0.47))
        case .symbol(let name): Image(systemName: name).font(.system(size: size * 0.42))
        default:
            Text(verbatim: Self.letter(of: subscription.name))
                .font(DesignSystem.fixedFont(.monoMedium, (size * 0.37).rounded()))
        }
    }
}

/// The logos on this phone, beside the library, under the Mac's names.
@MainActor
@Observable
final class SubscriptionLogos {
    struct Logo {
        let light: UIImage?
        /// The site's own dark-mode version.
        let dark: UIImage?

        /// The Mac's choice: in dark the dark one, if there is one. In light only the light
        /// one; without it, the letter.
        func image(isDark: Bool) -> (image: UIImage, isOnTile: Bool)? {
            if isDark, let dark { return (dark, true) }
            return light.map { ($0, false) }
        }
    }

    static let shared = SubscriptionLogos()

    @ObservationIgnored private var cache: [String: Logo?] = [:]
    @ObservationIgnored private let files = LogoFiles.standard
    /// Moves when a file does: a logo fetched again keeps its name.
    private var revision = 0

    private init() {
        NotificationCenter.default.addObserver(forName: LogoFiles.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cache.removeAll()
                self?.revision += 1
            }
        }
    }

    static func logo(_ found: FormLogo.Found) -> Logo? {
        logo(light: UIImage(data: found.logo), dark: found.dark.flatMap(UIImage.init(data:)))
    }

    private static func logo(light: UIImage?, dark: UIImage?) -> Logo? {
        light == nil && dark == nil ? nil : Logo(light: light, dark: dark)
    }

    func logo(named name: String) -> Logo? {
        _ = revision
        if let known = cache[name] { return known }
        let logo = Self.logo(light: read(files.url(name)), dark: read(files.darkURL(besideLogo: name)))
        cache[name] = .some(logo)
        return logo
    }

    private func read(_ url: URL?) -> UIImage? {
        url.flatMap { UIImage(contentsOfFile: $0.path(percentEncoded: false)) }
    }
}
