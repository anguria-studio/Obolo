import AppKit
import SwiftUI
import OboloCore

/// What the results screen asks its owner to do.
struct MailFinderActions {
    /// Opens the add dialog in the main window, prefilled from the suggestion.
    var add: (SubscriptionCandidate) -> Void
    var openExisting: (Subscription) -> Void
}

/// Steps 2 to 4: the scan in progress and its results, one screen. The header names the
/// source and the state, the list fills in as suggestions are found, and the footer says
/// what was read and holds the explanations and the diagnostics.
struct MailFinderResultsView: View {
    let finder: MailFinder
    let library: [Subscription]
    /// Candidate id → the row this window added for it.
    let added: [String: Subscription.ID]
    /// Why Add and Open existing are off (library loading, a dialog open), or nil.
    let unavailableReason: String?
    /// The logo fetched for a suggestion, if any.
    let logo: (MerchantIdentity) -> (logo: NSImage, dark: NSImage?)?
    let actions: MailFinderActions

    @State private var openID: String?
    @State private var openGroups: Set<FoldedGroup> = []
    @State private var showsExplanation = false
    @State private var showsDiagnostics = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum FoldedGroup: Hashable { case inLibrary, dismissed, skipped }

    private var progress: MailFinderPresentation.Progress {
        MailFinderPresentation.Progress(
            state: state, total: finder.total, checked: finder.checked, inferred: finder.inferred, planned: finder.readsPlanned,
            remainingSeries: finder.remainingSeries, skipped: finder.skipped, elapsed: finder.elapsed(at: Date()),
            modelAvailable: finder.modelAvailable
        )
    }

