import AppKit
import SwiftUI
import OboloCore

/// What the results screen asks its owner to do.
struct MailFinderActions {
    /// Opens the New subscription sheet over Import, prefilled from the suggestion.
    var add: (SubscriptionCandidate) -> Void
    /// The same sheet for a merchant the scan left out (a "Not subscriptions" row's Add).
    var addAnyway: (DismissedMerchant) -> Void
    var openExisting: (Subscription) -> Void
    /// Opens the Edit sheet for an existing subscription pre-filled with the scan's results.
    var overrideExisting: (Subscription, SubscriptionCandidate) -> Void
    /// Opens Start over these results, to scan again, add an address or choose files.
    var newScan: () -> Void
}

/// Import while a scan reads and after: the source row with its status, the time so far and
/// Stop, or New scan; the progress bar while reading; and the cards under it. The found card
/// fills as suggestions are found: ready to add, then to check, then added, each open and
/// addable while the scan goes on. Once the scan has ended, two more cards follow with the
/// same rows, each under its mono label: "Already added" (rows the library already had) and
/// "Not subscriptions". Import's footer says what was read.
struct MailFinderResultsView: View {
    let finder: MailFinder
    let library: [Subscription]
    /// Candidate id → the row Import added for it.
    let added: [String: Subscription.ID]
    /// Candidates added since Import was opened: their rows stay where they were.
    let addedThisVisit: Set<String>
    /// Why Add and Open existing are off (library loading, a dialog open), or nil.
    let unavailableReason: String?
    /// The logo fetched for a suggestion, if any.
    let logo: (MerchantIdentity) -> (logo: NSImage, dark: NSImage?)?
    /// What the source row's tile shows (`MailFinderPresentation.sourceTile`).
    var sourceTile: MailFinderPresentation.SourceTile = .envelope
    /// The provider logo of the one email account read, for `.logo`.
    var sourceLogo: (logo: NSImage, dark: NSImage?)? = nil
    /// The day the results on screen were read, when they were read back from disk.
    var storedEnd: Date? = nil
    /// The Gmail account VIEW ↗ opens each email in; with none, VIEW ↗ shows what Obolo kept.
    var gmailLinks: MailFinderPresentation.GmailLinks = .none
    /// A stored row's category.
    var category: (Subscription) -> OboloCore.Category? = { _ in nil }
    let actions: MailFinderActions

    /// The open row, by card ("found:", "library:", "not:") and id: one at a time.
    @State private var openID: String?
    /// Cards showing all their rows.
    @State private var expandedCards: Set<MailFinderPresentation.Card> = []
    /// The files notice shows every line, not only the first three.
    @State private var showsAllFileNotices = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var progress: MailFinderPresentation.Progress {
        MailFinderPresentation.Progress(
            state: state, total: finder.total, checked: finder.checked, inferred: finder.inferred, planned: finder.readsPlanned,
            remainingSeries: finder.remainingSeries, skipped: finder.skipped, elapsed: finder.elapsed(at: Date()),
            modelAvailable: finder.modelAvailable, step: finder.step,
            accounts: finder.scanAccounts.count, skippedAccounts: finder.skippedAccounts.count,
            files: finder.filesRead, mail: finder.hasMail, filesReading: finder.fileReading,
            readingNames: finder.fileReadingNames
        )
    }

    private var state: MailFinderPresentation.ScanState { Self.state(finder.phase) }

    static func state(_ phase: MailFinder.Phase) -> MailFinderPresentation.ScanState {
        MailFinderPresentation.scanState(phase)
    }

    private var groups: MailFinderPresentation.Groups {
        MailFinderPresentation.groups(finder.candidates, library: library, addedHere: Set(added.values))
    }

    private func addedID(_ candidate: SubscriptionCandidate) -> Subscription.ID? {
        MailFinderPresentation.addedSubscription(for: candidate, added: added, library: library)
    }

    private func action(_ candidate: SubscriptionCandidate) -> MailFinderPresentation.RowAction {
        MailFinderPresentation.action(isAdded: addedID(candidate) != nil)
    }

