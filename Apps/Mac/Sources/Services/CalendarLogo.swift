import AppKit
import SwiftUI

/// A display-only rendition of a downloaded logo for a calendar cell.
struct CalendarLogo {
    struct Canvas: Hashable {
        let background: Color.Resolved
        let prefersDarkVariant: Bool
    }

    enum Treatment: Equatable {
        case mark
        case tile
        case needsBacking
    }

    let image: NSImage
    let treatment: Treatment

    init(_ original: NSImage, on background: Color.Resolved) {
        guard let pixels = LogoPixels(original) else {
            image = original
            treatment = .needsBacking
            return
        }

        if pixels.hasClearMargins {
            if let mark = pixels.readableMark(on: background) {
                image = mark
                treatment = .mark
            } else {
                image = original
                treatment = .needsBacking
            }
        } else if pixels.removeWhiteBackdrop(),
                  let mark = pixels.readableMark(on: background, removedWhiteBackdrop: true) {
            image = mark
            treatment = .mark
        } else {
            image = original
            treatment = .tile
        }
    }

    /// Representative surfaces for fetching. Calendar rendering uses the actual cell fill.
    static var darkReference: Color.Resolved { LogoRaster.darkReference }
    static var lightReference: Color.Resolved { LogoRaster.lightReference }

    /// A site-provided mark with enough contrast on the requested surface, or in
    /// either appearance when choosing an icon from the site's general links.
    static func isClearMark(_ image: NSImage, on background: Color.Resolved? = nil) -> Bool {
        guard let pixels = LogoPixels(image), pixels.hasClearMargins else { return false }
        if let background { return pixels.readableBounds(on: background) != nil }
        return pixels.readableBounds(on: darkReference) != nil || pixels.readableBounds(on: lightReference) != nil
    }
}

private struct LogoPixels {
    private let bitmap: NSBitmapImageRep
    private let bytes: UnsafeMutablePointer<UInt8>
    private let width: Int
    private let height: Int
    private var count: Int { width * height }

    init?(_ image: NSImage) {
        // 96 pixels leaves room to trim padding and still draw sharp at 22 points.
        guard let bitmap = LogoImage.bitmap(from: image, maxDimension: 96),
              let bytes = bitmap.bitmapData else { return nil }
        self.bitmap = bitmap
        self.bytes = bytes
        width = bitmap.pixelsWide
        height = bitmap.pixelsHigh
    }

    private func offset(_ pixel: Int) -> Int {
        (pixel / width) * bitmap.bytesPerRow + (pixel % width) * 4
    }

    private func isClear(_ pixel: Int) -> Bool {
        bytes[offset(pixel) + 3] < 24
    }

    /// The pixels, for the rules both apps share.
    private var raster: LogoRaster {
        LogoRaster(bytes: UnsafePointer(bytes), width: width, height: height, bytesPerRow: bitmap.bytesPerRow)
    }

    var hasClearMargins: Bool { raster.hasClearMargins }

    private func isWhite(_ pixel: Int) -> Bool {
        let i = offset(pixel)
        let low = min(bytes[i], bytes[i + 1], bytes[i + 2])
        let high = max(bytes[i], bytes[i + 1], bytes[i + 2])
        let alpha = Int(bytes[i + 3])
        return alpha >= 24 && Int(low) * 255 >= alpha * 239 && Int(high - low) * 255 <= alpha * 10
    }

    /// Remove a near-white matte only if it surrounds a substantial mark. Fill from
    /// the perimeter so enclosed white details survive. Colored tiles and gradients
    /// that reach the perimeter keep their source appearance.
    func removeWhiteBackdrop() -> Bool {
        var visited = Array(repeating: false, count: count)
        var region: [Int] = []

        func visit(_ pixel: Int) {
            guard !visited[pixel], isClear(pixel) || isWhite(pixel) else { return }
            visited[pixel] = true
            region.append(pixel)
        }

        func seed(_ pixel: Int) -> Bool {
            visit(pixel)
            return visited[pixel]
        }

        for x in 0..<width {
            guard seed(x), seed((height - 1) * width + x) else { return false }
        }
        for y in 0..<height {
            guard seed(y * width), seed(y * width + width - 1) else { return false }
        }

        var cursor = 0
        var backdropPixels = 0
        while cursor < region.count {
            let pixel = region[cursor]
            if isWhite(pixel) { backdropPixels += 1 }
            if pixel % width > 0 { visit(pixel - 1) }
            if pixel % width < width - 1 { visit(pixel + 1) }
            if pixel >= width { visit(pixel - width) }
            if pixel < count - width { visit(pixel + width) }
            cursor += 1
        }

        guard backdropPixels * 3 >= count, (count - region.count) * 12 >= count else { return false }
        for pixel in region {
            let i = offset(pixel)
            bytes[i] = 0
            bytes[i + 1] = 0
            bytes[i + 2] = 0
            bytes[i + 3] = 0
        }
        return true
    }

    func readableBounds(on background: Color.Resolved) -> CGRect? { raster.readableBounds(on: background) }

    func readableMark(on background: Color.Resolved, removedWhiteBackdrop: Bool = false) -> NSImage? {
        guard let bounds = raster.readableBounds(on: background, removedWhiteBackdrop: removedWhiteBackdrop),
              let cropped = bitmap.cgImage?.cropping(to: bounds) else { return nil }
        return NSImage(cgImage: cropped, size: bounds.size)
    }
}
