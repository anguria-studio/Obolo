import Foundation

extension LogoJudge {
    /// The phone's own reading of an image. It does not read SVG.
    static let platform = LogoJudge(
        side: { PhoneLogoPixels.side($0) },
        isClearMark: { PhoneLogoPixels.isClearMark($0, onDark: $1) }
    )

    static let userAgent = """
    Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 \
    (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1
    """
}