    var body: some View {
        let groups = groups
        let actionsByID = Dictionary(groups.main.map { ($0.id, action($0)) }, uniquingKeysWith: { first, _ in first })
        let ordered = MailFinderPresentation.ordered(groups.main) {
            MailFinderPresentation.sortsAsAdded(isAdded: actionsByID[$0.id] == .added,
                                                addedThisVisit: addedThisVisit.contains($0.id))
        }
        let libraryByID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Calendar.current.startOfDay(for: Date())
        let cards = MailFinderPresentation.cards(state, alreadyAdded: groups.inLibrary.count,
                                                 notSubscriptions: finder.dismissed.count)
        VStack(spacing: 0) {
            header(found: groups.main.count,
                   toCheck: MailFinderPresentation.toCheck(groups.main) { actionsByID[$0.id] == .added },
                   added: actionsByID.values.filter { $0 == .added }.count)
            if finder.phase == .scanning { progressArea }
            ScrollView(.vertical) {
                // LazyVStack all the way down so expanding hundreds/thousands of bank-statement
                // rows in "Not subscriptions" materializes only the rows visible in the viewport.
                LazyVStack(spacing: 8) {
                    if let interruption = MailFinderPresentation.interruption(progress) { interruptionCard(interruption) }
                    // An error kept with results that are back on their Start phase.
                    if finder.phase == .connect, let error = finder.error { notice(error) }
                    listCard(ordered, actions: actionsByID, libraryByID: libraryByID, now: now)
                    if cards.contains(.alreadyAdded) { alreadyAddedCard(groups.inLibrary, now: now) }
                    if cards.contains(.notSubscriptions) {
                        notSubscriptionsCard(MailFinderPresentation.notSubscriptionsOrdered(finder.dismissed),
                                             libraryByID: libraryByID, now: now)
                    }
                    fileNotices
                    if finder.unavailableFolders > 0 {
                        notice(MailFinderPresentation.unavailableFoldersNotice)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
        }
        .environment(\.finderGmailLinks, gmailLinks)
    }

    // MARK: Header

    /// The source row: a 34pt tile as tall as the two lines beside it (19 + 15), the source
    /// and the status, then, while reading, the time so far just left of Stop.
    private func header(found: Int, toCheck: Int, added: Int) -> some View {
        HStack(spacing: 12) {
            sourceTileView
            VStack(alignment: .leading, spacing: 0) {
                sourceTitle
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .lineLimit(1)
                    .frame(height: 19)
                Text(MailFinderPresentation.status(progress, found: found, toCheck: toCheck, added: added))
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .lineLimit(1)
                    .frame(height: 15)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if state == .scanning { timeSoFar }
            topButton
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var sourceTileView: some View {
        switch sourceTile {
        case .logo:
            CandidateTile(name: "Email", logo: sourceLogo, size: 34)
        case .envelope:
            MailSourceTile(size: 34, cornerRadius: 8, glyph: 17)
        case .files:
            FileSourceTile(size: 34, cornerRadius: 8, glyph: 17)
        }
    }

    /// While files are read, the file being read now; otherwise the results' source.
    private var sourceTitle: some View {
        let reading = finder.fileReading.flatMap {
            MailFinderPresentation.readingSource(names: finder.fileReadingNames, done: $0.done)
        }
        let source = reading ?? MailFinderPresentation.sourceTitle(addresses: finder.scanAccounts.map(\.account.name),
                                                                   files: finder.filesRead, mail: finder.hasMail,
                                                                   skippedAccounts: finder.skippedAccounts.count,
                                                                   storedEnd: state == .scanning ? nil : storedEnd)
        return Group {
            if source.detail.isEmpty {
                Text(source.name)
            } else {
                Text("\(source.name) \(Text(source.detail).foregroundStyle(DS.Palette.inkMuted))")
            }
        }
        .foregroundStyle(DS.Palette.ink)
        .truncationMode(.middle)
        .help(reading?.name ?? finder.scanAccounts.map(\.account.name).joined(separator: "\n"))
    }

    /// "6:12", counting up each second; no estimate of what is left.
    private var timeSoFar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(MailFinderPresentation.clock(finder.elapsed(at: context.date)))
                .font(DSFonts.font(DSFonts.monoRegular, size: 13))
                .monospacedDigit()
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Time so far")
    }

    @ViewBuilder
    private var topButton: some View {
        switch state {
        case .scanning:
            Button("Stop") { finder.cancel() }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .accessibilityLabel(finder.fileReading == nil ? "Stop scan" : "Stop reading files")
        case .finished, .stopped, .incomplete:
            Button("New scan") { actions.newScan() }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .help(finder.hasMail ? "" : MailFinderPresentation.newScanHelp)
                .accessibilityIdentifier("import.newScan")
        }
    }

    // MARK: Progress

    private var progressArea: some View {
        let progress = progress
        return FinderTickBar(bar: MailFinderPresentation.tickBar(progress, reduceMotion: reduceMotion),
                             startedAt: finder.fileReadStartedAt,
                             value: MailFinderPresentation.tickBarValue(progress))
            .padding(.horizontal, 22)
            .padding(.bottom, 16)
    }

    // MARK: List

    private func listCard(_ main: [SubscriptionCandidate], actions rowActions: [String: MailFinderPresentation.RowAction],
                          libraryByID: [Subscription.ID: Subscription], now: Date) -> some View {
        let firstID = main.first?.id
        return LazyVStack(spacing: 0) {
            ForEach(main) { candidate in
                if candidate.id != firstID { FinderDivider() }
                let addedID = addedID(candidate)
                let existing = addedID.flatMap { libraryByID[$0] }.map { [$0] }
                    ?? MailFinderPresentation.libraryMatches(candidate, in: library)
                let rowAction = rowActions[candidate.id] ?? .add
                MailFinderRow(
                    candidate: candidate, action: rowAction,
                    category: rowAction == .added ? existing.first.flatMap(category) : nil, now: now,
                    isOpen: openID == "found:" + candidate.id, existing: existing, logo: logo(candidate.merchant),
                    unavailableReason: unavailableReason,
                    onToggle: { toggle("found:" + candidate.id) },
                    onAdd: { actions.add(candidate) },
                    onOpenExisting: actions.openExisting
                )
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity))
            }
            if finder.phase == .scanning {
                if !main.isEmpty { FinderDivider() }
                lookingRow
            } else if main.isEmpty {
                emptyRow
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: main.map(\.id))
        .dsPanel()
    }

    private func toggle(_ id: String) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            openID = openID == id ? nil : id
        }
    }

    private var lookingRow: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DS.Palette.lineStrong, style: StrokeStyle(lineWidth: DS.hairline, dash: [3, 3]))
                .frame(width: 32, height: 32)
            Text("Looking for more…")
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
            Spacer()
        }
        .padding(.leading, 40)
        .frame(height: 60)
        .finderPulse()
        .accessibilityElement(children: .combine)
    }

    private var emptyRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MailFinderPresentation.emptyList(finished: finder.phase == .finished,
                                                  mail: finder.hasMail))
                .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                .foregroundStyle(DS.Palette.ink)
            if finder.phase == .finished && finder.subjectCount == 0 && finder.hasMail {
                Text(MailFinderPresentation.nothingListedHint)
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.inkMuted)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    // MARK: Interruption

    private func interruptionCard(_ interruption: (title: String, lines: [String])) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: state == .stopped ? "stop.circle" : "pause.circle")
                    .foregroundStyle(DS.Palette.warning)
                    .accessibilityHidden(true)
                Text(interruption.title)
                    .font(DSFonts.font(DSFonts.sansMedium, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                Spacer()
            }
            ForEach(interruption.lines, id: \.self) { line in
                Text(line)
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = finder.error {
                Text(error)
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .dsPanel()
        .accessibilityElement(children: .contain)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .dsStyle(.bodySmall)
            .foregroundStyle(DS.Palette.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
    }

    // MARK: Files that gave nothing

    /// Under the list, quietly: each file that gave nothing or could not be read, with why,
    /// the first three, then "Show N more".
    @ViewBuilder
    private var fileNotices: some View {
        let lines = MailFinderPresentation.fileNotices(finder.files, leftOut: finder.filesLeftOut)
        if !lines.isEmpty {
            let shown = showsAllFileNotices ? lines : Array(lines.prefix(MailFinderPresentation.fileNoticesShown))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(DSFonts.font(DSFonts.monoRegular, size: 11))
                        .foregroundStyle(DS.Palette.inkDisabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if let more = showsAllFileNotices ? nil
                    : MailFinderPresentation.showMore(total: lines.count, shown: shown.count) {
                    Button(more) { showsAllFileNotices = true }
                        .buttonStyle(.plain)
                        .dsStyle(.labelSmall)
                        .foregroundStyle(DS.Palette.inkMuted)
                        .frame(height: 22)
                        .dsFocusRing(Capsule())
                        .accessibilityLabel("\(more) files that gave nothing")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: Already added, not subscriptions

    /// A card under its mono label ("Already added · 9"), its first rows, then "Show N more".
    /// Uses `LazyVStack` at both the card and row levels so expanding large statement lists stays fluid.
    private func labeledCard<Item: Identifiable, Row: View>(_ card: MailFinderPresentation.Card, items: [Item],
                                                            @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        let expanded = expandedCards.contains(card)
        let shownCount = MailFinderPresentation.shownRows(card, total: items.count, expanded: expanded)
        let shown = items.prefix(shownCount)
        let firstID = shown.first?.id
        let label = MailFinderPresentation.cardLabel(card, count: items.count) ?? ""
        return LazyVStack(alignment: .leading, spacing: 0) {
            Text(label)
                .dsStyle(.label)
                .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                .foregroundStyle(DS.Palette.inkMuted)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: 0) {
                ForEach(shown) { item in
                    if item.id != firstID { FinderDivider() }
                    row(item)
                }
                if let more = MailFinderPresentation.showMore(total: items.count, shown: shown.count) {
                    FinderDivider()
                    Button {
                        if reduceMotion || items.count > 40 {
                            _ = expandedCards.insert(card)
                        } else {
                            withAnimation(.easeOut(duration: 0.16)) { _ = expandedCards.insert(card) }
                        }
                    } label: {
                        Text(more)
                            .dsStyle(.label)
                            .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                            .foregroundStyle(DS.Palette.inkMuted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(FinderRowStyle())
                    .focusEffectDisabled()
                    .dsFocusRing(Rectangle())
                    .accessibilityLabel("\(more), \(label)")
                }
            }
            .dsPanel()
        }
    }

    private func alreadyAddedCard(_ matches: [MailFinderPresentation.LibraryMatch], now: Date) -> some View {
        labeledCard(.alreadyAdded, items: matches) { match in
            AlreadyAddedRow(
                match: match, category: match.matches.first.flatMap(category), now: now,
                isOpen: openID == "library:" + match.id, logo: logo(match.candidate.merchant),
                unavailableReason: unavailableReason,
                onToggle: { toggle("library:" + match.id) },
                onAddSeparate: { actions.add(match.candidate) },
                onOpenExisting: actions.openExisting,
                onOverrideExisting: { actions.overrideExisting($0, match.candidate) }
            )
        }
    }

    private func notSubscriptionsCard(_ items: [DismissedMerchant], libraryByID: [Subscription.ID: Subscription], now: Date) -> some View {
        labeledCard(.notSubscriptions, items: items) { item in
            NotSubscriptionRow(
                item: item, now: now, isOpen: openID == "not:" + item.id, stored: dismissedStored(item, libraryByID: libraryByID),
                logo: logo(item.merchant), unavailableReason: unavailableReason,
                onToggle: { toggle("not:" + item.id) },
                onAdd: { actions.addAnyway(item) },
                onOpenExisting: actions.openExisting
            )
        }
    }

    /// The row a not-subscription's Add stored, while it is still in the library.
    private func dismissedStored(_ item: DismissedMerchant, libraryByID: [Subscription.ID: Subscription]) -> Subscription? {
        guard let id = added[item.id] else { return nil }
        return libraryByID[id]
    }
}
