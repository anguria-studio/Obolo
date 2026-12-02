import OboloCore
import SwiftUI

/// Caches Home's figures between the many redraws a scrub makes: they only change
/// with the library, the day or the picked month.
@MainActor
final class HomeMemo {
    private var figuresKey: (StoreDocument, Date, Date?)?
    private var cachedFigures: HomeFigures?
    private var yearKey: (StoreDocument, Date, Int)?
    private var cachedYear: MonthsYear?
    private var cachedColumns: [MonthsChart.ColumnModel] = []
    private var slabKey: HomeBreakdown?
    private var cachedSlabs: [SlabModel] = []
    private var rulerKey: HomeBreakdown?
    private var cachedRuler: RulerGeometry?
    private var ringKey: HomeBreakdown?
    private var cachedRing = RingModel(railItems: [], clusters: [])

    func figures(_ ledger: Ledger, month: Date?) -> HomeFigures {
        if let key = figuresKey, let cachedFigures, key.0 == ledger.document, key.1 == ledger.today, key.2 == month {
            return cachedFigures
        }
        let figures = HomeFigures(ledger: ledger, month: month)
        figuresKey = (ledger.document, ledger.today, month)
        cachedFigures = figures
        return figures
    }

    func year(_ ledger: Ledger, year: Int) -> MonthsYear {
        if let key = yearKey, let cachedYear, key.0 == ledger.document, key.1 == ledger.today, key.2 == year {
            return cachedYear
        }
        let result = MonthsYear(ledger: ledger, year: year)
        yearKey = (ledger.document, ledger.today, year)
        cachedYear = result
        cachedColumns = MonthsChart.columns(result, calendar: ledger.calendar)
        return result
    }

    func columns(_ year: MonthsYear, calendar: Calendar) -> [MonthsChart.ColumnModel] {
        cachedColumns.count == year.columns.count ? cachedColumns : MonthsChart.columns(year, calendar: calendar)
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
