import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Import while chosen files are read: the tick bar's sweep for one file, the filled bar for
/// several, the clock from the drop or the pick, and the source row and status line. Every
/// file name here is a placeholder; no file is read except an invented PDF in a temporary
/// folder.
@Suite struct ImportReadingTests {
    typealias P = MailFinderPresentation

    // MARK: The sweep

    @Test func eachTickRunsTheSameLoopTwentyMillisecondsAfterItsLeftNeighbour() {
        for index in [0, 1, 7, 59] {
            let delay = Double(index) * 0.02
            // Dark before its own start, and at its start.
            #expect(P.sweepLevel(tick: index, seconds: delay - 0.01) == 0)
            #expect(abs(P.sweepLevel(tick: index, seconds: delay)) < 1e-9)
            // Halfway up the first keyframe, 6 % of the loop after its own start.
            #expect(abs(P.sweepLevel(tick: index, seconds: delay + 0.06 * 2.4) - 0.5) < 1e-9)
        }
        // The last of 60 ticks starts 1.18 s in.
        #expect(P.sweepLevel(tick: 59, seconds: 1.17) == 0)
        #expect(P.sweepLevel(tick: 59, seconds: 1.18 + 0.1) > 0)
    }

    @Test func theLoopFollowsItsKeyframes() {
        let at = { (fraction: Double) in P.sweepLevel(tick: 0, seconds: fraction * 2.4) }
        #expect(abs(at(0)) < 1e-9)
        #expect(abs(at(0.12) - 1) < 1e-9)
        #expect(abs(at(0.3) - 1) < 1e-9)
        #expect(abs(at(0.5) - 1) < 1e-9)
        #expect(abs(at(0.59) - 0.5) < 1e-9)
        #expect(abs(at(0.68)) < 1e-9)
        #expect(abs(at(0.9)) < 1e-9)
        #expect(abs(at(0.9999)) < 1e-9)
        // Linear between keyframes.
        #expect(abs(at(0.03) - 0.25) < 1e-9)
    }

    @Test func theLoopRepeatsEveryTwoPointFourSeconds() {
        for index in [0, 12, 59] {
            for seconds in stride(from: 1.2, through: 4.0, by: 0.173) {
                let one = P.sweepLevel(tick: index, seconds: seconds)
                #expect(abs(one - P.sweepLevel(tick: index, seconds: seconds + 2.4)) < 1e-9)
                #expect(abs(one - P.sweepLevel(tick: index, seconds: seconds + 4.8)) < 1e-9)
                #expect(one >= 0 && one <= 1)
            }
        }
    }

    @Test func theBandMovesLeftToRight() {
        // 0.1 s in: the first ticks are rising, ticks past the fifth have not started.
        let levels = (0..<60).map { P.sweepLevel(tick: $0, seconds: 0.1) }
        #expect(levels[0] > levels[1] && levels[1] > levels[4])
        #expect(levels[5...].allSatisfy { $0 == 0 })
    }

    // MARK: Which bar

