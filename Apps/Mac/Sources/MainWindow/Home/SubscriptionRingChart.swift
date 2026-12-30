import SwiftUI
import OboloCore

/// Subscriptions view: the ring beside the subscription legend.
///
/// The outer ring is every counted subscription by its monthly cost, grouped by
/// category; the thin inner ring is those categories. Hovering either ring or a row previews
/// the subscription or category in the centre. Clicking either ring toggles its pin.
/// Activating a legend row opens that subscription's detail.
///
/// Both rings sweep in clockwise from twelve o'clock once per window.
struct SubscriptionRingChart: View {
    let model: AppModel
    let ledger: Ledger

    @State private var pinned: SubscriptionRing.Pick?
    @State private var hovered: SubscriptionRing.Pick?
    /// Set when the pointer is on a ring segment, so the list can bring that row into view
    /// (and does not scroll under a pointer that is on the list itself).
    @State private var ringHovered: Subscription.ID?

    /// What the ring, the centre and the list show.
    private var picked: SubscriptionRing.Pick? { hovered ?? pinned }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var currency: String { model.document.settings.baseCurrency }

    struct Item: Identifiable {
        let id: Subscription.ID
        let name: String
        let categoryID: OboloCore.Category.ID
        let color: Color
        let monthly: Decimal
        let share: Double
    }

    var body: some View {
        let breakdown = ledger.homeBreakdown
        let items = breakdown.railItems.map {
            Item(id: $0.id, name: $0.name, categoryID: $0.category.id, color: DS.category($0.category.tint),
                 monthly: $0.monthly, share: $0.share)
        }
        if items.isEmpty {
            HomeEmptyState(text: "Add a subscription to see what each one costs.")
        } else {
            HStack(spacing: 32) {
                ZStack {
                    SubscriptionRing(
                        items: items,
                        picked: picked,
                        onHover: { pick in
                            if pick != hovered { Haptics.tick() }
                            hovered = pick
                            ringHovered = pick.subscriptionID
                        },
                        onPick: { pinned = pinned == $0 ? nil : $0 }
                    )
                    centre(breakdown)
                        .allowsHitTesting(false)
                }
                .frame(width: SubscriptionRing.size, height: SubscriptionRing.size)

                list(items)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            // Segments and rows only ever set the preview; it clears when the pointer
            // leaves the ring and the list together.
            .onHover { inside in
                if !inside {
                    hovered = nil
                    ringHovered = nil
                }
            }
            .onChange(of: model.isShowingSubscriptionDetail) { _, isShowing in
                if isShowing {
                    hovered = nil
                    ringHovered = nil
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: picked)
        }
    }

    /// The centre drops the cents from this amount up, in the currency's own units.
    static let wholeUnitsFrom: Decimal = 10_000

    @ViewBuilder
    private func centre(_ breakdown: HomeBreakdown) -> some View {
        if case .category(let id) = picked, let slice = breakdown.slices.first(where: { $0.id == id }) {
            let count = slice.items.count
            readout(slice.category.name, monthly: slice.monthly, share: slice.share,
                    count: count, tint: DS.category(slice.category.tint))
        } else if let id = picked?.subscriptionID, let item = breakdown.items.first(where: { $0.id == id }) {
            readout(item.name, monthly: item.monthly, share: item.share)
        } else {
            VStack(spacing: 1) {
                Text("Active")
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                Text("\(ledger.activeCount)")
                    .font(DSFonts.font(DSFonts.sansRegular, size: 32))
                    .tracking(-0.68)
                    .monospacedDigit()
                    .foregroundStyle(DS.Palette.ink)
                Text("Subscriptions")
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
            }
        }
    }

    private func readout(_ name: String, monthly: Decimal, share: Double, count: Int? = nil, tint: Color? = nil) -> some View {
        let note = count.map { " · \($0) \($0 == 1 ? "sub" : "subs")" } ?? " of total"
        let spoken = count.map { ", \($0) \($0 == 1 ? "subscription" : "subscriptions")" } ?? ""
        return VStack(spacing: 2) {
            Text(name)
                .dsStyle(.bodySmall)
                .foregroundStyle(tint.map { scheme == .dark ? $0 : DS.Palette.ink } ?? DS.Palette.inkMuted)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: 94)
            Text(MoneyFormatting.amount(monthly, currency: currency, wholeUnits: monthly >= Self.wholeUnitsFrom))
                .font(DSFonts.font(DSFonts.monoRegular, size: 22))
                .foregroundStyle(DS.Palette.ink)
                .minimumScaleFactor(15.0 / 22.0)
            Text("\(SharePercent.text(share))\(note)")
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: 94)
                .accessibilityLabel("\(SharePercent.text(share, spoken: true)) of total\(spoken)")
        }
        .lineLimit(1)
        .frame(maxWidth: 106)
    }

