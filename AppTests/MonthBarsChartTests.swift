import Testing

@Suite("Months chart year labels")
struct MonthBarsChartTests {
    @Test("A lone December leaves room for January’s year")
    func decemberStart() {
        let years = [2024] + Array(repeating: 2025, count: 12) + [2026, 2026]
        let labels = MonthBarsChart.yearLabels(years)
        #expect(labels.indices.filter { !labels[$0].isEmpty } == [1, 13])
        #expect(labels[1] == "2025")
        #expect(labels[13] == "2026")
    }

    @Test("Two months fit a label, and a lone January at the end stays clear")
    func partialYears() {
        #expect(MonthBarsChart.yearLabels([2024, 2024, 2025, 2025]) == ["2024", "", "2025", ""])
        #expect(MonthBarsChart.yearLabels([2024, 2024, 2025]) == ["2024", "", ""])
        #expect(MonthBarsChart.yearLabels([]).isEmpty)
    }
}
