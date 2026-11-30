import OboloCore
import SwiftUI

extension IsoScene {
    /// The Mac's dark colours on the phone.
    static let phonePaint: Paint = {
        let outline = PhoneDS.Palette.lineStrong, divider = PhoneDS.Palette.line, ink = PhoneDS.Palette.ink
        let stripe = Color(hex: 0x77777D), toComeEdge = Color(hex: 0x3A3A3E)
        return Paint(
            outline: outline, divider: divider,
            floorTile: Color(hex: 0x232325), frameEdge: Color(hex: 0x2F2F31), label: Color(hex: 0x6B6B70),
            labelFont: PhoneDS.font(.mono, 9),
            look: { style, isLit, nextOpacity in
                switch style {
                case .paid:
                    isLit
                        ? Look(top: Color(hex: 0xF2F2F0), left: Color(hex: 0xA9A9A6), right: Color(hex: 0xCFCFCC), edge: .white, edgeWidth: 0.6)
                        : Look(top: Color(hex: 0x5C5C61), left: Color(hex: 0x2C2C2F), right: Color(hex: 0x3E3E42), edge: Color(hex: 0x808086), edgeWidth: 0.6)
                case .next:
                    Look(
                        top: Color(hex: 0xF2703A), left: Color(hex: 0x8F4322), right: Color(hex: 0xB8552C), edge: Color(hex: 0xFFA47C),
                        edgeWidth: isLit ? 0.8 : 0.6, opacity: isLit ? 1 : nextOpacity
                    )
                case .toCome:
                    Look(
                        top: isLit ? ink : stripe, left: isLit ? ink : stripe, right: isLit ? ink : stripe,
                        edge: isLit ? ink : toComeEdge, edgeWidth: 0.8
                    )
                case .floor, .frame:
                    nil
                }
            }
        )
    }()

    /// The payment under a finger: the block it is on, or else one right beside it.
    func touch(_ point: CGPoint, fit: Fit) -> Date? {
        for radius in [0, 5, 10] as [CGFloat] {
            for step in 0..<(radius == 0 ? 1 : 8) {
                let angle = CGFloat(step) * .pi / 4
                if let id = hit(CGPoint(x: point.x + radius * cos(angle), y: point.y + radius * sin(angle)), fit: fit) { return id }
            }
        }
        return nil
    }
}

/// The payment history. Its blocks drop in once; the next payment breathes; a tap lights
/// a payment.
struct DetailHistoryChart: View {
    let scene: IsoScene
    let items: [DetailHistory.Item]
    @Binding var picked: Date?
    let label: String
    /// What is said of the picked payment.
    let text: (DetailHistory.Item) -> String

    @State private var start: Date?
    @State private var isBuilding = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// The sheet is up before its blocks start to drop.
    private static let wait = 0.3

    var body: some View {
        let breathes = scene.hasNext && !reduceMotion && scenePhase == .active
        GeometryReader { proxy in
            let fit = scene.fit(in: proxy.size)
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !(isBuilding || breathes))) { context in
                let elapsed = reduceMotion ? .infinity : start.map { context.date.timeIntervalSince($0) } ?? 0
                let opacity = breathes && elapsed > scene.nextLandsAt ? IsoScene.breath(at: elapsed - scene.nextLandsAt) : 1
                Canvas { graphics, _ in
                    scene.draw(&graphics, fit: fit, paint: IsoScene.phonePaint, nextOpacity: opacity, elapsed: elapsed, hovered: picked)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                let hit = scene.touch(point, fit: fit)
                pick(hit == picked ? nil : hit)
            }
        }
        .onAppear {
            guard start == nil else { return }
            start = Date().addingTimeInterval(Self.wait)
            Task {
                try? await Task.sleep(for: .seconds(Self.wait + scene.buildDuration))
                isBuilding = false
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(items.first { $0.id == picked }.map(text) ?? "")
        .accessibilityHint("Swipe up or down to step through payments.")
        .accessibilityAdjustableAction { direction in
            guard !items.isEmpty else { return }
            let now = items.firstIndex { $0.id == picked }
            let next = direction == .increment ? (now ?? -1) + 1 : (now ?? items.count) - 1
            pick(items[min(items.count - 1, max(0, next))].id)
        }
        .accessibilityIdentifier("detail-history")
    }

    private func pick(_ id: Date?) {
        guard id != picked else { return }
        if id != nil { UISelectionFeedbackGenerator().selectionChanged() }
        picked = id
    }
}

/// ■ PAID ■ NEXT, and the stripes of what is to come where there is any.
struct DetailLegend: View {
    let hasNext: Bool
    let hasToCome: Bool

    var body: some View {
        HStack(spacing: 6) {
            square(Color(hex: 0x5C5C61))
            Text("Paid")
            if hasNext {
                square(PhoneDS.Palette.accent).padding(.leading, 4)
                Text("Next")
            }
            if hasToCome {
                Canvas { context, size in
                    let frame = CGRect(origin: .zero, size: size)
                    var stripes = context
                    stripes.clip(to: RoundedRectangle(cornerRadius: 2).path(in: frame))
                    stripes.stroke(IsoScene.stripes(in: frame, pitch: 3, rising: false), with: .color(Color(hex: 0x77777D)), lineWidth: 1)
                    context.stroke(RoundedRectangle(cornerRadius: 2).path(in: frame.insetBy(dx: 0.5, dy: 0.5)), with: .color(Color(hex: 0x3A3A3E)), lineWidth: 1)
                }
                .frame(width: 8, height: 8)
                .padding(.leading, 4)
                Text("To come")
            }
        }
        .phoneLabel(size: 11, color: PhoneDS.Palette.inkDisabled)
        .accessibilityHidden(true)
    }

    private func square(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
    }
}