    @Test func oneFileSweepsSeveralFillAndEmailIsAsBefore() {
        let one = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 0, total: 1))
        #expect(P.tickBar(one, reduceMotion: false) == .sweep)
        #expect(P.tickBar(one, reduceMotion: true) == .still)
        let several = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 2, total: 5))
        #expect(P.tickBar(several, reduceMotion: false) == .filled(24))
        #expect(P.tickBar(several, reduceMotion: true) == .filled(24))
        #expect(P.tickBar(.init(state: .scanning, mail: false, filesReading: .init(done: 0, total: 5)),
                          reduceMotion: false) == .filled(0))
        // Email: the real fraction, or every tick pulsing while it is unknown.
        #expect(P.tickBar(.init(state: .scanning, total: 300, checked: 87, planned: 141), reduceMotion: false) == .filled(37))
        #expect(P.tickBar(.init(state: .scanning, total: 300, checked: 10), reduceMotion: false) == .searching)
        #expect(P.tickBar(.init(state: .scanning, total: 300, checked: 10), reduceMotion: true) == .searching)
    }

    @Test func voiceOverNeverReadsAMadeUpPercentage() {
        let one = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 0, total: 1))
        #expect(P.tickBarValue(one) == "Reading")
        let several = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 2, total: 5))
        #expect(P.tickBarValue(several) == "2 of 5 files read")
        #expect(P.tickBarValue(.init(state: .scanning, total: 300, checked: 87, planned: 141)) == "62 percent")
        #expect(P.tickBarValue(.init(state: .scanning, total: 300, checked: 10)) == "Searching")
    }

    @Test func theChipShowsNoPercentageAndTheDockNoBarForOneFile() throws {
        let one = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 0, total: 1))
        let chip = try #require(P.chip(one, ending: .scanning, found: 2, toCheck: 0, unseen: false, files: true))
        #expect(chip == .reading(found: 2, percent: nil, lit: nil, files: true))
        #expect(chip.percentText == nil)
        #expect(chip.label == "Reading files · 2 found")
        #expect(chip.accessibility == "Reading files, 2 found. Open Import")
        #expect(P.dockBar(one) == .none)
    }

    @Test func severalFilesAndEmailKeepTheirCountOnTheChipAndTheDock() throws {
        let several = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 2, total: 5))
        let chip = try #require(P.chip(several, ending: .scanning, found: 2, toCheck: 0, unseen: false, files: true))
        #expect(chip.percentText == "40%")
        #expect(P.dockBar(several) == .bar(0.4))
        let email = P.Progress(state: .scanning, total: 300, checked: 87, planned: 141)
        #expect(P.chip(email, ending: .scanning, found: 2, toCheck: 0, unseen: false)?.percentText == "61%")
        #expect(P.dockBar(email) == .bar(87.0 / 141.0))
        // An email scan whose amount of work is unknown: the empty bar, as before.
        #expect(P.dockBar(.init(state: .scanning, total: 300, checked: 10)) == .bar(nil))
    }

    // MARK: Source row and status

    @Test func theSourceRowNamesTheFileBeingRead() {
        let row = { (names: [String], done: Int) in P.readingSource(names: names, done: done).map { [$0.name, $0.detail] } }
        #expect(row(["statement-2026.csv"], 0) == ["statement-2026.csv", "· Bank statement · CSV"])
        #expect(row(["invoice-0412.PDF"], 0) == ["invoice-0412.PDF", "· PDF"])
        let names = ["a.pdf", "statement-2026.csv", "c.pdf"]
        #expect(P.readingSource(names: names, done: 1)?.name == "statement-2026.csv")
        // Past the last file (as the last one is recorded), still the last one.
        #expect(P.readingSource(names: names, done: 3)?.name == "c.pdf")
        #expect(row(["notes"], 0) == ["notes", ""])
        #expect(row([], 0) == nil)
    }

    @Test func theTileIsTheDocumentWhileFilesAreRead() {
        #expect(P.sourceTile(logoDomain: "gmail.com", held: ["gmail.com"], mail: true, readingFiles: true) == .files)
        #expect(P.sourceTile(logoDomain: nil, held: [], mail: true, readingFiles: true) == .files)
        #expect(P.sourceTile(logoDomain: "gmail.com", held: ["gmail.com"], mail: true) == .logo(domain: "gmail.com"))
        #expect(P.sourceTile(logoDomain: nil, held: [], mail: true) == .envelope)
    }

    @Test func theStatusSaysAStatementIsBeingRead() {
        let csv = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 0, total: 1),
                             readingNames: ["statement-2026.csv"])
        #expect(P.status(csv, found: 2, toCheck: 0, added: 0) == "Reading the statement · 2 found")
        let pdf = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 0, total: 1),
                             readingNames: ["invoice.pdf"])
        #expect(P.status(pdf, found: 2, toCheck: 0, added: 0) == "Reading files · 2 found")
        let several = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 0, total: 2),
                                 readingNames: ["statement-2026.csv", "statement-2025.csv"])
        #expect(P.status(several, found: 0, toCheck: 0, added: 0) == "Reading files · 0 found")
    }

    // MARK: The finder

    @Test @MainActor func theClockCountsThisReadFromTheDropAndTheNamesGoWhenItEnds() async throws {
        let finder = MailFinder()
        finder.reportDirectory = nil
        // Results kept from an earlier scan, with its own time.
        finder.showStored(ImportBackgroundTests.sample(unseen: false))
        let before = finder.elapsed(at: Date())
        #expect(before > 0)
        let gate = AsyncStream<Void>.makeStream()
        finder.fileReader = ImportFileReader(extractDocument: { _ in
            for await _ in gate.stream {}
            return []
        })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImportReadingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("invoice-2026.pdf")
        try ImportFilesTests.pdf(["Sample Water 38,20"]).write(to: url)
        let dropped = Date().addingTimeInterval(-4)
        finder.readFiles([url], startedAt: dropped)
        #expect(finder.fileReadStartedAt == dropped)
        #expect(finder.fileReadingNames == ["invoice-2026.pdf"])
        // This read only: the earlier scan's time is not added.
        #expect(abs(finder.elapsed(at: dropped.addingTimeInterval(7)) - 7) < 1e-6)
        #expect(finder.elapsed(at: dropped.addingTimeInterval(-1)) == 0)
        gate.continuation.finish()
        try await ImportFilesTests.waitUntil { finder.phase != .scanning }
        #expect(finder.fileReadStartedAt == nil)
        #expect(finder.fileReadingNames.isEmpty)
        // The results' time is as it was before the read.
        #expect(finder.elapsed(at: Date()) == before)
    }
}
