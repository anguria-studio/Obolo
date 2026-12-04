import AppKit
import SwiftUI
import OboloCore

/// What the results screen asks its owner to do.
struct MailFinderActions {
    /// Opens the New subscription sheet over Import, prefilled from the suggestion.
    var add: (SubscriptionCandidate) -> Void
    /// The same sheet for a merchant the scan left out.
    var addAnyway: (DismissedMerchant) -> Void
    var openExisting: (Subscription) -> Void
    /// Reads Mail again from the start.
    var newScan: () -> Void
}

/// Import while a scan reads and after: the source row with its status and Stop or New scan,
/// the progress bar while reading, and the suggestions under it as they are found: ready to
/// add, then to check, then added. Each can be opened and added while the scan goes on. A
/// second panel holds "Already in Obolo" and "Not subscriptions", both closed at first.
/// Import's footer says what was read.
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
    /// A stored row's category.
    var category: (Subscription) -> OboloCore.Category? = { _ in nil }
    let actions: MailFinderActions

    @State private var openID: String?
    @State private var openGroups: Set<FoldedGroup> = []
    /// Not-subscription groups showing all their rows.
    @State private var expandedKinds: Set<MailFinderPresentation.NotSubscriptionKind> = []
    @State private var openDismissedID: String?
    /// The files notice shows every line, not only the first three.
    @State private var showsAllFileNotices = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum FoldedGroup: Hashable { case inLibrary, dismissed }

    private var progress: MailFinderPresentation.Progress {
        MailFinderPresentation.Progress(
            state: state, total: finder.total, checked: finder.checked, inferred: finder.inferred, planned: finder.readsPlanned,
            remainingSeries: finder.remainingSeries, skipped: finder.skipped, elapsed: finder.elapsed(at: Date()),
            modelAvailable: finder.modelAvailable, step: finder.step,
            accounts: finder.scanAccounts.count, skippedAccounts: finder.skippedAccounts.count,
            files: finder.filesRead, mail: finder.hasMail, filesReading: finder.fileReading
        )
    }

    private var state: MailFinderPresentation.ScanState { Self.state(finder.phase) }

    static func state(_ phase: MailFinder.Phase) -> MailFinderPresentation.ScanState {
        switch phase {
        case .scanning: .scanning
        case .stopped: .stopped
        case .incomplete: .incomplete
        default: .finished
        }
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
        VStack(spacing: 0) {
            header(found: groups.main.count,
                   toCheck: MailFinderPresentation.toCheck(groups.main) { actionsByID[$0.id] == .added },
                   added: actionsByID.values.filter { $0 == .added }.count)
            if finder.phase == .scanning { progressArea }
            ScrollView(.vertical) {
                VStack(spacing: 8) {
                    if let interruption = MailFinderPresentation.interruption(progress) { interruptionCard(interruption) }
                    // An error kept with results that are back on their Start phase.
                    if finder.phase == .connect, let error = finder.error { notice(error) }
                    listCard(ordered, actions: actionsByID)
                    secondaryCard(groups.inLibrary)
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
    }

    // MARK: Header

    private func header(found: Int, toCheck: Int, added: Int) -> some View {
        HStack(spacing: 12) {
            if finder.hasMail { MailSourceTile(size: 28) } else { FileSourceTile(size: 28) }
            VStack(alignment: .leading, spacing: 1) {
                sourceTitle
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .lineLimit(1)
                Text(MailFinderPresentation.status(progress, found: found, toCheck: toCheck, added: added))
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            topButton
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var sourceTitle: some View {
        let source = MailFinderPresentation.source(accounts: finder.scanAccounts.count, files: finder.filesRead,
                                                   mail: finder.hasMail)
        return Text("\(source.name) \(Text(source.detail).foregroundStyle(DS.Palette.inkMuted))")
            .foregroundStyle(DS.Palette.ink)
            .help(finder.scanAccounts.map(\.account.name).joined(separator: "\n"))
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
        FinderTickBar(lit: MailFinderPresentation.litTicks(progress))
            .padding(.horizontal, 22)
            .padding(.bottom, 16)
    }

    // MARK: List

    private func listCard(_ main: [SubscriptionCandidate], actions rowActions: [String: MailFinderPresentation.RowAction]) -> some View {
        let now = Date()
        return VStack(spacing: 0) {
            ForEach(Array(main.enumerated()), id: \.element.id) { index, candidate in
                if index > 0 { FinderDivider() }
                let addedID = addedID(candidate)
                let existing = addedID.flatMap { id in library.first { $0.id == id } }.map { [$0] }
                    ?? MailFinderPresentation.libraryMatches(candidate, in: library)
                let rowAction = rowActions[candidate.id] ?? .add
                MailFinderRow(
                    candidate: candidate, action: rowAction,
                    category: rowAction == .added ? existing.first.flatMap(category) : nil, now: now,
                    isOpen: openID == candidate.id, existing: existing, logo: logo(candidate.merchant),
                    unavailableReason: unavailableReason,
                    onToggle: { toggle(candidate.id) },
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

    // MARK: Already in Obolo, not subscriptions

    @ViewBuilder
    private func secondaryCard(_ inLibrary: [MailFinderPresentation.LibraryMatch]) -> some View {
        let notSubscriptions = MailFinderPresentation.notSubscriptionGroups(finder.dismissed)
        let hasLibrary = !inLibrary.isEmpty
        let hasDismissed = !finder.dismissed.isEmpty
        if hasLibrary || hasDismissed {
            VStack(spacing: 0) {
                if hasLibrary {
                    groupHeader(.inLibrary, title: "Already in Obolo", count: "\(inLibrary.count)", first: true)
                    if openGroups.contains(.inLibrary) {
                        ForEach(inLibrary) { match in
                            FinderDivider().padding(.leading, 40)
                            libraryRow(match)
                        }
                    }
                }
                if hasDismissed {
                    groupHeader(.dismissed, title: "Not subscriptions", count: "\(finder.dismissed.count)", first: !hasLibrary)
                    if openGroups.contains(.dismissed) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(notSubscriptions) { group in
                                notSubscriptionGroup(group)
                            }
                        }
                        .padding(.bottom, 6)
                    }
                }
            }
            .dsPanel()
        }
    }

    /// One reason under "Not subscriptions": its mono label and count, why, two rows, then
    /// "Show N more".
    private func notSubscriptionGroup(_ group: MailFinderPresentation.NotSubscriptionGroup) -> some View {
        let isExpanded = expandedKinds.contains(group.kind)
        let shown = isExpanded ? group.items : Array(group.items.prefix(MailFinderPresentation.notSubscriptionsShown))
        let now = Date()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(group.kind.title) · \(group.items.count)")
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                Text(group.kind.reason)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .foregroundStyle(DS.Palette.inkDisabled)
                    .lineLimit(1)
            }
            .padding(.leading, 40)
            .padding(.trailing, 18)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(shown) { item in
                NotSubscriptionRow(
                    item: item, now: now, isOpen: openDismissedID == item.id,
                    isAdded: dismissedAdded(item), logo: logo(item.merchant), unavailableReason: unavailableReason,
                    onToggle: {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            openDismissedID = openDismissedID == item.id ? nil : item.id
                        }
                    },
                    onAddAnyway: { actions.addAnyway(item) }
                )
            }
            if let toggle = isExpanded
                ? (group.items.count > MailFinderPresentation.notSubscriptionsShown ? "Show less" : nil)
                : MailFinderPresentation.showMore(total: group.items.count, shown: shown.count) {
                Button(toggle) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        if isExpanded {
                            expandedKinds.remove(group.kind)
                            // A row hidden again does not stay open out of sight.
                            let visible = group.items.prefix(MailFinderPresentation.notSubscriptionsShown).map(\.id)
                            if let open = openDismissedID, group.items.contains(where: { $0.id == open }),
                               !visible.contains(open) {
                                openDismissedID = nil
                            }
                        } else {
                            expandedKinds.insert(group.kind)
                        }
                    }
                }
                .buttonStyle(.plain)
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .frame(height: 26)
                .dsFocusRing(Capsule())
                .padding(.leading, 74)
                .padding(.top, 2)
                .accessibilityLabel("\(toggle), \(group.kind.title)")
            }
        }
    }

    /// A left-out merchant whose "Add anyway" stored a row that is still in the library.
    private func dismissedAdded(_ item: DismissedMerchant) -> Bool {
        guard let id = added[item.id] else { return false }
        return library.contains { $0.id == id }
    }

    private func groupHeader(_ group: FoldedGroup, title: String, count: String, first: Bool) -> some View {
        let isOpen = openGroups.contains(group)
        return VStack(spacing: 0) {
            if !first { FinderDivider() }
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    if isOpen { openGroups.remove(group) } else { openGroups.insert(group) }
                }
            } label: {
                HStack(spacing: 12) {
                    FinderChevron(isOpen: isOpen)
                    Text(title)
                        .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                        .foregroundStyle(DS.Palette.inkMuted)
                    Spacer()
                    Text(count).dsStyle(.data).foregroundStyle(DS.Palette.inkMuted)
                }
                .padding(.leading, 14)
                .padding(.trailing, 18)
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(FinderRowStyle())
            .focusEffectDisabled()
            .accessibilityLabel(count.isEmpty ? title : "\(title), \(count)")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        }
    }

    private func libraryRow(_ match: MailFinderPresentation.LibraryMatch) -> some View {
        let title = MailFinderPresentation.title(match.candidate)
        let price = MailFinderPresentation.price(match.candidate)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                CandidateTile(name: title.name, logo: logo(match.candidate.merchant), size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title.name).foregroundStyle(DS.Palette.ink)
                        if let product = title.product { Text(product).foregroundStyle(DS.Palette.inkMuted) }
                    }
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .lineLimit(1)
                    Text(match.matches.count == 1 ? "Matches \(match.matches[0].name)" : "\(match.matches.count) possible matches in your library")
                        .dsStyle(.labelSmall)
                        .foregroundStyle(DS.Palette.inkMuted)
                        .lineLimit(1)
                }
                Spacer()
                HStack(spacing: 4) {
                    HStack(spacing: 0) {
                        if price.flagged { Text("~").foregroundStyle(DS.Palette.warning) }
                        Text(price.amount)
                    }
                    Text(price.suffix).font(DSFonts.font(DSFonts.monoRegular, size: 11)).foregroundStyle(DS.Palette.inkDisabled)
                }
                .dsStyle(.data)
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(price.accessibility)
            }
            HStack(spacing: 8) {
                Spacer()
                OpenExistingButton(existing: match.matches, onOpen: actions.openExisting)
                Button("Add as separate…") { actions.add(match.candidate) }
                    .buttonStyle(DSSecondaryButtonStyle(height: 28))
                    .dsFocusRing(Capsule())
                    .accessibilityLabel("Add \(title.name) as a separate subscription")
            }
            .disabled(unavailableReason != nil)
            .help(unavailableReason ?? "")
            .accessibilityHint(unavailableReason ?? "")
        }
        .padding(.leading, 40)
        .padding(.trailing, 18)
        .padding(.vertical, 12)
        .finderRowHover()
    }
}
