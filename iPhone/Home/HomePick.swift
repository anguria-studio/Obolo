import OboloCore

/// Home keeps the selected item by identity. Each chart resolves it against what it draws.
enum HomePick: Equatable {
    enum Piece: Equatable {
        case subscription(Subscription.ID)
        case remaining

        init?(_ index: Int, in slice: HomeBreakdown.Slice) {
            guard let piece = slice.pieces[at: index], let item = slice.items[at: index] else { return nil }
            self = piece.name == nil ? .remaining : .subscription(item.id)
        }

        func index(in slice: HomeBreakdown.Slice) -> Int? {
            let pieces = slice.pieces
            switch self {
            case .subscription(let id):
                guard let index = slice.items.firstIndex(where: { $0.id == id }), pieces[at: index]?.name != nil
                else { return nil }
                return index
            case .remaining:
                return pieces.firstIndex { $0.name == nil }
            }
        }
    }

    case none
    case subscription(Subscription.ID)
    case arc(Category.ID)
    case category(Category.ID, piece: Piece?)
    case month(SharedMonth)

    func tick(in items: [HomeBreakdown.Item]) -> Int? {
        guard case .subscription(let id) = self else { return nil }
        return items.firstIndex { $0.id == id }
    }

    func arc(in breakdown: HomeBreakdown) -> Int? {
        guard case .arc(let id) = self else { return nil }
        return breakdown.slices.firstIndex { $0.id == id }
    }

    func category(in breakdown: HomeBreakdown) -> (slab: Int, piece: Int?)? {
        guard case .category(let id, let piece) = self,
              let slab = breakdown.slices.firstIndex(where: { $0.id == id })
        else { return nil }
        return (slab, piece?.index(in: breakdown.slices[slab]))
    }

    /// Drop a pick that has gone. A piece that goes leaves its category picked.
    func retained(in breakdown: HomeBreakdown) -> HomePick {
        switch self {
        case .none, .month:
            return self
        case .subscription(let id):
            return breakdown.slices.contains { $0.items.contains { $0.id == id } } ? self : .none
        case .arc:
            return arc(in: breakdown) == nil ? .none : self
        case .category(let id, let piece):
            guard let place = category(in: breakdown) else { return .none }
            return place.piece == nil && piece != nil ? .category(id, piece: nil) : self
        }
    }
}

extension Array {
    /// The element at `index`, if there is one: for places kept from an earlier array.
    subscript(at index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The year Months shows. A lit month shows its own year; otherwise a year the buttons
/// chose, or else the shared month's. Clearing a pick keeps the year; only leaving Home
/// (or another chart's month) lets it follow the shared month again.
struct MonthsShownYear: Equatable {
    /// The year held with nothing lit; `nil` follows the shared month.
    private(set) var held: Int?

    func year(pick: HomePick, shared: Int) -> Int {
        if case .month(let month) = pick { return month.year }
        return held ?? shared
    }

    /// Whether a year button may step from `year`: back to the first year with payments,
    /// forward to the last the chart reaches (next year's forecast).
    static func canStep(_ step: Int, from year: Int, years: ClosedRange<Int>) -> Bool {
        step < 0 ? year > years.lowerBound : year < years.upperBound
    }

    /// A year button: the next or previous year, at rest. `nil` where there is none.
    mutating func step(_ step: Int, from year: Int, years: ClosedRange<Int>) -> Int? {
        guard Self.canStep(step, from: year, years: years) else { return nil }
        held = year + step
        return year + step
    }

    /// A month lit on Months: its year stays once the pick is cleared.
    mutating func lit(_ month: SharedMonth) { held = month.year }

    mutating func follow() { held = nil }
}

/// Home's month: the one the dropdown and card show, and the year Months shows.
/// The month changes only when the user changes it: in the dropdown, or by tapping or
/// scrubbing a column. Clearing a pick, the year buttons, other charts and leaving
/// Months or Home all keep it; a relaunch starts again from today.
struct HomeMonths: Equatable {
    /// The dropdown and card's month; `nil` follows today.
    private(set) var picked: SharedMonth?
    private(set) var shownYear = MonthsShownYear()

    func month(current: SharedMonth) -> SharedMonth { picked ?? current }

    /// A lit current month follows the clock across a month or year boundary.
    func displayedPick(_ pick: HomePick, current: SharedMonth) -> HomePick {
        if case .month = pick { return .month(month(current: current)) }
        return pick
    }

    /// The plot, readout and year buttons use the same resolved month.
    func year(pick: HomePick, current: SharedMonth) -> Int {
        shownYear.year(pick: displayedPick(pick, current: current), shared: month(current: current).year)
    }

    /// The dropdown chose `month` (or "This month"). On Months its column lights, so
    /// Months shows its year; elsewhere Months will follow it.
    mutating func choose(_ month: SharedMonth, current: SharedMonth, onMonths: Bool) {
        picked = month == current ? nil : month
        if onMonths, let picked { shownYear.lit(picked) } else { shownYear.follow() }
    }

    /// A column tapped or scrubbed on Months.
    mutating func light(_ month: SharedMonth, current: SharedMonth) {
        choose(month, current: current, onMonths: true)
    }

    /// A year button: that year at rest. The dropdown's month stays.
    mutating func stepYear(_ step: Int, from year: Int, years: ClosedRange<Int>) -> Int? {
        shownYear.step(step, from: year, years: years)
    }

    /// Off Home and back: Months shows the dropdown month's year again.
    mutating func leaveHome() { shownYear.follow() }
}
