import SwiftUI
import OboloCore

// The detail's payment history uses one of three drawings: year trays
// (a 4 × 3 tray of months per year) for a recent monthly plan, a
// year strip (a cell per year) for a plan billed once a year or less often, and coin
// columns (a stack of plates per year) for everything else. Every tray stands on
// Home's floor: a dashed `lineStrong` outline.

// `DetailChartKind` and `DetailHistory`, the rule and the data, live in OboloCore.

// The drawing itself, `IsoScene`, is in `Shared`; here are the Mac's colours for it, and the
// view with its pointer.

// MARK: - Colours

extension IsoScene {
    // The chart colours adapt to the theme. The next payment uses the same orange in both.
    private static func color(_ hex: UInt32) -> Color { Color(hex: hex) }
    private static let paidTop = Color(dark: 0x5C5C61, light: 0xE2E2E7)
    private static let paidLeft = Color(dark: 0x2C2C2F, light: 0xB3B3BA)
    private static let paidRight = Color(dark: 0x3E3E42, light: 0xC9C9CF)
    private static let paidEdge = Color(dark: 0x808086, light: 0xA6A6AE)
    /// The legend's Paid square: a paid block's top.
    static let paidSwatch = paidTop
    private static let nextTop = color(0xF2703A), nextLeft = color(0x8F4322), nextRight = color(0xB8552C), nextEdge = color(0xFFA47C)
    /// Still to come this year: diagonal stripes in a solid outline.
    static let stripe = Color(dark: 0x77777D, light: 0xA6A6AE)
    static let toComeEdge = Color(dark: 0x3A3A3E, light: 0xD4D4DA)
    private static let floorTile = Color(dark: 0x232325, light: 0xEEEEF1)
    private static let frameEdge = Color(dark: 0x2F2F31, light: 0xD4D4DA)
    private static let labelInk = Color(dark: 0x6B6B70, light: 0x6B6B73)

    /// Under the pointer a paid block turns light in dark, and dark ink in light.
    static let hoverTop = Color(dark: 0xF2F2F0, light: 0x46464C)
    static let hoverRight = Color(dark: 0xCFCFCC, light: 0x2B2B30)
    static let hoverLeft = Color(dark: 0xA9A9A6, light: 0x0F0F11)
    static let hoverEdge = Color(dark: 0xFFFFFF, light: 0x141416)

    /// How a payment block is drawn, plain or under the pointer. Under the pointer a
    /// paid block turns light (dark ink in the light theme) but stays shaded; the next one stops breathing, solid at
    /// full opacity with a stronger edge; one still to come has its stripes and outline
    /// in `ink`. The change is instant, as every hover in the app. `nil` for the floor
    /// and the current-year frame, which are not payments.
    static func look(for style: Style, isHovered: Bool, nextOpacity: Double = 1) -> Look? {
        switch style {
        case .paid:
            return isHovered
                ? Look(top: hoverTop, left: hoverLeft, right: hoverRight, edge: hoverEdge, edgeWidth: 0.6)
                : Look(top: paidTop, left: paidLeft, right: paidRight, edge: paidEdge, edgeWidth: 0.6)
        case .next:
            return Look(
                top: nextTop, left: nextLeft, right: nextRight, edge: nextEdge,
                edgeWidth: isHovered ? 0.8 : 0.6,
                opacity: isHovered ? 1 : nextOpacity
            )
        case .toCome:
            let ink = isHovered ? DS.Palette.ink : stripe
            return Look(top: ink, left: ink, right: ink, edge: isHovered ? DS.Palette.ink : toComeEdge, edgeWidth: 0.8)
        case .floor, .frame:
            return nil
        }
    }

    /// The Mac's colours and type.
    static let paint = Paint(
        outline: DS.Palette.lineStrong,
        divider: DS.Palette.line,
        floorTile: floorTile,
        frameEdge: frameEdge,
        label: labelInk,
        labelFont: DSFonts.font(DSFonts.monoRegular, size: 9),
        look: { look(for: $0, isHovered: $1, nextOpacity: $2) }
    )

    /// Draws the scene in the Mac's colours.
    func draw(
        _ context: inout GraphicsContext,
        fit: Fit,
        nextOpacity: Double,
        elapsed: Double = .infinity,
        hovered: Date? = nil
    ) {
        draw(&context, fit: fit, paint: Self.paint, nextOpacity: nextOpacity, elapsed: elapsed, hovered: hovered)
    }
}

// MARK: - The view

/// Draws a scene, fitted to its space; the next payment breathes, hover reports the box
/// under the pointer.
///
/// The first time a window shows a detail chart, the blocks drop into place.
/// Floors and labels fade in, each block falls 22pt as it fades in, and the
/// next payment lands last, then starts to breathe. With Reduce Motion there is no
/// motion at all.
struct IsoHistoryCanvas: View {
    let scene: IsoScene
    @Binding var hovered: Date?
    let accessibilityText: String

    /// When the build started; `nil` when there is none to play.
    @State private var buildStart: Date?
    /// True while the build is running, so the clock runs only that long.
    @State private var isBuilding = false
    @State private var breathingSince = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.homeBuildLog) private var buildLog

    var body: some View {
        // The one loop: only while the window is key, and never with Reduce Motion.
        let breathes = scene.hasNext && !reduceMotion && activeState == .key
        GeometryReader { proxy in
            let fit = scene.fit(in: proxy.size)
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !(isBuilding || breathes))) { context in
                let elapsed = buildStart.map { context.date.timeIntervalSince($0) } ?? .infinity
                // The breath starts once the next payment has landed; before that it is 1.
                let opacity = breathes ? IsoScene.breath(at: max(0, context.date.timeIntervalSince(breathingSince))) : 1
                OboloCanvas { graphics, _ in
                    scene.draw(&graphics, fit: fit, nextOpacity: opacity, elapsed: elapsed, hovered: hovered)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    // Gaps between boxes keep the last one, so the readout doesn't flicker.
                    if let id = scene.hit(location, fit: fit), id != hovered { hovered = id }
                case .ended:
                    hovered = nil
                }
            }
        }
        .onAppear(perform: startBuild)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// Plays the build once per window, then hands the clock to the breathing.
    private func startBuild() {
        let now = Date()
        // Claimed with Reduce Motion too, so the build never plays later in this window.
        guard buildLog.claim(.detailChart), !reduceMotion else {
            buildStart = nil
            breathingSince = now
            return
        }
        buildStart = now
        breathingSince = now.addingTimeInterval(scene.nextLandsAt)
        isBuilding = true
        let duration = scene.buildDuration
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            isBuilding = false
        }
    }
}
