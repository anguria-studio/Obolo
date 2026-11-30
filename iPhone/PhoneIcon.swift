import OboloCore
import SwiftUI
import UIKit

/// A subscription's icon: its logo if this phone has it, otherwise its letter, emoji or
/// symbol on a quiet tile.
struct PhoneIcon: View {
    let subscription: Subscription
    var size: CGFloat = 38

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: (size / 4).rounded(), style: .continuous) }

    var body: some View {
        Group {
            if case .image(let name) = subscription.icon, let logo = PhoneLogos.shared.logo(named: name) {
                // The site's own dark icon sits on the tile; any other logo on white.
                Image(uiImage: logo.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: logo.isDark ? .fit : .fill)
                    .padding(logo.isDark ? size * 0.14 : 0)
                    .frame(width: size, height: size)
                    .background(logo.isDark ? PhoneDS.Palette.bg300 : .white)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: logo.isDark ? 1 : 0))
            } else if case .letter(let color) = subscription.icon {
                // Picked on purpose: the colour, as on the Mac.
                Text(verbatim: Self.letter(of: subscription.name))
                    .font(PhoneDS.font(.monoMedium, (size * 0.37).rounded()))
                    .foregroundStyle(PhoneDS.Palette.accentInk)
                    .frame(width: size, height: size)
                    .background(shape.fill(PhoneDS.letter(color)))
            } else {
                mark
                    .foregroundStyle(PhoneDS.Palette.ink)
                    .lineLimit(1)
                    .frame(width: size, height: size)
                    .background(shape.fill(PhoneDS.Palette.bg300))
                    .overlay(shape.strokeBorder(PhoneDS.Palette.line, lineWidth: 1))
            }
        }
        .opacity(subscription.status.isBilling ? 1 : 0.4)
        .accessibilityHidden(true)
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
                .font(PhoneDS.font(.monoMedium, (size * 0.37).rounded()))
        }
    }
}

/// The logos on this phone, beside the library, under the Mac's names.
@MainActor
final class PhoneLogos {
    struct Logo {
        let image: UIImage
        /// The site's own dark-mode version.
        let isDark: Bool
    }

    static let shared = PhoneLogos()

    private var cache: [String: Logo?] = [:]
    private let files = PhoneLogoFiles.standard

    func logo(named name: String) -> Logo? {
        if let known = cache[name] { return known }
        let logo = read(files.darkURL(besideLogo: name)).map { Logo(image: $0, isDark: true) }
            ?? read(files.url(name)).map { Logo(image: $0, isDark: false) }
        cache[name] = .some(logo)
        return logo
    }

    private func read(_ url: URL?) -> UIImage? {
        url.flatMap { UIImage(contentsOfFile: $0.path(percentEncoded: false)) }
    }
}
