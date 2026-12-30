import SwiftUI

#if os(iOS)
private typealias OboloCanvas = Canvas<EmptyView>
#endif

/// The empty slab uses dashed outlines in `inkMuted` and an orange dot. Its floor is centred
/// at (120, 132) in a 240 × 200 coordinate space. All uses a smaller scale.
///
/// It builds once per window, or launch (see `HomeBuildLog`): the floor fades in (0.4 s),
/// the slab draws itself left to right (0.8 s from 0.25 s), the dot pops in at 1.05 s,
/// then a soft orange halo breathes around it every 3.6 s, the current-month glow's
/// rhythm, only while it is live. With Reduce Motion it is all simply there and the halo
/// never runs.
///
/// With `fill`, the first subscription is in: the outline turns solid in its category
/// colour, the faces fill (sides 24% and 17%, top 40%), the slab settles 8pt and the dot
/// fades out.
///
/// With `isLooking` (the phone, while iCloud is first asked), it is a loader: the dashes march
/// round the faces (18 pt every 0.9 s), each face glows in the dot's colour in turn (opacity
/// 0 → 0.16 → 0 over 1.8 s; top, then left at +0.3 s, then right at +0.6 s), and the dot goes.
/// With Reduce Motion only the faces glow.
struct EmptySlabDrawing: View {
    struct Layout {
        /// The drawing area before scaling.
        let size: CGSize
        /// The floor's centre in that box.
        let center: CGPoint
        let scale: CGFloat
        /// Lines, dashes and the dot.
        var lineScale: CGFloat = 1

        /// Home: 240 × 200.
        static let home = Layout(size: CGSize(width: 240, height: 200), center: CGPoint(x: 120, y: 132), scale: 1)
        /// All: 220 × 150, the same drawing at 76%.
        static let list = Layout(size: CGSize(width: 220, height: 150), center: CGPoint(x: 110, y: 99), scale: 0.7631)
    }

    /// The colours that are each app's own.
    struct Paint {
        let grid: Color
        let floor: Color
        let outline: Color
        let dot: Color
        let dotEdge: Color
    }

    let layout: Layout
    let paint: Paint
    var fill: Color?
    var animated = true
    /// The halo breathes.
    let isLive: Bool
    let buildLog: HomeBuildLog
    /// It can be seen: the build waits for it.
    var isReady = true
    var isLooking = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var floorShown = false
    @State private var drawn: CGFloat = 0
    @State private var dotScale: CGFloat = 0
    @State private var settle: CGFloat = 0
    /// When the halo's first breath starts; `nil` while it never runs.
    @State private var haloSince: Date?
    /// When the loader started.
    @State private var lookSince = Date.now

    private var isFilled: Bool { fill != nil }

