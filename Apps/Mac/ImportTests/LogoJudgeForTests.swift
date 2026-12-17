import Foundation
import ImageIO

// What the app normally provides to `LogoFetcher` (`Shared/Services/LogoFetcher.swift`), for this
// hostless bundle. The Mac app's own `Apps/Mac/Sources/Services/LogoJudge.swift` is not compiled into
// `ImportTests`, so these do not clash with it; the shipping test target compiles that
// file instead and never sees this one.
extension LogoJudge {
    /// Reads the larger side of the largest frame with ImageIO, and never calls a mark
    /// clear. `isBlank` keeps its shared default.
    static let platform = LogoJudge(
        side: { data in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let sides = (0..<CGImageSourceGetCount(source)).compactMap { index -> Int? in
                guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
                else { return nil }
                return max(width, height)
            }
            return sides.max().flatMap { $0 > 0 ? $0 : nil }
        },
        isClearMark: { _, _ in false }
    )

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15"
}