    /// Every counted subscription, biggest first. The heading stays put and the rows
    /// scroll in the ring's height; a pick made in the ring scrolls its row into view.
    private func list(_ items: [Item]) -> some View {
        let sorted = items.sorted {
            $0.monthly != $1.monthly ? $0.monthly > $1.monthly
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        return VStack(alignment: .leading, spacing: 0) {
            Text("Subscriptions · / month")
                .dsLabel()
                .padding(.leading, 8)
                .padding(.bottom, 6)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(sorted) { item in
                            row(item).id(item.id)
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .dsScrollFade()
                .onChange(of: ringHovered ?? pinned?.subscriptionID) { _, id in
                    guard !model.isShowingSubscriptionDetail, let id else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                        proxy.scrollTo(id)
                    }
                }
            }
            .frame(maxHeight: SubscriptionRing.size - 22)
        }
    }

    private func row(_ item: Item) -> some View {
        let isOn = picked == .item(item.id) || picked == .category(item.categoryID)
        return Button { model.openHomeSubscriptionDetail(item.id) } label: {
            HStack(spacing: 10) {
                CategoryMarker(color: item.color)
                Text(item.name)
                    .dsStyle(.body)
                    .foregroundStyle(DS.Palette.ink)
                    .lineLimit(1)
                    .frame(minWidth: FittingAmount.nameMinimumWidth, maxWidth: .infinity, alignment: .leading)
                // The amount is never cut: the name gives way to it, down to its minimum,
                // and then the amount drops its decimals.
                FittingAmount(value: item.monthly, currency: currency)
                    .dsStyle(.data)
                    .foregroundStyle(isOn ? DS.Palette.ink : DS.Palette.inkMuted)
                    .layoutPriority(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous)
                    .fill(isOn ? DS.Palette.bg300 : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dsFocusRing(RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
        .accessibilityIdentifier("home.subscription.\(item.id.uuidString)")
        .onHover { inside in
            if inside {
                // A tick for a row too, as Category's rows do, only on a change.
                if hovered != .item(item.id) { Haptics.tick() }
                hovered = .item(item.id)
                ringHovered = nil
            }
        }
        .accessibilityAddTraits(pinned == .item(item.id) ? .isSelected : [])
    }
}

// MARK: - Ring

struct SubscriptionRing: View {
    enum Pick: Equatable {
        case item(Subscription.ID)
        case category(OboloCore.Category.ID)

        var subscriptionID: Subscription.ID? {
            if case .item(let id) = self { return id }
            return nil
        }
    }

    typealias Item = SubscriptionRingChart.Item
    let items: [Item]
    let picked: Pick?
    let onHover: (Pick) -> Void
    let onPick: (Pick) -> Void

    /// Fit the phone's perimeter to the existing Mac panel. Leave space for the origin tick.
    nonisolated static let size: CGFloat = 216
    nonisolated private static let scale = size / (2 * RingGeometry.pickedOuter)
    @State private var swept = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeBuildLog) private var buildLog
    @Environment(\.colorScheme) private var scheme

    private var isSwept: Bool { swept || buildLog.hasPlayed(.subscriptions) }

    /// Drawing and pointer events use the same angles, including the minimum arc for tiny amounts.
    struct Layout {
        struct Segment: Identifiable {
            let item: Item
            let run: RingGeometry.Run
            var id: Subscription.ID { item.id }
        }

        let segments: [Segment]
        let categories: [Segment]

        init(_ items: [Item]) {
            // Identify a contiguous group by its first item's index.
            var first = 0
            let indices = items.indices.map { index in
                if items[first].categoryID != items[index].categoryID { first = index }
                return first
            }
            let runs = RingGeometry.layout(amounts: items.map { NSDecimalNumber(decimal: $0.monthly).doubleValue },
                                           categories: indices)
            segments = zip(items, runs.items).map { Segment(item: $0, run: $1) }
            categories = runs.arcs.map { Segment(item: items[$0.category], run: $0) }
        }

        func hit(_ point: CGPoint) -> Pick? {
            let dx = point.x - size / 2, dy = point.y - size / 2
            let radius = hypot(dx, dy) / scale
            var degrees = atan2(dx, -dy) * 180 / .pi
            if degrees < 0 { degrees += 360 }
            func contains(_ segment: Segment) -> Bool {
                segment.run.start <= degrees && degrees <= segment.run.end
            }
            if (RingGeometry.inner...RingGeometry.pickedOuter).contains(radius) {
                return segments.first(where: contains).map { .item($0.id) }
            }
            // Widen the thin band slightly for the pointer, keeping a gap to the outer ring.
            if ((RingGeometry.categoryInner - 4)...(RingGeometry.categoryOuter + 4)).contains(radius) {
                return categories.first(where: contains).map { .category($0.item.categoryID) }
            }
            return nil
        }
    }

    var body: some View {
        let layout = Layout(items)
        let paint = RingBlueprint(isLight: scheme == .light)
        let category = items.first { picked == .item($0.id) || picked == .category($0.categoryID) }?.categoryID
        ZStack {
            guides(paint)
            ZStack {
                ForEach(layout.categories, id: \.item.categoryID) { arc in
                    let active = picked == .category(arc.item.categoryID)
                    let swell = active ? RingGeometry.arcSwell : 0
                    sector(arc, inner: RingGeometry.categoryInner - swell, outer: RingGeometry.categoryOuter + swell,
                           ink: paint.category(lit: category == nil || category == arc.item.categoryID))
                }
                ForEach(layout.segments) { segment in
                    let selected = picked == .item(segment.id)
                    let lit = selected || picked == .category(segment.item.categoryID)
                    sector(segment, inner: RingGeometry.inner, outer: selected ? RingGeometry.pickedOuter : RingGeometry.outer,
                           ink: paint.segment(lit: lit, dimming: category != nil))
                }
            }
            .mask {
                Circle()
                    .trim(from: 0, to: isSwept ? 1 : 0)
                    .stroke(Color.black, lineWidth: 124)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 116, height: 116)
                    .animation(reduceMotion ? nil : DSMotion.easeOutCubic(1.2), value: isSwept)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let point) = phase, let pick = layout.hit(point) { onHover(pick) }
        }
        .gesture(SpatialTapGesture().onEnded { value in
            if let pick = layout.hit(value.location) { onPick(pick) }
        })
        .onAppear { if buildLog.claim(.subscriptions) { swept = true } }
        .animation(reduceMotion ? nil : DSMotion.easeOutCubic(0.6), value: items.map(\.share))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Average monthly spend by subscription, grouped by category")
    }

    private func guides(_ paint: RingBlueprint) -> some View {
        OboloCanvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: Self.scale, y: Self.scale)
            func project(_ radius: CGFloat, _ degrees: Double) -> CGPoint {
                let angle = degrees * .pi / 180
                return CGPoint(x: radius * sin(angle), y: -radius * cos(angle))
            }
            paint.grid(in: &context, floor: Color(dark: 0x303033, light: 0xD5D5DB),
                       edge: DS.Palette.lineStrong, project: project)
            RingBlueprint.origin(in: &context, accent: DS.Palette.accent, project: project)
        }
        .frame(width: Self.size + 10, height: Self.size + 10)
        .allowsHitTesting(false)
    }

