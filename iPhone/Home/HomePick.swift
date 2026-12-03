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
