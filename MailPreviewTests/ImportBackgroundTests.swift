import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Import reading in the background: the bottom bar's chip, the footer button, the
/// notification as a scan ends, and the results kept on disk, from synthetic data. The store
/// is only ever pointed at a temporary folder.
@Suite struct ImportBackgroundTests {
    typealias P = MailFinderPresentation
    typealias T = MailFinderPresentationTests

    static func reading(checked: Int, planned: Int) -> P.Progress {
        P.Progress(state: .scanning, total: 300, checked: checked, planned: planned, step: .reading)
    }

    // MARK: Chip

    @Test func readingChipSaysFoundAndPercentFromTheSameProgressAsTheTickBar() throws {
        let progress = Self.reading(checked: 87, planned: 141)
        let chip = try #require(P.chip(progress, ending: .scanning, found: 2, toCheck: 1, unseen: false))
        #expect(chip == .reading(found: 2, percent: 61, lit: 17))
        #expect(chip.label == "Reading email · 2 found")
        #expect(chip.runs.filter(\.isValue).map(\.text) == ["2"])
        #expect(chip.percentText == "61%")
        #expect(chip.trailing == nil)
        #expect(chip.accessibility == "Reading email, 61%, 2 found. Open Import")
        // Import's 60 ticks and the chip's 28 light up to the same fraction.
        let fraction = try #require(P.fraction(progress))
        #expect(P.litTicks(progress) == Int(fraction * Double(P.tickCount)))
        #expect(P.litTicks(progress, count: P.chipTickCount) == Int(fraction * Double(P.chipTickCount)))
    }

    @Test func readingChipBeforeTheWorkIsKnownHasNoPercent() throws {
        let chip = try #require(P.chip(P.Progress(state: .scanning, step: .listing), ending: .scanning, found: 0, toCheck: 0, unseen: true))
        #expect(chip == .reading(found: 0, percent: nil, lit: nil))
        #expect(chip.percentText == nil)
        #expect(chip.accessibility == "Reading email, 0 found. Open Import")
    }

