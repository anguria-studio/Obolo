import OboloCore
import SwiftUI

/// Caches Home's figures between the many redraws a scrub makes: they only change
/// with the library, calendar, day or picked month.
@MainActor
final class HomeMemo {
    private struct LedgerKey: Equatable {
        let document: StoreDocument
        let today: Date
        let calendar: Calendar.Identifier
        let timeZone: String

        init(_ ledger: Ledger) {
            document = ledger.document
            today = ledger.today
            calendar = ledger.calendar.identifier
            timeZone = ledger.calendar.timeZone.identifier
        }
    }

    private var figuresKey: (LedgerKey, Date?)?
    private var cachedFigures: HomeFigures?
    private var yearKey: (LedgerKey, Int)?
    private var cachedPlot: HomeMonthsChart.Plot?
    private var axisKey: LedgerKey?
    private var cachedAxis: Decimal = 0
    private var slabKey: HomeBreakdown?
    private var cachedSlabs: [SlabModel] = []
    private var rulerKey: HomeBreakdown?
    private var cachedRuler: RulerGeometry?
    private var ringKey: HomeBreakdown?
    private var cachedRing = RingModel(railItems: [], clusters: [])

    func figures(_ ledger: Ledger, month: Date?) -> HomeFigures {
        let input = LedgerKey(ledger)
        if let key = figuresKey, let cachedFigures, key.0 == input, key.1 == month {
            return cachedFigures
        }
        let figures = HomeFigures(ledger: ledger, month: month)
        figuresKey = (input, month)
        cachedFigures = figures
        return figures
    }

    func months(_ ledger: Ledger, year: Int) -> HomeMonthsChart.Plot {
        let input = LedgerKey(ledger)
        if let key = yearKey, let cachedPlot, key.0 == input, key.1 == year {
            return cachedPlot
        }
        // One axis per library state, whichever year is shown.
        if axisKey != input {
            axisKey = input
            cachedAxis = MonthsYear.axisMaximum(ledger: ledger)
        }
        let plot = HomeMonthsChart.Plot(year: MonthsYear(ledger: ledger, year: year), axisMaximum: cachedAxis, calendar: ledger.calendar)
        yearKey = (input, year)
        cachedPlot = plot
        return plot
    }

    func slabs(_ breakdown: HomeBreakdown) -> [SlabModel] {
        if slabKey == breakdown { return cachedSlabs }
        slabKey = breakdown
        cachedSlabs = SlabModel.build(breakdown)
        return cachedSlabs
    }

    func ruler(_ breakdown: HomeBreakdown) -> RulerGeometry {
        if rulerKey == breakdown, let cachedRuler { return cachedRuler }
        rulerKey = breakdown
        let ruler = CubeHitModel(drawn: slabs(breakdown).map { ($0.z0, $0.z1) }).ruler
        cachedRuler = ruler
        return ruler
    }

    func ring(_ figures: HomeFigures) -> RingModel {
        if ringKey == figures.breakdown { return cachedRing }
        ringKey = figures.breakdown
        cachedRing = RingModel(railItems: figures.railItems, clusters: figures.railClusters)
        return cachedRing
    }
}