    private var state: MailFinderPresentation.ScanState {
        switch finder.phase {
        case .scanning: .scanning
        case .stopped: .stopped
        case .incomplete: finder.gmailNeedsReconnect ? .needsReconnect : finder.gmailCanResume ? .paused : .incomplete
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
        VStack(spacing: 0) {
            header(found: groups.main.count,
                   toCheck: MailFinderPresentation.toCheck(groups.main) { actionsByID[$0.id] == .added },
                   added: actionsByID.values.filter { $0 == .added }.count)
            if finder.phase == .scanning { progressArea }
            ScrollView(.vertical) {
                VStack(spacing: 8) {
                    if let interruption = MailFinderPresentation.interruption(progress) { interruptionCard(interruption) }
                    listCard(groups.main, actions: actionsByID)
                    secondaryCard(groups.inLibrary)
                    if finder.unavailableFolders > 0 {
                        notice("Some folders were unavailable in Apple Mail. You can refresh after Mail finishes syncing.")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
            footer
        }
    }

    // MARK: Header

    private func header(found: Int, toCheck: Int, added: Int) -> some View {
        HStack(spacing: 12) {
            MailSourceTile(isGmail: finder.gmailAddress != nil, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                sourceTitle
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .lineLimit(1)
                Text(MailFinderPresentation.status(progress, found: found, toCheck: toCheck, added: added))
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            topButton
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var sourceTitle: some View {
        if let address = finder.gmailAddress {
            Text("Gmail \(Text("· \(address)").foregroundStyle(DS.Palette.inkMuted))").foregroundStyle(DS.Palette.ink)
        } else {
            let label = finder.mailboxes.count == 1 ? finder.mailboxes[0].label : "\(finder.mailboxes.count) mailboxes"
            Text("Apple Mail \(Text("· \(label)").foregroundStyle(DS.Palette.inkMuted))").foregroundStyle(DS.Palette.ink)
                .help(finder.mailboxes.map { $0.path.joined(separator: " / ") }.joined(separator: "\n"))
        }
    }

    @ViewBuilder
    private var topButton: some View {
        switch state {
        case .scanning:
            Button("Stop") { finder.cancel() }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Stop scan")
        case .needsReconnect:
            Button("Reconnect Gmail") { finder.connectGmail() }
                .buttonStyle(DSPrimaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
        case .paused:
            Button("Resume scan") { finder.resumeGmail() }
                .buttonStyle(DSPrimaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
        case .finished, .stopped, .incomplete:
            if finder.gmailCanResume {
                Button("Resume scan") { finder.resumeGmail() }
                    .buttonStyle(DSPrimaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
            } else {
                Button("New scan") { finder.newScan() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
            }
        }
    }

    // MARK: Progress

    private var progressArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            FinderTickBar(lit: MailFinderPresentation.litTicks(progress))
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let detail = MailFinderPresentation.detailLine(progress, detail: finder.detail,
                                                                       hasSuggestions: !finder.candidates.isEmpty) {
                        Text(detail)
                            .dsStyle(.bodySmall)
                            .foregroundStyle(DS.Palette.inkMuted)
                            .lineLimit(1)
                    }
                    if let seconds = finder.gmailCooldown {
                        Text("Gmail asked Obolo to slow down · retrying in \(seconds) s")
                            .dsStyle(.bodySmall)
                            .foregroundStyle(DS.Palette.warning)
                    }
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(MailFinderPresentation.clock(finder.elapsed(at: context.date)))
                        .dsStyle(.column)
                        .foregroundStyle(DS.Palette.inkMuted)
                        .accessibilityLabel("Elapsed \(MailFinderPresentation.duration(finder.elapsed(at: context.date)))")
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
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
                MailFinderRow(
                    candidate: candidate, action: rowActions[candidate.id] ?? .add, now: now,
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
            Text(finder.phase == .finished ? "No new subscriptions in the messages checked." : "No suggestions from the messages read.")
                .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                .foregroundStyle(DS.Palette.ink)
            if finder.phase == .finished && finder.gmailAddress == nil && finder.subjectCount == 0 {
                Text("If you just added Gmail, wait for the inbox to sync in Apple Mail, then choose New scan.")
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
                if state == .paused || state == .needsReconnect || finder.gmailCanResume {
                    Button("New scan") { finder.newScan() }
                        .buttonStyle(DSSecondaryButtonStyle(height: 28))
                        .dsFocusRing(Capsule())
                }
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

    // MARK: Already in Obolo, not subscriptions, skipped

    @ViewBuilder
    private func secondaryCard(_ inLibrary: [MailFinderPresentation.LibraryMatch]) -> some View {
        let hasLibrary = !inLibrary.isEmpty
        let hasDismissed = !finder.dismissed.isEmpty
        let hasSkipped = finder.skipped > 0
        if hasLibrary || hasDismissed || hasSkipped {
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
                        ForEach(finder.dismissed) { item in
                            FinderDivider().padding(.leading, 40)
                            dismissedRow(item)
                        }
                    }
                }
                if hasSkipped {
                    groupHeader(.skipped, title: MailFinderPresentation.skipped(finder.skipped), count: "", first: !hasLibrary && !hasDismissed)
                    if openGroups.contains(.skipped) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(finder.skipReasons.keys.sorted(), id: \.self) { reason in
                                HStack {
                                    Text(reason)
                                    Spacer()
                                    Text("\(finder.skipReasons[reason, default: 0])").dsStyle(.column)
                                }
                            }
                        }
                        .dsStyle(.bodySmall)
                        .foregroundStyle(DS.Palette.inkMuted)
                        .textSelection(.enabled)
                        .padding(.leading, 40)
                        .padding(.trailing, 18)
                        .padding(.bottom, 14)
                    }
                }
            }
            .dsPanel()
        }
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
                    if price.flagged { Text("~").foregroundStyle(DS.Palette.warning) }
                    Text(price.amount)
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

    private func dismissedRow(_ item: DismissedMerchant) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                CandidateTile(name: item.merchant.name, logo: logo(item.merchant), size: 22)
                Text(item.merchant.name)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                    .lineLimit(1)
                Spacer()
                Text(MailFinderPresentation.reason(item.reason))
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
            }
            Text(item.basis)
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Text(MailFinderPresentation.emails(item.evidence.count))
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkDisabled)
                Spacer()
                if let newest = item.evidence.max(by: { $0.date < $1.date }), let url = newest.sourceURL {
                    ViewMailLink(url: url, subject: newest.subject, title: "View newest")
                }
            }
        }
        .padding(.leading, 40)
        .padding(.trailing, 18)
        .padding(.vertical, 12)
        .finderRowHover()
        .accessibilityElement(children: .contain)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(MailFinderPresentation.footer(progress))
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("What Obolo looks for") { showsExplanation.toggle() }
                .buttonStyle(.plain)
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .dsFocusRing(Capsule())
                .popover(isPresented: $showsExplanation, arrowEdge: .top) { explanation }
            Button("Diagnostics") { showsDiagnostics.toggle() }
                .buttonStyle(.plain)
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .dsFocusRing(Capsule())
                .popover(isPresented: $showsDiagnostics, arrowEdge: .top) {
                    MailFinderDiagnostics(finder: finder)
                }
        }
        .padding(.horizontal, 22)
        .frame(height: 44)
        .overlay(alignment: .top) { FinderDivider() }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What Obolo looks for").dsStyle(.heading).foregroundStyle(DS.Palette.ink)
            Text(MailFinderPresentation.scope(gmail: finder.gmailAddress != nil))
            if finder.gmailAddress == nil, !finder.dateRange.isEmpty { Text(finder.dateRange) }
            Text("Obolo lists billing messages, reads their headers and groups similar messages from one sender. It opens a sample of each group on this Mac, including readable PDFs, and applies what it found to the rest. A subscription is suggested from each merchant’s whole history: regular charges, stated terms, cancellations and refunds. Open a suggestion to see the emails behind it.")
            if !finder.modelAvailable {
                Text("Apple Intelligence is unavailable. Receipts and membership terms that Obolo can read with rules are still included.")
            }
        }
        .dsStyle(.bodySmall)
        .foregroundStyle(DS.Palette.inkMuted)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .frame(width: 380, alignment: .leading)
        .dsPopoverPanel(padding: 16)
    }
}

/// Today's report controls, one click from the footer after every scan.
struct MailFinderDiagnostics: View {
    let finder: MailFinder

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Diagnostics").dsStyle(.heading).foregroundStyle(DS.Palette.ink)
            Text("Each scan writes a report inside the app. To open it elsewhere, also save reports to a folder you choose. Reports include senders, subjects and amounts from the messages checked, and stay on this Mac.")
                .foregroundStyle(DS.Palette.inkMuted)
            if finder.isDemo {
                Text("Demo data: no report is written.").foregroundStyle(DS.Palette.warning)
            } else if !finder.hasReport {
                Text("The report is written when the scan ends.").foregroundStyle(DS.Palette.inkMuted)
            }
            if let folder = finder.reportFolder {
                Text("Saving reports to \(folder.path)").foregroundStyle(DS.Palette.ink).textSelection(.enabled)
                HStack {
                    Button("Save this report…") { finder.saveCurrentReport() }.disabled(!finder.hasReport)
                    Button("Change folder…") { chooseReportFolder() }
                    Button("Stop saving reports") { finder.stopSavingReports() }
                }
            } else {
                HStack {
                    Button("Choose report folder…") { chooseReportFolder() }
                    Button("Save this report…") { if chooseReportFolder() { finder.saveCurrentReport() } }
                        .disabled(!finder.hasReport)
                }
            }
            if let notice = finder.reportNotice {
                Text(notice).foregroundStyle(DS.Palette.inkMuted).textSelection(.enabled)
            }
        }
        .dsStyle(.bodySmall)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(finder.isDemo)
        .frame(width: 400, alignment: .leading)
        .dsPopoverPanel(padding: 16)
    }

    /// Asks for a folder and remembers it. False when the user cancelled or it could not be kept.
    @discardableResult
    private func chooseReportFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder for scan reports."
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return finder.setReportFolder(url)
    }
}
