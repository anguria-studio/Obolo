import AppKit

extension LogoJudge {
    /// The Mac's own reading of an image.
    static let platform = LogoJudge(
        side: { NSImage(data: $0).map(LogoImage.largestSide(of:)) },
        isClearMark: { data, onDark in
            NSImage(data: data).map { CalendarLogo.isClearMark($0, on: onDark ? CalendarLogo.darkReference : nil) } ?? false
        }
    )

    static let userAgent = """
    Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 \
    (KHTML, like Gecko) Version/17.0 Safari/605.1.15
    """
}