    private func sector(_ segment: Layout.Segment, inner: CGFloat, outer: CGFloat, ink: RingBlueprint.Ink) -> some View {
        let color = segment.item.color
        let shape = AnnularSector(start: .degrees(segment.run.start), end: .degrees(segment.run.end),
                                  innerRadius: inner * Self.scale, outerRadius: outer * Self.scale)
        return shape
            .fill(color.opacity(ink.fill))
            .stroke(color.opacity(ink.edge), style: StrokeStyle(lineWidth: ink.width * Self.scale, lineJoin: .round))
            .background(shape.fill(DS.Palette.bg200.opacity(ink.backing)))
            .allowsHitTesting(false)
    }
}

/// A ring segment, angles measured clockwise from twelve o'clock.
struct AnnularSector: Shape {
    var start: Angle
    var end: Angle
    var innerRadius: CGFloat
    var outerRadius: CGFloat

    /// Both radii animate so the inner band can expand in both directions.
    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(start.degrees, end.degrees), AnimatablePair(innerRadius, outerRadius)) }
        set {
            start = .degrees(newValue.first.first)
            end = .degrees(newValue.first.second)
            innerRadius = newValue.second.first
            outerRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let from = start - .degrees(90), to = end - .degrees(90)
        var path = Path()
        path.addArc(center: centre, radius: outerRadius, startAngle: from, endAngle: to, clockwise: false)
        path.addArc(center: centre, radius: innerRadius, startAngle: to, endAngle: from, clockwise: true)
        path.closeSubpath()
        return path
    }
}
