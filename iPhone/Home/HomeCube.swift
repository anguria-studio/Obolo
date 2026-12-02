import OboloCore
import SwiftUI

/// Category: the cube of categories, and what is picked on it.
extension HomeScreen {
    func categoryChart(_ figures: HomeFigures) -> some View {
        ZStack {
            if figures.breakdown.slices.isEmpty {
                emptyChart("Add a subscription to see where the money goes.", figures: figures)
            } else {
                let slabs = memo.slabs(figures.breakdown)
                let count = slabs.count
                BuildStage(chart: .category, total: HomeBuild.categoryTotal(slabs: count), isOnScreen: isSeen, settles: settles) { build in
                    CubeChart(
                        slabs: slabs,
                        hot: cube.slab,
                        piece: cube.piece,
                        reduceMotion: reduceMotion,
                        build: build,
                        onSelect: { slab, piece in selectCategory(slab, piece: piece, figures: figures) },
                        onMiss: dismissSelection
                    )
                    .equatable()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(cubeSummary(figures))
                    rulerLayer(figures, fade: (0..<count).map {
                        // Each slab's ticks come in with it.
                        build.progress(delay: HomeBuild.slabDelay($0), duration: HomeBuild.slabDuration)
                    })
                }
            }
        }
    }

    /// A tap, or a VoiceOver step: the category, or with `piece` one piece of the open one,
    /// which a second tap on it gives back to the category.
    func selectCategory(_ slab: Int, piece: Int?, figures: HomeFigures) {
        guard figures.breakdown.slices.indices.contains(slab) else { return }
        settles += 1
        var next = picking(slab, in: cube, figures: figures)
        next.finger = nil
        next.overshooting = false
        next.piece = nil
        if let piece, cube.slab == slab {
            haptics.tick()
            next.piece = cube.piece == piece ? nil : piece
        }
        cube = next
    }

    /// `pick` with category `slab` picked, playing the haptic a new one calls for: medium,
    /// by its share once one was picked before.
    func picking(_ slab: Int, in pick: CubePick, figures: HomeFigures) -> CubePick {
        guard slab != pick.slab else { return pick }
        if pick.slab == nil { haptics.lock() } else { haptics.cross(share: figures.breakdown.slices[at: slab]?.share ?? 0.5) }
        var next = pick
        next.movingUp = pick.slab.map { slab > $0 } ?? false
        next.slab = slab
        return next
    }

    /// "Utilities, 15,98 euros a month, 9% of total, 2 subscriptions", and the lit piece.
    func categorySpoken(_ figures: HomeFigures) -> String? {
        guard let slab = cube.slab, figures.breakdown.slices.indices.contains(slab) else { return nil }
        let slice = figures.breakdown.slices[slab], pieces = slice.pieces
        func words(_ amount: Decimal) -> String { HomeText.spokenAmount(amount, currency: figures.currency, locale: locale) }
        var text = "\(slice.category.name), \(words(slice.monthly)) a month, "
            + "\(SharePercent.text(slice.share, spoken: true, locale: locale)) of total, "
            + (slice.items.count == 1 ? slice.items[0].name : "\(slice.items.count) subscriptions")
        if slice.items.count > 1, let piece = cube.piece, pieces.indices.contains(piece) {
            text += ". \(pieces[piece].name ?? "\(pieces[piece].count) others"), \(words(pieces[piece].amount))"
        }
        return text
    }

    func cubeSummary(_ figures: HomeFigures) -> String {
        let parts = figures.breakdown.slices.map { "\($0.category.name) \(SharePercent.text($0.share, spoken: true, locale: locale))" }
        return "Monthly average by category: " + parts.joined(separator: ", ")
    }
}
