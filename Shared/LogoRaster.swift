import SwiftUI

/// The pixels of a logo, 8-bit RGBA with the alpha already in the channels, and the rules
/// that tell a mark from a tile.
struct LogoRaster {
    let bytes: UnsafePointer<UInt8>
    let width: Int
    let height: Int
    let bytesPerRow: Int

    /// Representative surfaces for fetching.
    static var darkReference: Color.Resolved { .init(red: 0.14, green: 0.14, blue: 0.15) }
    static var lightReference: Color.Resolved { .init(red: 0.95, green: 0.95, blue: 0.96) }

    private func offset(_ pixel: Int) -> Int {
        (pixel / width) * bytesPerRow + (pixel % width) * 4
    }

    private func isClear(_ pixel: Int) -> Bool {
        bytes[offset(pixel) + 3] < 24
    }

    /// Inspect the middle of each edge. Transparent corners alone can belong to a
    /// rounded app tile. Transparent padding inside the canvas also counts.
    var hasClearMargins: Bool {
        var inspected = 0
        var clear = 0
        for y in 0..<height {
            for x in 0..<width where (x >= width / 4 && x < width - width / 4)
                || (y >= height / 4 && y < height - height / 4) {
                inspected += 1
                if isClear(y * width + x) { clear += 1 }
            }
        }
        return clear * 6 >= inspected
    }

    private static let linearColor = (0...255).map { value in
        let component = Double(value) / 255
        return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    private static func linearComponent(_ byte: Double) -> Double {
        linearColor[min(255, max(0, Int(byte.rounded())))]
    }

    func readableBounds(on background: Color.Resolved, removedWhiteBackdrop: Bool = false) -> CGRect? {
        let backgroundLuminance = 0.2126 * Double(background.linearRed)
            + 0.7152 * Double(background.linearGreen) + 0.0722 * Double(background.linearBlue)
        let backgroundRed = Double(background.red) * 255
        let backgroundGreen = Double(background.green) * 255
        let backgroundBlue = Double(background.blue) * 255
        var left = width, right = -1, top = height, bottom = -1
        var solid = 0
        var readable = 0
        var vividReadable = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = offset(y * width + x)
                let alpha = bytes[i + 3]
                guard alpha >= 32 else { continue }
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                guard alpha >= 200 else { continue }
                solid += 1
                // The bitmap channels already include alpha. Blend in the uncovered
                // part of the cell before comparing luminance.
                let uncovered = Double(255 - alpha) / 255
                let red = Double(bytes[i]) + backgroundRed * uncovered
                let green = Double(bytes[i + 1]) + backgroundGreen * uncovered
                let blue = Double(bytes[i + 2]) + backgroundBlue * uncovered
                let luminance = 0.2126 * Self.linearComponent(red)
                    + 0.7152 * Self.linearComponent(green) + 0.0722 * Self.linearComponent(blue)
                let contrast = (max(luminance, backgroundLuminance) + 0.05)
                    / (min(luminance, backgroundLuminance) + 0.05)
                // On a pale cell, vivid marks also stand out by hue. Near-white
                // marks still need the stronger luminance difference.
                let channelSpread = max(red, green, blue) - min(red, green, blue)
                let hasColorContrast = backgroundLuminance > 0.5 && channelSpread >= 64
                let minimumContrast = hasColorContrast ? 1.8 : 2.5
                if contrast >= minimumContrast {
                    readable += 1
                    if hasColorContrast { vividReadable += 1 }
                }
            }
        }
        // A light gradient can have a pale side and still read clearly without its white
        // tile. Only vivid pixels on a light cell qualify for the lower 40% threshold.
        let vividMark = removedWhiteBackdrop && vividReadable * 5 >= solid * 2
        guard solid > 0, readable * 2 >= solid || vividMark else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}