    @Test func readingChipIsFullAtTheEndAndNeverOverflows() {
        #expect(P.chip(Self.reading(checked: 200, planned: 141), ending: .scanning, found: 6, toCheck: 0, unseen: false)
                == .reading(found: 6, percent: 100, lit: 28))
        #expect(P.chip(Self.reading(checked: 0, planned: 141), ending: .scanning, found: 0, toCheck: 0, unseen: false)
                == .reading(found: 0, percent: 0, lit: 0))
    }

    @Test func doneChipSaysFoundAndToCheckAndReview() throws {
        let chip = try #require(P.chip(nil, ending: .finished, found: 6, toCheck: 2, unseen: true))
        #expect(chip == .done(ending: .finished, found: 6, toCheck: 2))
        #expect(chip.label == "Email read · 6 found · 2 to check")
        #expect(chip.runs.filter(\.isValue).map(\.text) == ["6", "2"])
        #expect(chip.trailing == "Review ›")
        #expect(chip.percentText == nil)
        #expect(chip.accessibility == "Email read, 6 found, 2 to check. Open Import")

        let nothingToCheck = try #require(P.chip(nil, ending: .finished, found: 6, toCheck: 0, unseen: true))
        #expect(nothingToCheck.label == "Email read · 6 found")
        #expect(nothingToCheck.accessibility == "Email read, 6 found. Open Import")
    }

    @Test func doneChipShowsOnlyForResultsLeftUnseen() {
        let finished = P.Progress(state: .finished, checked: 141, planned: 0)
        // Ended out of sight: the chip shows until Import is opened.
        #expect(P.unseenAfterEnd(importOnScreen: false))
        #expect(P.chip(finished, ending: .finished, found: 6, toCheck: 2, unseen: true) == .done(ending: .finished, found: 6, toCheck: 2))
        // Opened (seen): back to the status line.
        #expect(P.chip(finished, ending: .finished, found: 6, toCheck: 2, unseen: false) == nil)
        // Ended with Import on screen: never unseen.
        #expect(!P.unseenAfterEnd(importOnScreen: true))
        // A new scan reading again shows the reading chip, whatever was unseen.
        #expect(P.chip(Self.reading(checked: 10, planned: 100), ending: .finished, found: 1, toCheck: 0, unseen: true)
                == .reading(found: 1, percent: 10, lit: 2))
        // Nothing has ended yet: no done chip.
        #expect(P.chip(nil, ending: .scanning, found: 0, toCheck: 0, unseen: true) == nil)
    }

    @Test func doneChipWordsFollowHowTheScanEnded() throws {
        let incomplete = try #require(P.chip(nil, ending: .incomplete, found: 2, toCheck: 1, unseen: true))
        #expect(incomplete == .done(ending: .incomplete, found: 2, toCheck: 1))
        #expect(incomplete.label == "Email not finished · 2 found")
        #expect(incomplete.runs.filter(\.isValue).map(\.text) == ["2"])
        #expect(incomplete.trailing == "Review ›")
        #expect(incomplete.accessibility == "Email not finished, 2 found. Open Import")

        let stopped = try #require(P.chip(P.Progress(state: .stopped), ending: .stopped, found: 2, toCheck: 1, unseen: true))
        #expect(stopped.label == "Scan stopped · 2 found")
        #expect(stopped.trailing == "Review ›")
        #expect(stopped.accessibility == "Scan stopped, 2 found. Open Import")
        #expect(P.chip(nil, ending: .stopped, found: 2, toCheck: 1, unseen: false) == nil)
    }

    @Test func resultsAreSeenOnlyWhenImportShowsInTheActiveWindow() {
        #expect(P.seesResults(importShowing: true, windowActive: true))
        // Minimised, covered, or the app in the background: still unseen.
        #expect(!P.seesResults(importShowing: true, windowActive: false))
        // Another screen in front: the chip stays until Import is opened.
        #expect(!P.seesResults(importShowing: false, windowActive: true))
    }

    // MARK: Footer button

    @Test func footerButtonRunsInTheBackgroundOnlyWhileScanning() {
        #expect(P.doneLabel(.scanning) == "Run in background")
        for phase: MailFinder.Phase in [.connect, .connecting, .finished, .stopped, .incomplete] {
            #expect(P.doneLabel(phase) == "Done")
        }
    }

    // MARK: Notification

    @Test func endNoticeFollowsHowTheScanEnded() {
        #expect(P.endNotice(ending: .finished, found: 6, toCheck: 2) == .init(title: "Email read", body: "6 found · 2 to check"))
        #expect(P.endNotice(ending: .finished, found: 6, toCheck: 0) == .init(title: "Email read", body: "6 found"))
        #expect(P.endNotice(ending: .finished, found: 0, toCheck: 0) == .init(title: "Email read", body: "Nothing new found"))
        #expect(P.endNotice(ending: .incomplete, found: 2, toCheck: 1)
                == .init(title: "Email reading stopped early", body: "2 found so far"))
        #expect(P.endNotice(ending: .incomplete, found: 0, toCheck: 0)
                == .init(title: "Email reading stopped early", body: "Nothing found so far"))
        #expect(P.endNotice(ending: .stopped, found: 2, toCheck: 0) == nil)
        #expect(!P.endNoticeKey.hasPrefix(NotificationPrefix.reminders))
    }

    @Test func endNoticeIsDueOnlyWhenNobodyLooksAtImport() {
        func due(_ ending: P.ScanState = .finished, demo: Bool = false, onScreen: Bool, active: Bool, allowed: Bool = true) -> Bool {
            P.endNoticeDue(ending: ending, isDemo: demo, importOnScreen: onScreen, appActive: active, notificationsAllowed: allowed)
        }
        #expect(!due(onScreen: true, active: true))
        #expect(due(onScreen: true, active: false))
        #expect(due(onScreen: false, active: true))
        #expect(due(onScreen: false, active: false))
        #expect(due(.incomplete, onScreen: false, active: false))
        #expect(!due(.stopped, onScreen: false, active: false))
        #expect(!due(onScreen: false, active: false, allowed: false))
        #expect(!due(demo: true, onScreen: false, active: false))
    }

    // MARK: Age

    @Test func sourceRowOfStoredResultsSaysTheDayTheyWereRead() throws {
        let gmt = try #require(TimeZone(identifier: "GMT"))
        let two = ["you@gmail.com", "pat@example.com"]
        let read = T.date(2026, 12, 2, hour: 9)
        #expect(P.sourceTitle(addresses: two, files: 0, mail: true, storedEnd: read, now: T.now, locale: T.locale,
                              timeZone: gmt).detail == "· 2 accounts · read 2 Dec")
        #expect(P.sourceTitle(addresses: two, files: 0, mail: true, storedEnd: T.date(2025, 11, 30), now: T.now,
                              locale: T.locale, timeZone: gmt).detail == "· 2 accounts · read 30 Nov 2025")
        // Results of a scan run since launch say nothing more.
        #expect(P.sourceTitle(addresses: two, files: 0, mail: true, storedEnd: nil, now: T.now, locale: T.locale,
                              timeZone: gmt).detail == "· 2 accounts")
        #expect(P.footer(P.Progress(state: .finished, checked: 141, elapsed: 742)) == "141 emails · 12 min")
        // The day is the Mac's own: 23:30 GMT on 1 Dec is 2 Dec in Rome.
        let rome = try #require(TimeZone(identifier: "Europe/Rome"))
        let lateEvening = T.date(2026, 12, 1, hour: 23).addingTimeInterval(30 * 60)
        #expect(P.readDay(lateEvening, now: T.now, locale: T.locale, timeZone: rome) == "2 Dec")
    }

    // MARK: Store

    static func temporaryStore() -> ImportResultsStore {
        ImportResultsStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportBackgroundTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Import", isDirectory: true))
    }

    static func sample(unseen: Bool = true) -> StoredImportResults {
        let tidy = MerchantIdentity(name: "Parkly Meters", key: "parkly meters", domain: "parkly.example")
        var evidence = T.mail(T.date(2026, 11, 20), .charge, amount: Decimal(string: "2.40"), id: "parkly-1@mail.example")
        evidence.reference = "REF-1"
        evidence.paymentMethod = "Card ending 0000"
        evidence.sourceURL = URL(string: "message://%3Cparkly-1@mail.example%3E")
        var candidate = T.candidate(id: "tinfoil", product: "Plus", confidence: .likely, next: T.date(2026, 12, 14))
        candidate.priceTimeline = [PriceChange(effectiveFrom: BillingDay(T.date(2026, 1, 14), calendar: T.calendar),
                                               price: Decimal(string: "11.99")!, currency: "EUR")]
        candidate.paymentMethod = "PayPal"
        candidate.trackingAnchor = T.date(2026, 1, 14)
        let dismissed = DismissedMerchant(merchant: tidy, reason: .usage, basis: "Paid as you go.", evidence: [evidence])
        return StoredImportResults(
            ending: .stopped, endedAt: T.date(2026, 12, 2, hour: 9),
            counts: .init(subjects: 412, total: 120, checked: 64, inferred: 9, skipped: 2, remainingSeries: 7,
                          unavailableFolders: 1, elapsed: 388, accounts: ["Home", "Studio"], skippedAccounts: 1),
            error: nil, candidates: [candidate], dismissed: [dismissed],
            added: ["tinfoil": UUID(uuidString: "00000000-0000-0000-0000-000000000001")!], unseen: unseen
        )
    }

    @Test func storedResultsRoundTripWithWhatTheScreenShows() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        #expect(store.load() == nil)
        let sample = Self.sample()
        try store.save(sample)
        let loaded = try #require(store.load())
        #expect(loaded.version == StoredImportResults.currentVersion)
        #expect(loaded.ending == .stopped)
        #expect(loaded.endedAt == sample.endedAt)
        #expect(loaded.counts == sample.counts)
        #expect(loaded.added == sample.added)
        #expect(loaded.unseen)
        let candidate = try #require(loaded.candidates.first)
        #expect(candidate.id == "tinfoil")
        #expect(candidate.product == "Plus")
        #expect(candidate.confidence == .likely)
        #expect(candidate.price == Decimal(string: "11.99"))
        #expect(candidate.cycle == .monthly)
        #expect(candidate.nextCharge == T.date(2026, 12, 14))
        #expect(candidate.priceTimeline == sample.candidates[0].priceTimeline)
        #expect(candidate.paymentMethod == "PayPal")
        #expect(candidate.prefill == sample.candidates[0].prefill)
        #expect(candidate.evidence.map(\.id) == sample.candidates[0].evidence.map(\.id))
        let item = try #require(loaded.dismissed.first)
        #expect(item.id == sample.dismissed[0].id)
        let mail = try #require(item.evidence.first)
        #expect(mail.subject == "Your receipt")
        #expect(mail.excerpt == "Thanks for your payment")
        #expect(mail.amount == Decimal(string: "2.40"))
        // What the screen shows, and what the ledger needs to rebuild kept results unchanged
        // with files: the reference, the sender and the payment method. The link stays behind.
        #expect(mail.reference == "REF-1")
        #expect(mail.paymentMethod == "Card ending 0000")
        #expect(mail.sender == "billing@tinfoil.example")
        #expect(mail.sourceURL == nil)
        #expect(P.mailLines(item.evidence, now: T.now).first?.sourceURL == nil)
        let values = try store.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func aStoredFileWithAnotherVersionIsIgnoredAndRemoved() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        var sample = Self.sample()
        sample.version = StoredImportResults.currentVersion + 1
        try store.save(sample)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test func anUndecodableStoredFileIsIgnoredAndRemoved() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data("{\"version\": 1, \"ending\": \"sideways\"}".utf8).write(to: store.fileURL)
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        try Data("not json".utf8).write(to: store.fileURL)
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test @MainActor func nothingIsStoredWhileAScanRunsOrBeforeOneEnds() {
        let finder = MailFinder()
        finder.reportDirectory = nil
        for phase: MailFinder.Phase in [.connect, .connecting, .scanning] {
            finder.phase = phase
            #expect(finder.storedResults(endedAt: T.now, added: [:], unseen: false) == nil)
        }
        for phase: MailFinder.Phase in [.finished, .stopped, .incomplete] {
            finder.phase = phase
            #expect(finder.storedResults(endedAt: T.now, added: [:], unseen: false)?.ending.phase == phase)
        }
    }

    @Test @MainActor func storedResultsOpenImportOnTheResultsAsTheScanLeftThem() throws {
        let finder = MailFinder()
        finder.reportDirectory = nil
        let sample = Self.sample(unseen: false)
        finder.showStored(sample)
        #expect(finder.phase == .stopped)
        #expect(P.screen(finder.phase) == .results)
        #expect(finder.candidates.map(\.id) == ["tinfoil"])
        #expect(finder.dismissed.map(\.id) == sample.dismissed.map(\.id))
        #expect(finder.checked == 64)
        #expect(finder.remainingSeries == 7)
        #expect(finder.scanAccounts.map(\.account.name) == ["Home", "Studio"])
        #expect(finder.skippedAccounts.count == 1)
        #expect(finder.elapsed(at: T.now) == 388)
        // Stored again, they come out the same.
        let again = try #require(finder.storedResults(endedAt: sample.endedAt, added: sample.added, unseen: false))
        #expect(again.counts == sample.counts)
        #expect(again.ending == .stopped)
        // Never over a scan or results in memory.
        finder.phase = .scanning
        var other = sample
        other.ending = .finished
        finder.showStored(other)
        #expect(finder.phase == .scanning)
    }

    @Test @MainActor func creatingAFinderTouchesNothingOnDisk() throws {
        // The default folders are only resolved; nothing is created until a write.
        let reports = try MailScanReport.defaultDirectory()
        let existed = FileManager.default.fileExists(atPath: reports.path)
        _ = MailFinder()
        #expect(FileManager.default.fileExists(atPath: reports.path) == existed)
        #expect(try ImportResultsStore.defaultDirectory().lastPathComponent == "Import")
    }

    // MARK: Add menu

    @Test func addMenuHasItsThreeRowsInOrder() throws {
        let gmt = try #require(TimeZone(identifier: "GMT"))
        let rows = P.addMenu(keptEnd: nil, canChooseFiles: true, now: T.now, locale: T.locale, timeZone: gmt)
        #expect(rows.map(\.action) == [.newSubscription, .importMail, .importFiles])
        #expect(rows.map(\.title) == ["New subscription…", "Import from email…", "Import files…"])
        #expect(rows.map(\.shortcut) == ["⌘N", nil, nil])
        #expect(rows.allSatisfy { $0.isEnabled })
        #expect(rows.allSatisfy { $0.help == nil })
        #expect(rows[2].detail == P.filesTypes)
        #expect(rows.map(\.accessibilityLabel) == ["New subscription, ⌘N", "Import from email", "Import files, PDF, CSV, Images"])
    }

    @Test func importFromMailSaysWhenItLastReadOnlyWithKeptResults() throws {
        let gmt = try #require(TimeZone(identifier: "GMT"))
        let none = P.addMenu(keptEnd: nil, canChooseFiles: true, now: T.now, locale: T.locale, timeZone: gmt)
        #expect(none[1].detail == nil)
        let kept = P.addMenu(keptEnd: T.date(2026, 12, 3, hour: 9), canChooseFiles: true, now: T.now,
                             locale: T.locale, timeZone: gmt)
        #expect(kept[1].detail == "Last read 3 Dec")
        #expect(kept[1].accessibilityLabel == "Import from email, Last read 3 Dec")
        // The footer's and Settings' day: a year is added outside the current one.
        let lastYear = P.addMenu(keptEnd: T.date(2025, 11, 20, hour: 9), canChooseFiles: true, now: T.now,
                                 locale: T.locale, timeZone: gmt)
        #expect(lastYear[1].detail == "Last read 20 Nov 2025")
        #expect(lastYear[1].detail == "Last read " + P.readDay(T.date(2025, 11, 20, hour: 9), now: T.now,
                                                                locale: T.locale, timeZone: gmt))
    }

    @Test func importFilesIsOffWithItsReasonWhileAReadRuns() throws {
        let gmt = try #require(TimeZone(identifier: "GMT"))
        let rows = P.addMenu(keptEnd: T.date(2026, 12, 2), canChooseFiles: false, now: T.now, locale: T.locale, timeZone: gmt)
        #expect(!rows[2].isEnabled)
        #expect(rows[2].help == "Available once the current reading ends.")
        #expect(rows[2].detail == "PDF · CSV · Images")
        #expect(rows[0].isEnabled && rows[1].isEnabled)
    }

    @Test func addMenuKeyboardMovesOverEnabledRowsAndStopsAtTheEnds() {
        let all = [true, true, true]
        #expect(P.addMenuStep(from: nil, by: 1, enabled: all) == 0)
        #expect(P.addMenuStep(from: nil, by: -1, enabled: all) == 2)
        #expect(P.addMenuStep(from: 0, by: 1, enabled: all) == 1)
        #expect(P.addMenuStep(from: 2, by: 1, enabled: all) == 2)
        #expect(P.addMenuStep(from: 0, by: -1, enabled: all) == 0)

        let filesOff = [true, true, false]
        #expect(P.addMenuStep(from: 1, by: 1, enabled: filesOff) == 1)
        #expect(P.addMenuStep(from: nil, by: -1, enabled: filesOff) == 1)

        let middleOff = [true, false, true]
        #expect(P.addMenuStep(from: 0, by: 1, enabled: middleOff) == 2)
        #expect(P.addMenuStep(from: 2, by: -1, enabled: middleOff) == 0)

        let firstOff = [false, true, true]
        #expect(P.addMenuStep(from: nil, by: 1, enabled: firstOff) == 1)
        #expect(P.addMenuStep(from: 1, by: -1, enabled: firstOff) == 1)

        #expect(P.addMenuStep(from: nil, by: 1, enabled: [false, false]) == nil)
        #expect(P.addMenuStep(from: nil, by: 1, enabled: []) == nil)
    }

    // MARK: Settings › Data

    @Test func lastScanRowSaysWhatIsKeptAndWhetherClearWorks() throws {
        let gmt = try #require(TimeZone(identifier: "GMT"))
        let kept = P.keptRow(keptEnd: T.date(2026, 12, 2, hour: 9), scanning: false, now: T.now, locale: T.locale, timeZone: gmt)
        #expect(kept == .init(description: "Read 2 Dec. Kept on this Mac so Import reopens on it: subjects, senders, dates, amounts and short excerpts, never whole emails or files.",
                              canClear: true, help: nil))
        #expect(P.keptRow(keptEnd: nil, scanning: false, now: T.now, locale: T.locale, timeZone: gmt)
                == .init(description: "No results kept", canClear: false, help: nil))
        let running = P.keptRow(keptEnd: T.date(2026, 12, 2), scanning: true, now: T.now, locale: T.locale, timeZone: gmt)
        #expect(!running.canClear)
        #expect(running.help == "A scan is running. Clear it once the scan ends.")
        #expect(running.description.hasPrefix("Read 2 Dec."))
        #expect(!P.keptRow(keptEnd: nil, scanning: true, now: T.now, locale: T.locale, timeZone: gmt).canClear)
    }

    @Test @MainActor func clearRemovesTheFileTheChipAndTheResultsInMemory() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        try store.save(Self.sample(unseen: true))
        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store)
        let added = kept.restore(into: finder)
        #expect(added == Self.sample().added)
        #expect(kept.keptEnd == Self.sample().endedAt)
        #expect(kept.unseen)
        #expect(P.chip(nil, ending: .stopped, found: 1, toCheck: 0, unseen: kept.unseen) != nil)
        #expect(P.screen(finder.phase) == .results)

        #expect(kept.clear(finder: finder))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(kept.keptEnd == nil)
        #expect(kept.storedEnd == nil)
        #expect(P.chip(nil, ending: .finished, found: 1, toCheck: 0, unseen: kept.unseen) == nil)
        #expect(finder.phase == .connect)
        #expect(P.screen(finder.phase) == .start)
        #expect(finder.candidates.isEmpty && finder.dismissed.isEmpty && finder.scanAccounts.isEmpty)
        // Nothing is written back afterwards.
        kept.save(finder: finder, added: added)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test @MainActor func clearAlsoRemovesTheScanReports() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let reports = store.directory.deletingLastPathComponent().appendingPathComponent("ScanReports", isDirectory: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: reports.appendingPathComponent("scan-synthetic.json"))
        try store.save(Self.sample())
        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store, reportsDirectory: reports)
        _ = kept.restore(into: finder)
        #expect(kept.clear(finder: finder))
        #expect(!FileManager.default.fileExists(atPath: reports.path))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test @MainActor func scanReportsAreWrittenOnlyWhenAskedFor() throws {
        #expect(MailScanReport.containerDirectory(requested: false) == nil)
        #expect(try MailScanReport.containerDirectory(requested: true) == MailScanReport.defaultDirectory())
        // The test run is not launched with `-scanReports`: a new finder writes no report.
        #expect(!MailScanReport.isRequested)
        #expect(MailFinder().reportDirectory == nil)
    }

    @Test @MainActor func clearLeavesARunningScanAlone() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        try store.save(Self.sample())
        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store)
        _ = kept.restore(into: finder)
        finder.phase = .scanning
        #expect(!kept.clear(finder: finder))
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(finder.phase == .scanning)
    }

    @Test @MainActor func aScanEndingReplacesTheKeptDay() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store)
        #expect(kept.restore(into: finder).isEmpty)
        #expect(kept.keptEnd == nil)
        finder.phase = .finished
        kept.scanEnded(at: T.now, unseen: false, finder: finder, added: [:])
        #expect(kept.keptEnd == T.now)
        #expect(store.load()?.endedAt == T.now)
    }

    @Test @MainActor func aDemoKeepsNothing() {
        let finder = MailFinder()
        finder.showDemo(MailFinder.DemoSnapshot(phase: .finished))
        let kept = ImportKeptResults(store: nil)
        kept.scanEnded(at: T.now, unseen: true, finder: finder, added: [:])
        #expect(kept.keptEnd == nil)
        #expect(P.keptRow(keptEnd: kept.keptEnd, scanning: false, now: T.now).canClear == false)
    }

    @Test @MainActor func aDemoNeverStoresResults() {
        let finder = MailFinder()
        finder.showDemo(MailFinder.DemoSnapshot(phase: .finished))
        #expect(finder.storedResults(endedAt: T.now, added: [:], unseen: true) == nil)
        finder.showStored(Self.sample())
        #expect(finder.candidates.isEmpty)
    }

    @Test @MainActor func storePermissionsClearDuringConnectingAndCaseInsensitiveForget() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        var sample = Self.sample()
        sample.counts.accounts = ["Ada.Rowe@Example.com"]
        try store.save(sample)

        // Private POSIX permissions (0o700 dir, 0o600 file).
        let dirPerms = try FileManager.default.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? Int
        let filePerms = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        #expect(dirPerms == 0o700 && filePerms == 0o600)

        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store)
        _ = kept.restore(into: finder)

        // Clear is refused while signing in (.connecting).
        finder.phase = .connecting
        #expect(!kept.clear(finder: finder))
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))

        // Removing an account scrubs both disk (case-insensitively) and in-memory finder state.
        kept.forget(accountName: "ada.rowe@example.com", placeholder: EmailSetupPresentation.forgottenAccount)
        #expect(store.load()?.counts.accounts == [EmailSetupPresentation.forgottenAccount])
        finder.forgetAccount(address: "ada.rowe@example.com", placeholder: EmailSetupPresentation.forgottenAccount)
        #expect(finder.scanAccounts.map(\.account.name) == [EmailSetupPresentation.forgottenAccount])
    }

    // MARK: Which account each email was read from

    /// The sample, read from a Gmail account and a Google Workspace one, with the Tinfoil
    /// emails recorded under the first and the Parkly one under the second.
    static func twoAccountSample() -> StoredImportResults {
        var sample = Self.sample(unseen: false)
        sample.counts.accounts = ["you@gmail.com", "work@example.com"]
        var record = Dictionary(uniqueKeysWithValues: sample.candidates.flatMap(\.evidence).map { ($0.messageID, 0) })
        record["parkly-1@mail.example"] = 1
        sample.messageAccounts = record
        return sample
    }

    static let twoAccountsSaved = [MailFinderResultsTests.saved("you@gmail.com", .gmail),
                                   MailFinderResultsTests.saved("work@example.com", .googleWorkspace)]

    @MainActor
    static func links(_ finder: MailFinder) -> MailFinderPresentation.GmailLinks {
        MailFinderPresentation.gmailLinks(addresses: finder.scanAccounts.map(\.account.name),
                                          messageAccounts: finder.messageAccounts, saved: twoAccountsSaved)
    }

    @Test @MainActor func resultsKeptByAnEarlierBuildStillDecode() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        // Without the record the file is exactly as an earlier build wrote it.
        try store.save(Self.sample())
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!raw.contains("messageAccounts"))
        let loaded = try #require(store.load())
        #expect(loaded.messageAccounts == nil)
        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.showStored(loaded)
        #expect(finder.messageAccounts.isEmpty)
        #expect(finder.storedResults(endedAt: T.now, added: [:], unseen: false)?.messageAccounts == nil)
    }

    @Test @MainActor func theRecordIsKeptWithTheResultsAndSurvivesFiles() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        var sample = Self.twoAccountSample()
        let expected = try #require(sample.messageAccounts)
        // Messages no longer in the results, or an account the results do not count, are not kept.
        sample.messageAccounts?["gone@mail.example"] = 0
        try store.save(sample)
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(raw.contains("\"messageAccounts\":{"))
        let loaded = try #require(store.load())
        #expect(loaded.messageAccounts == sample.messageAccounts)

        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.showStored(loaded)
        #expect(finder.storedResults(endedAt: T.now, added: [:], unseen: false)?.messageAccounts == expected)
        let tinfoil = try #require(finder.candidates.first?.evidence.first { P.hasMessageID($0.messageID) })
        #expect(P.gmailAccount(for: tinfoil.messageID, in: Self.links(finder)) == "you@gmail.com")
        #expect(P.gmailAccount(for: "parkly-1@mail.example", in: Self.links(finder)) == "work@example.com")

        // A file read into the kept results changes no email's account.
        var bill = ImportFilesTests.evidence(ImportFilesTests.loom, .charge, amount: "9.99", id: "file:2", date: T.date(2026, 11, 28))
        bill.file = FileSource(name: "loomwise.pdf")
        finder.record(ImportFileReader.Read(name: "loomwise.pdf", key: "file:2", outcome: .found, evidence: [bill]))
        #expect(finder.candidates.flatMap(\.evidence).contains { $0.file != nil })
        let merged = try #require(finder.storedResults(endedAt: T.now, added: [:], unseen: false))
        #expect(merged.messageAccounts == expected)
        #expect(P.gmailAccount(for: "parkly-1@mail.example", in: Self.links(finder)) == "work@example.com")

        // An index past the accounts counted is dropped.
        sample.messageAccounts = ["parkly-1@mail.example": 7]
        let odd = MailFinder()
        odd.reportDirectory = nil
        odd.showStored(sample)
        #expect(odd.storedResults(endedAt: T.now, added: [:], unseen: false)?.messageAccounts == nil)
        #expect(P.gmailAccount(for: "parkly-1@mail.example", in: Self.links(odd)) == nil)
    }

    @Test @MainActor func aRemovedAccountLeavesNoAddressAndNoGmailLink() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        try store.save(Self.twoAccountSample())
        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store)
        _ = kept.restore(into: finder)

        kept.forget(accountName: "Work@Example.com", placeholder: EmailSetupPresentation.forgottenAccount)
        finder.forgetAccount(address: "work@example.com", placeholder: EmailSetupPresentation.forgottenAccount)
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8).lowercased()
        #expect(!raw.contains("work@example.com"))
        #expect(raw.contains("you@gmail.com"))
        let loaded = try #require(store.load())
        #expect(loaded.messageAccounts?["parkly-1@mail.example"] == 1)
        let reopened = MailFinderPresentation.gmailLinks(addresses: loaded.counts.accounts,
                                                         messageAccounts: loaded.messageAccounts ?? [:], saved: Self.twoAccountsSaved)
        let parkly = try #require(loaded.dismissed.first?.evidence.first)
        #expect(MailFinderPresentation.sourceLink(parkly, gmailLinks: reopened) == .kept)
        // In memory too, at once; the other account's emails still open in Gmail.
        #expect(MailFinderPresentation.sourceLink(parkly, gmailLinks: Self.links(finder)) == .kept)
        let tinfoil = try #require(finder.candidates.first?.evidence.first { P.hasMessageID($0.messageID) })
        #expect(P.gmailAccount(for: tinfoil.messageID, in: Self.links(finder)) == "you@gmail.com")
        // What is stored next holds no address of it either.
        let next = try #require(finder.storedResults(endedAt: T.now, added: [:], unseen: false))
        let encoded = try #require(String(data: JSONEncoder().encode(next), encoding: .utf8)).lowercased()
        #expect(!encoded.contains("work@example.com"))
    }
}

/// The reminders' identifier namespace, as `ReminderWords` has it; the test target does not
/// build the app's sources.
private enum NotificationPrefix {
    static let reminders = "obolo."
}
