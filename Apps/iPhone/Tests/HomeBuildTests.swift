import Foundation
import Testing

/// The launch animation: once per launch, with the Mac's timings, never stuck.
@Suite("iPhone Home build")
struct HomeBuildTests {

    @Test("Each chart builds once per launch")
    func oncePerLaunch() {
        let log = HomeBuildLog()
        for chart in [HomeBuildLog.Chart.category, .months, .subscriptions] {
            #expect(!log.hasPlayed(chart))
            #expect(log.claim(chart))
            // Coming back to it, or a new month or day, does not claim it again.
            #expect(log.hasPlayed(chart))
            #expect(!log.claim(chart))
        }
        // A new launch is a new log.
        #expect(HomeBuildLog().claim(.category))
    }

    @Test("The tick strip refills when the month changes, and only then")
    func ticks() {
        let log = HomeBuildLog()
        let november = Date(timeIntervalSinceReferenceDate: 0), october = Date(timeIntervalSinceReferenceDate: -2_600_000)
        #expect(log.claimTicks(for: november))
        #expect(!log.claimTicks(for: november))
        #expect(log.claimTicks(for: october))
        #expect(log.claimTicks(for: november))
    }

    @Test("An element waits its delay, eases out and stops at its place")
    func progress() {
        func at(_ elapsed: Double) -> Double { BuildClock(elapsed: elapsed, settle: 0).progress(delay: 0.18, duration: 1) }
        #expect(at(0) == 0)
        #expect(at(0.18) == 0)
        #expect(abs(at(0.68) - 0.875) < 0.000_1)
        #expect(at(1.18) == 1)
        #expect(at(9) == 1)
        // The bottom slab leads; the top one is the last to land.
        #expect(HomeBuild.slabDelay(0) == 0)
        #expect(abs(HomeBuild.categoryTotal(slabs: 6) - 1.9) < 0.000_1)
        #expect(HomeBuild.categoryTotal(slabs: 0) == 1)
    }

    @Test("A touch settles everything, whatever its delay, without stepping back")
    func settle() {
        var last = BuildClock(elapsed: 0.3, settle: 0).progress(delay: 0.9, duration: 1)
        for step in 1...20 {
            let now = BuildClock(elapsed: 0.3, settle: Double(step) / 20).progress(delay: 0.9, duration: 1)
            #expect(now >= last)
            last = now
        }
        #expect(last == 1)
        #expect(BuildClock.done.progress(delay: 3, duration: 1) == 1)
    }

    @Test("Columns grow outward from the current month, in any shown year")
    func columns() {
        #expect(HomeBuild.columnDelay(monthsAway: 0) == 0.12)
        #expect(abs(HomeBuild.columnDelay(monthsAway: -10) - 0.57) < 0.000_1)
        // November: January is 10 away, and the last to finish; the mark may be later.
        let total = HomeBuild.monthsTotal(columns: 12, currentIndex: 10)
        #expect(abs(total - 1.5) < 0.000_1)
        // The year before: the current month sits 12 past December's place.
        let before = HomeBuild.monthsTotal(columns: 12, currentIndex: 22)
        #expect(abs(before - (0.12 + 0.045 * 22 + 0.7)) < 0.000_1)
    }

    @Test("Light cube while building: every roof shows until the slab above lands on it")
    func roofsWhileBuilding() {
        func shown(at elapsed: Double, count: Int = 4) -> [Int] {
            let build = BuildClock(elapsed: elapsed, settle: 0)
            return (0..<count).filter {
                CubeGeometry.showsRoof($0, count: count, lifted: nil, aboveLanded: HomeBuild.hasLanded($0 + 1, build: build))
            }
        }
        // At the start nothing has landed: every roof is on.
        #expect(shown(at: 0) == [0, 1, 2, 3])
        // Slab 1 starts at 0.18 s and has landed (90% of its eased drop) by about 0.72 s.
        #expect(shown(at: 0.6) == [0, 1, 2, 3])
        #expect(shown(at: 0.75) == [1, 2, 3])
        // Each covered in turn; once built, the resting rule: the top alone.
        // Slab 3 starts at 0.54 s and lands at about 1.08 s.
        #expect(shown(at: 0.18 * 3 + 0.5) == [2, 3])
        #expect(shown(at: 0.18 * 3 + 0.6) == [3])
        #expect(shown(at: 5) == [3])
        // Built, settled by a touch, or with Reduce Motion (no build): the top alone.
        #expect((0..<4).filter {
            CubeGeometry.showsRoof($0, count: 4, lifted: nil, aboveLanded: HomeBuild.hasLanded($0 + 1, build: .done))
        } == [3])
    }
}
