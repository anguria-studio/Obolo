import Foundation
#if canImport(AppKit)
import AppKit
/// Platform image type held by Import's logo caches (`NSImage` on macOS, `UIImage` on iOS).
public typealias ImportLogoImage = NSImage
#elseif canImport(UIKit)
import UIKit
/// Platform image type held by Import's logo caches (`NSImage` on macOS, `UIImage` on iOS).
public typealias ImportLogoImage = UIImage
#endif

public extension ImportLogoImage {
    /// Decodes raw fetched logo bytes into a platform image.
    static func fromImportLogoData(_ data: Data) -> ImportLogoImage? {
        ImportLogoImage(data: data)
    }
}