    // MARK: Geometry (canvas units around the floor's centre)

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: layout.center.x + x * layout.scale, y: layout.center.y + y * layout.scale)
    }

    private var floorCorners: [CGPoint] {
        [point(0, -77), point(133.4, 0), point(0, 77), point(-133.4, 0)]
    }

    private var leftFace: [CGPoint] { [point(-104.8, 0), point(0, 60.5), point(0, 22), point(-104.8, -38.5)] }
    private var rightFace: [CGPoint] { [point(104.8, 0), point(0, 60.5), point(0, 22), point(104.8, -38.5)] }
    private var topFace: [CGPoint] { [point(0, -99), point(104.8, -38.5), point(0, 22), point(-104.8, -38.5)] }
    private var dot: CGPoint { point(0, -32.4) }

    // MARK: Body

    var body: some View {
        ZStack(alignment: .topLeading) {
            floor
                .opacity(floorShown ? 1 : 0)

            slab
                .mask(alignment: .leading) {
                    Rectangle().frame(width: layout.size.width * drawn)
                }
                .offset(y: settle)

            halo
            dotView
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { if isReady { build() } }
        .onChange(of: isReady) { if isReady { build() } }
        .onChange(of: isFilled) { _, filled in
            guard filled, !reduceMotion else { return }
            // From 8pt up, settling into place.
            settle = -8
            withAnimation(Self.easeOutCubic(0.45)) { settle = 0 }
        }
        .onChange(of: isLooking) { _, looking in if looking { lookSince = .now } }
    }

    private var floor: some View {
        // The floor overhangs the box and a `Canvas` clips to its
        // frame, so it draws in a larger one, shifted back into place.
        let margin: CGFloat = 24
        return OboloCanvas { context, _ in
            context.translateBy(x: margin, y: margin)
            let c = floorCorners
            func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
                CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
            var grid = Path()
            for t in [0.25, 0.5, 0.75] as [CGFloat] {
                grid.move(to: lerp(c[0], c[1], t)); grid.addLine(to: lerp(c[3], c[2], t))
                grid.move(to: lerp(c[0], c[3], t)); grid.addLine(to: lerp(c[1], c[2], t))
            }
            context.stroke(grid, with: .color(paint.grid), lineWidth: layout.lineScale)

            var outline = Path()
            outline.addLines(c)
            outline.closeSubpath()
            context.stroke(
                outline,
                with: .color(paint.floor.opacity(0.5)),
                style: StrokeStyle(lineWidth: layout.lineScale, dash: [4 * layout.lineScale, 4 * layout.lineScale])
            )
        }
        .frame(width: layout.size.width + 2 * margin, height: layout.size.height + 2 * margin)
        .offset(x: -margin, y: -margin)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private var slab: some View {
        if isLooking {
            TimelineView(.animation) { context in
                slab(looking: max(0, context.date.timeIntervalSince(lookSince)))
            }
        } else {
            slab(looking: nil)
        }
    }

    /// `looking`: how long the loader has run.
    private func slab(looking: TimeInterval?) -> some View {
        let period = 9 * layout.lineScale
        // 18 pt every 0.9 s, kept within one period of the dashes.
        let march = looking.map { reduceMotion ? 0 : -(18 * layout.lineScale * $0 / 0.9).truncatingRemainder(dividingBy: period) } ?? 0
        let stroke = StrokeStyle(
            lineWidth: 1.2 * layout.lineScale, lineJoin: .round,
            dash: isFilled ? [] : [5 * layout.lineScale, 4 * layout.lineScale], dashPhase: march
        )
        // Left, right and top, glowing from +0.3, +0.6 and 0 s.
        let faces: [([CGPoint], Double, TimeInterval)] = [(leftFace, 0.24, 0.3), (rightFace, 0.17, 0.6), (topFace, 0.4, 0)]
        return ZStack(alignment: .topLeading) {
            ForEach(faces.indices, id: \.self) { index in
                let (points, opacity, delay) = faces[index]
                Polygon(points: points)
                    .fill((fill ?? .clear).opacity(isFilled ? opacity : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.5).delay(0.15), value: isFilled)
                if let looking {
                    Polygon(points: points).fill(paint.dot.opacity(Self.glow(looking - delay)))
                }
                Polygon(points: points)
                    .stroke(fill ?? paint.outline, style: stroke)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isFilled)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    /// A face's glow: 0 → 0.16 → 0 over 1.8 s, again and again.
    static func glow(_ elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return 0 }
        let phase = elapsed.truncatingRemainder(dividingBy: 1.8) / 1.8
        let rise = sin(Double.pi * phase)
        return 0.16 * rise * rise
    }

    private var dotView: some View {
        Circle()
            .fill(paint.dot)
            .overlay(Circle().stroke(paint.dotEdge, lineWidth: 2))
            .frame(width: 10 * layout.lineScale, height: 10 * layout.lineScale)
            .scaleEffect(dotScale)
            .position(dot)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
            .opacity(isFilled || isLooking ? 0 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFilled)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isLooking)
    }

    @ViewBuilder
    private var halo: some View {
        if let haloSince {
            let running = isLive && !isFilled && !isLooking
            TimelineView(.animation(paused: !running)) { context in
                Circle()
                    .fill(paint.dot)
                    .frame(width: 22 * layout.lineScale, height: 22 * layout.lineScale)
                    .blur(radius: 4)
                    .opacity(running ? 0.35 * HaloBreath.at( context.date.timeIntervalSince(haloSince)) : 0)
                    .position(dot)
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        }
    }

    // MARK: Build

    /// The design's motion: fast start, long soft landing (the Mac's `DSMotion`).
    private static func easeOutCubic(_ duration: Double) -> Animation {
        .timingCurve(0.22, 0.61, 0.36, 1, duration: duration)
    }

    private func build() {
        let plays = animated && !reduceMotion && !isFilled && buildLog.claim(.emptySlab)
        guard plays else {
            floorShown = true
            drawn = 1
            dotScale = 1
            if animated && !reduceMotion { haloSince = .now }
            return
        }
        withAnimation(.easeOut(duration: 0.4)) { floorShown = true }
        withAnimation(Self.easeOutCubic(0.8).delay(0.25)) { drawn = 1 }
        haloSince = .now.addingTimeInterval(1.6)
        Task { @MainActor in
            // 0 → 1.15 → 1 in 0.3 s, from 1.05 s.
            try? await Task.sleep(for: .milliseconds(1050))
            withAnimation(.easeOut(duration: 0.21)) { dotScale = 1.15 }
            try? await Task.sleep(for: .milliseconds(210))
            withAnimation(.easeOut(duration: 0.09)) { dotScale = 1 }
        }
    }

    private struct Polygon: Shape {
        let points: [CGPoint]

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            return path
        }
    }
}

/// The breath of a halo, every 3.6 s.
enum HaloBreath {
    private static let cycle: TimeInterval = 3.6

    /// 0…1 over one cycle: in until 25%, out until 55%, then nothing.
    static func at(_ elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return 0 }
        let phase = elapsed.truncatingRemainder(dividingBy: cycle) / cycle
        func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        switch phase {
        case ..<0.25: return smooth(phase / 0.25)
        case ..<0.55: return 1 - smooth((phase - 0.25) / 0.30)
        default: return 0
        }
    }
}
