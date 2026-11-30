import OboloCore

/// What is picked on Subs and on Category, as places in Home's breakdown. A pick outlives
/// changes to the library, and places do not: they are followed from one breakdown to the
/// next by the subscription or the category they stood for.
struct HomePlaces: Equatable {
    /// On Subs: a subscription, in rail order, or a category's arc.
    var tick: Int?
    var arc: Int?
    /// On Category: a category, from the bottom, and its lit piece.
    var slab: Int?
    var piece: Int?

    /// Where the same subscriptions and categories are in `new`; `nil` for one that is gone
    /// or no longer counted. A lit piece that is gone leaves its category picked.
    func followed(from old: HomeBreakdown, to new: HomeBreakdown) -> HomePlaces {
        func category(_ place: Int?) -> Int? {
            guard let place, old.slices.indices.contains(place) else { return nil }
            return new.slices.firstIndex { $0.id == old.slices[place].id }
        }
        var next = HomePlaces(arc: category(arc), slab: category(slab))
        let before = old.railItems
        if let tick, before.indices.contains(tick) {
            next.tick = new.railItems.firstIndex { $0.id == before[tick].id }
        }
        if let slab, let piece, let place = next.slab {
            next.piece = Self.followed(piece: piece, from: old.slices[slab], to: new.slices[place])
        }
        return next
    }

    /// A piece is a subscription, or the rest of them where there are too many to draw.
    private static func followed(piece: Int, from old: HomeBreakdown.Slice, to new: HomeBreakdown.Slice) -> Int? {
        let before = old.pieces, after = new.pieces
        guard before.indices.contains(piece) else { return nil }
        if before[piece].name == nil { return after.firstIndex { $0.name == nil } }
        guard let place = new.items.firstIndex(where: { $0.id == old.items[piece].id }),
              after.indices.contains(place), after[place].name != nil
        else { return nil }
        return place
    }
}

extension Array {
    /// The element at `index`, if there is one: for places kept from an earlier array.
    subscript(at index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
