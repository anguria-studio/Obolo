import Metal
import SwiftUI

/// The macOS 15 virtual GPU exposes a Metal device but no Mac2 support.
/// A live Canvas can abort in RenderBox before it draws its first frame.
struct OboloCanvas: View {
    private static let supportsDirectDrawing: Bool = {
        if #available(macOS 26, *) { return true }
        return MTLCreateSystemDefaultDevice()?.supportsFamily(.mac2) == true
    }()

    let renderer: (inout GraphicsContext, CGSize) -> Void

    var body: some View {
        let canvas = Canvas(renderer: renderer)
        if Self.supportsDirectDrawing {
            canvas
        } else {
            BitmapCanvas(canvas: canvas)
        }
    }
}

/// Keep the same drawing commands, appearance and point coordinates as the live canvas.
struct BitmapCanvas: View {
    let canvas: Canvas<EmptyView>
    @Environment(\.self) private var environment

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let content = canvas
                .frame(width: size.width, height: size.height)
                .environment(\.self, environment)
            if let image = ViewBitmap.render(content, scale: environment.displayScale) {
                Image(decorative: image, scale: environment.displayScale)
                    .resizable()
            }
        }
    }
}

@MainActor
enum ViewBitmap {
    /// Draw directly into a bitmap. ImageRenderer's image getters can ask
    /// RenderBox for a Metal texture even on a Mac without a usable GPU.
    static func render(_ content: some View, scale: CGFloat = 1) -> CGImage? {
        guard scale.isFinite, scale > 0 else { return nil }
        var image: CGImage?
        ImageRenderer(content: content).render(rasterizationScale: scale) { size, draw in
            guard let width = Int(exactly: ceil(size.width * scale)), width > 0,
                  let height = Int(exactly: ceil(size.height * scale)), height > 0 else { return }
            guard let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.scaleBy(x: scale, y: scale)
            draw(context)
            image = context.makeImage()
        }
        return image
    }
}
