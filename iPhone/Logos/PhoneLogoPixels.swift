import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads and writes logo images with the frameworks the phone has.
enum PhoneLogoPixels {
    /// The larger side of the largest image in the data, in pixels: an `.ico` carries
    /// several at once.
    static func side(_ data: Data) -> Int? { largest(data)?.side }

    /// The PNG a logo file holds: no larger than 256 pixels; `nil` below 24, or for
    /// something that is not an image.
    static func png(_ data: Data) -> Data? {
        guard let side = side(data), side >= LogoRules.minimumDimension,
              let image = image(data, longest: LogoRules.maximumDimension)
        else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }

    /// By the Mac's rule: clear margins, and enough contrast on the dark surface, or on
    /// either of the two.
    static func isClearMark(_ data: Data, onDark: Bool) -> Bool {
        guard let image = image(data, longest: 96) else { return false }
        let width = image.width, height = image.height, bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress,
                  let context = CGContext(
                      data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let raster = LogoRaster(
                bytes: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), width: width, height: height, bytesPerRow: bytesPerRow
            )
            guard raster.hasClearMargins else { return false }
            return raster.readableBounds(on: LogoRaster.darkReference) != nil
                || (!onDark && raster.readableBounds(on: LogoRaster.lightReference) != nil)
        }
    }

    private static func largest(_ data: Data) -> (source: CGImageSource, index: Int, side: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var best: (source: CGImageSource, index: Int, side: Int)?
        for index in 0..<CGImageSourceGetCount(source) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int
            else { continue }
            let side = max(width, height)
            if side > best?.side ?? 0 { best = (source, index, side) }
        }
        return best
    }

    /// The largest image, never enlarged. Decoded at its smaller size, so that a huge one
    /// never takes its whole size in memory.
    private static func image(_ data: Data, longest: Int) -> CGImage? {
        guard let best = largest(data) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(best.source, best.index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longest, best.side),
        ] as CFDictionary)
    }
}
