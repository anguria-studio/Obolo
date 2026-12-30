import AppKit
import SwiftUI
import Testing

@MainActor
@Suite("Mac canvas rendering")
struct OboloCanvasTests {
    @Test("Home and the toolbar draw their first frame in a Mac window")
    func firstFrame() throws {
        // A standalone ImageRenderer skips the live RenderBox path that crashed at launch.
        // Flush the actual layer tree without ever ordering the window on screen.
        let content = HStack {
            EmptySlab(animated: false)
            GearIcon().frame(width: 18, height: 18)
            WarningIcon().frame(width: 16, height: 16)
        }.frame(width: 320, height: 240)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.display()
        CATransaction.flush()
        #expect(host.bounds.size == CGSize(width: 320, height: 240))
        #expect(!window.isVisible)
    }

    @Test("The bitmap fallback preserves foreground, appearance and transparency",
          arguments: [1, 2], [ColorScheme.light, .dark])
    func bitmapAppearance(scale: Int, scheme: ColorScheme) throws {
        let canvas = Canvas { context, size in
            let corner = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height / 2)
            context.fill(Path(corner), with: .style(.foreground))
            let color: Color = context.environment.colorScheme == .dark ? .white : .black
            context.fill(Path(corner.offsetBy(dx: corner.width, dy: 0)), with: .color(color))
        }
        let view = BitmapCanvas(canvas: canvas)
            .frame(width: 8, height: 8)
            .foregroundStyle(Color.red)
            .environment(\.displayScale, CGFloat(scale))
            .environment(\.colorScheme, scheme)
        let image = try #require(ViewBitmap.render(view, scale: CGFloat(scale)))
        #expect(image.width == 8 * scale)
        #expect(image.height == 8 * scale)

        let bitmap = NSBitmapImageRep(cgImage: image)
        let ink = try #require(bitmap.colorAt(x: 2 * scale, y: 2 * scale)?.usingColorSpace(.sRGB))
        #expect(ink.redComponent > 0.9)
        #expect(ink.greenComponent < 0.4)
        let adaptive = try #require(bitmap.colorAt(x: 6 * scale, y: 2 * scale)?.usingColorSpace(.sRGB))
        #expect(adaptive.alphaComponent > 0.95)
        #expect(scheme == .dark ? adaptive.redComponent > 0.95 : adaptive.redComponent < 0.05)
        let clear = try #require(bitmap.colorAt(x: 2 * scale, y: 6 * scale))
        #expect(clear.alphaComponent == 0)
    }

    @Test("A collapsed canvas skips the bitmap allocation")
    func collapsedCanvas() {
        #expect(ViewBitmap.render(Color.clear.frame(width: 0, height: 8)) == nil)
        #expect(ViewBitmap.render(Color.clear.frame(width: 8, height: 0)) == nil)
    }
}
