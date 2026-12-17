import OboloCore
import OboloImport
import SwiftUI

/// Import › Results (Screens 71, 72 & 73): source summary card, inline search with substring
/// highlighting, Found / Already added / Not subscriptions sections, and bottom Add files / Done bar.
struct ImportResultsView: View {
    let model: Library
    let onAddFiles: () -> Void
    let onAddPhotos: () -> Void
    let onAppStoreScreenshots: () -> Void
    let onClose: () -> Void

    @State private var isSearching = false
    @State private var searchText = ""
    @State private var showAllAlreadyAdded = false
    @State private var showAllNotSubscriptions = false
    @State private var asksAddSource = false
    @State private var addedCountOffset: CGFloat = 0
    @State private var addedCountHighlighted = false
    @FocusState private var searchFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mailImport: MailImport { model.mailImport }
    private var finder: MailFinder { mailImport.finder }

    var body: some View {
        let library = mailImport.library(model)
        let groups = MailFinderPresentation.groups(
            finder.candidates, library: library, addedHere: Set(mailImport.added.values)
        )
        let orderedFound = MailFinderPresentation.ordered(groups.main) { candidate in
            let isAdded = MailFinderPresentation.addedSubscription(for: candidate, added: mailImport.added, library: library) != nil
            return MailFinderPresentation.sortsAsAdded(
                isAdded: isAdded, addedThisVisit: mailImport.addedThisVisit.contains(candidate.id)
            )
        }
        let orderedDismissed = MailFinderPresentation.notSubscriptionsOrdered(finder.dismissed)
        let query = isSearching ? MailFinderSearch.query(searchText) : nil

        let filteredFound = MailFinderSearch.filter(orderedFound, query: query) { candidate in
            let addedID = MailFinderPresentation.addedSubscription(for: candidate, added: mailImport.added, library: library)
            let category = addedID.flatMap { id in library.first { $0.id == id } }
                .flatMap { model.document.category(id: $0.categoryID)?.name }
            return MailFinderSearch.fields(candidate, category: category)
        }
        let filteredAlready = MailFinderSearch.filter(groups.inLibrary, query: query) { match in
            let category = match.matches.first.flatMap { model.document.category(id: $0.categoryID)?.name }
            return MailFinderSearch.fields(match.candidate, category: category)
        }
        let filteredDismissed = MailFinderSearch.filter(orderedDismissed, query: query) { item in
            MailFinderSearch.fields(item)
        }
        let totalHits = filteredFound.count + filteredAlready.count + filteredDismissed.count
        let addedCount = groups.main.filter {
            MailFinderPresentation.addedSubscription(for: $0, added: mailImport.added, library: library) != nil
        }.count
        let toCheck = MailFinderPresentation.toCheck(groups.main) {
            MailFinderPresentation.addedSubscription(for: $0, added: mailImport.added, library: library) != nil
        }

        VStack(spacing: 0) {
            ImportSheetHeader("Results", onLeading: onClose) {
                if !isSearching {
                    CircleButton(symbol: "magnifyingglass", label: "Search results", tint: DesignSystem.Palette.ink) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            isSearching = true
                        }
                        searchFocused = true
                    }
                    .accessibilityIdentifier("import-search-button")
                }
            }

            if isSearching {
                searchBar(totalHits: totalHits, query: query)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !isSearching {
                        if ImportSummary.showsSummaryCard(
                            modelAvailable: finder.modelAvailable,
                            hasMail: finder.hasMail
                        ) {
                            summaryCard(found: groups.main.count, toCheck: toCheck, added: addedCount)
                        }
                        interruptionNotice
                        fileNotices
                    }

                    if let noMatch = MailFinderSearch.noMatch(searchText, total: totalHits), isSearching {
                        emptySearchCard(title: noMatch)
                    } else {
                        if query == nil || !filteredFound.isEmpty {
                            foundSection(
                                candidates: filteredFound,
                                library: library,
                                query: query
                            )
                        }
                        if !filteredAlready.isEmpty {
                            alreadyAddedSection(matches: filteredAlready, query: query)
                        }
                        if !filteredDismissed.isEmpty {
                            notSubscriptionsSection(items: filteredDismissed, query: query)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)

            if !isSearching {
                bottomBar
            }
        }
        .background(DesignSystem.Palette.bg100)
        .confirmationDialog("Add files", isPresented: $asksAddSource, titleVisibility: .visible) {
            Button("Choose files…") { onAddFiles() }
            Button("Choose from Photos…") { onAddPhotos() }
            Button("App Store screenshots…") { onAppStoreScreenshots() }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: model.importRouter.addedBumpTick) {
            guard model.importRouter.addedBumpTick > 0, !reduceMotion else { return }
            addedCountHighlighted = true
            withAnimation(.easeOut(duration: 0.14)) { addedCountOffset = -3 }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) { addedCountOffset = 0 }
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.45)) { addedCountHighlighted = false }
        }
    }

    // MARK: - Search Bar (Screen 73)

    private func searchBar(totalHits: Int, query: String?) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                TextField(
                    "",
                    text: $searchText,
                    prompt: Text(verbatim: "Search names, categories, emails").foregroundStyle(DesignSystem.Palette.inkDisabled)
                )
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .tint(DesignSystem.Palette.accent)
                .submitLabel(.search)
                .focused($searchFocused)
                .accessibilityIdentifier("import-search-field")

                if let query {
                    let countText = MailFinderSearch.hitCount(totalHits, query: query)
                    Text(verbatim: countText)
                        .font(DesignSystem.font(.mono, 11.5))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .fixedSize()
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DesignSystem.Palette.bg200))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DesignSystem.Palette.line, lineWidth: 1))

            Button("Cancel") {
                searchFocused = false
                searchText = ""
                withAnimation(.easeOut(duration: 0.18)) {
                    isSearching = false
                }
            }
            .font(DesignSystem.font(.sans, 15))
            .foregroundStyle(DesignSystem.Palette.ink)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: - Summary Card (Screens 71 & 76)

    private func summaryCard(found: Int, toCheck: Int, added: Int) -> some View {
        let progress = mailImport.progress(at: model.now())
        let title = ImportSummary.title(hasMail: finder.hasMail, filesRead: finder.filesRead)
        let duration = ImportSummary.durationText(elapsed: progress.elapsed)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                summaryCaption(
                    progress: progress,
                    found: found,
                    toCheck: toCheck,
                    added: added,
                    duration: duration
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("New scan") {
                mailImport.showStart()
            }
            .buttonStyle(FormPillStyle(height: 30))
            .fixedSize()
            .accessibilityIdentifier("import-new-scan")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .phoneCard()
    }

    private func summaryCaption(
        progress: MailFinderPresentation.Progress,
        found: Int,
        toCheck: Int,
        added: Int,
        duration: String?
    ) -> some View {
        HStack(spacing: 0) {
            if toCheck > 0 {
                Text(verbatim: "\(toCheck) to check")
                    .foregroundStyle(DesignSystem.Palette.warning)
                    .layoutPriority(2)
                if added > 0 || duration != nil {
                    Text(verbatim: " · ")
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .layoutPriority(2)
                }
            }
            if added > 0 {
                Text(verbatim: "\(added) added")
                    .foregroundStyle(addedCountHighlighted ? DesignSystem.Palette.positive : DesignSystem.Palette.inkMuted)
                    .offset(y: addedCountOffset)
                    .layoutPriority(1)
                if duration != nil {
                    Text(verbatim: " · ")
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .layoutPriority(1)
                }
            }
            if toCheck == 0 && added == 0 {
                if found > 0 {
                    Text(verbatim: "\(found) found")
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .layoutPriority(1)
                    if let duration {
                        Text(verbatim: " · \(duration)")
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                    }
                } else {
                    Text(verbatim: MailFinderPresentation.status(progress, found: found, toCheck: toCheck, added: added))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                }
            } else if let duration {
                Text(verbatim: duration)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
            }
        }
        .font(DesignSystem.font(.mono, 12))
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var interruptionNotice: some View {
        let progress = mailImport.progress(at: model.now())
        if let interruption = MailFinderPresentation.interruption(progress) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: interruption.title)
                    .font(DesignSystem.font(.sansMedium, 14))
                    .foregroundStyle(DesignSystem.Palette.warning)
                ForEach(interruption.lines, id: \.self) { line in
                    Text(verbatim: line)
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineSpacing(2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .phoneCard()
        }
    }

    @ViewBuilder
    private var fileNotices: some View {
        let notices = MailFinderPresentation.fileNotices(finder.files, leftOut: finder.filesLeftOut)
        if !notices.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notices, id: \.self) { note in
                    Text(verbatim: note)
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineSpacing(2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .phoneCard()
        }
    }

    // MARK: - Sections

    private func foundSection(
        candidates: [SubscriptionCandidate],
        library: [Subscription],
        query: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Found · \(candidates.count)")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                if candidates.isEmpty {
                    Text(verbatim: MailFinderPresentation.emptyList(finished: finder.phase == .finished, mail: finder.hasMail))
                        .font(DesignSystem.font(.sans, 14))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(candidates) { candidate in
                        let addedID = MailFinderPresentation.addedSubscription(
                            for: candidate, added: mailImport.added, library: library
                        )
                        let stored = addedID.flatMap { id in library.first { $0.id == id } }
                        let title = MailFinderPresentation.title(candidate)
                        ImportCandidateRow(
                            candidate: candidate,
                            stored: stored,
                            category: stored.flatMap { model.document.category(id: $0.categoryID) },
                            logo: mailImport.logoImages(for: mailImport.resolvedDomain(for: candidate.merchant, product: candidate.product)),
                            now: model.now(),
                            action: MailFinderPresentation.action(isAdded: addedID != nil),
                            unavailable: mailImport.unavailableReason(model) != nil,
                            nameHighlight: MailFinderSearch.highlight(title.name, query: query),
                            isCelebrating: model.importRouter.celebratingCandidateID == candidate.id,
                            celebrationTick: model.importRouter.addedBumpTick,
                            onTap: {
                                if let stored {
                                    mailImport.openExisting(stored, model: model)
                                } else {
                                    mailImport.add(candidate, model: model)
                                }
                            },
                            onAdd: { mailImport.add(candidate, model: model) }
                        )
                    }
                }
            }
        }
    }

    private func alreadyAddedSection(matches: [MailFinderPresentation.LibraryMatch], query: String?) -> some View {
        let shownCount = query != nil
            ? matches.count
            : MailFinderPresentation.shownRows(.alreadyAdded, total: matches.count, expanded: showAllAlreadyAdded)
        let visible = Array(matches.prefix(shownCount))
        let moreText = query == nil ? MailFinderPresentation.showMore(total: matches.count, shown: shownCount) : nil

        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Already added · \(matches.count)")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                ForEach(visible) { match in
                    let stored = match.matches.first
                    let title = MailFinderPresentation.title(match.candidate)
                    let category = stored.flatMap { model.document.category(id: $0.categoryID) }
                    let meta = MailFinderPresentation.alreadyAddedMeta(
                        match.candidate, category: category?.name, now: model.now(), locale: locale
                    )
                    let price = ImportMoney.price(match.candidate, locale: locale)
                    ImportRowShell(
                        name: title.name,
                        product: title.product,
                        stored: stored,
                        logo: mailImport.logoImages(for: mailImport.resolvedDomain(for: match.candidate.merchant, product: match.candidate.product)),
                        hue: category?.tint,
                        meta: meta,
                        price: price,
                        nameHighlight: MailFinderSearch.highlight(title.name, query: query),
                        onTap: {
                            if let stored {
                                mailImport.openExisting(stored, model: model)
                            }
                        }
                    ) {
                        Button("Open") {
                            if let stored {
                                mailImport.openExisting(stored, model: model)
                            }
                        }
                        .buttonStyle(FormPillStyle(height: 30))
                        .disabled(stored == nil || mailImport.unavailableReason(model) != nil)
                    }
                }

                if let moreText {
                    showMoreRow(moreText) {
                        withAnimation(.easeOut(duration: 0.2)) { showAllAlreadyAdded = true }
                    }
                }
            }
        }
    }

    private func notSubscriptionsSection(items: [DismissedMerchant], query: String?) -> some View {
        let shownCount = query != nil
            ? items.count
            : MailFinderPresentation.shownRows(.notSubscriptions, total: items.count, expanded: showAllNotSubscriptions)
        let visible = Array(items.prefix(shownCount))
        let moreText = query == nil ? MailFinderPresentation.showMore(total: items.count, shown: shownCount) : nil

        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Not subscriptions · \(items.count)")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                ForEach(visible) { item in
                    let meta = MailFinderPresentation.dismissedMeta(item, now: model.now(), locale: locale)
                    let price = ImportMoney.dismissedPrice(item, locale: locale)
                    ImportRowShell(
                        name: item.merchant.name,
                        logo: mailImport.logoImages(for: mailImport.resolvedDomain(for: item.merchant)),
                        neutralMarker: true,
                        meta: meta,
                        price: price,
                        nameHighlight: MailFinderSearch.highlight(item.merchant.name, query: query),
                        onTap: { mailImport.addAnyway(item, model: model) }
                    ) {
                        Button("Add") {
                            mailImport.addAnyway(item, model: model)
                        }
                        .buttonStyle(FormPillStyle(height: 30))
                        .disabled(mailImport.unavailableReason(model) != nil)
                    }
                }

                if let moreText {
                    showMoreRow(moreText) {
                        withAnimation(.easeOut(duration: 0.2)) { showAllNotSubscriptions = true }
                    }
                }
            }
        }
    }

    private func showMoreRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: title)
                    .font(DesignSystem.font(.sans, 14))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func emptySearchCard(title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(DesignSystem.font(.sansMedium, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
            Text(verbatim: MailFinderSearch.noMatchHint)
                .font(DesignSystem.font(.sans, 13))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .lineSpacing(2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .phoneCard()
    }

    // MARK: - Bottom Bar (Screens 71 & 72)

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(DesignSystem.Palette.line).frame(height: 1)
            HStack(spacing: 12) {
                Button("Add files…") {
                    asksAddSource = true
                }
                .buttonStyle(AppButtonStyle(isPrimary: false))
                .disabled(!mailImport.canChooseFiles)
                .accessibilityIdentifier("import-add-files")

                Button("Done", action: onClose)
                    .buttonStyle(AppButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("import-done")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .background(DesignSystem.Palette.bg100)
    }
}

// MARK: - Reusable Candidate Row

struct ImportCandidateRow: View {
    let candidate: SubscriptionCandidate
    let stored: Subscription?
    let category: OboloCore.Category?
    let logo: (logo: UIImage, dark: UIImage?)?
    let now: Date
    let action: MailFinderPresentation.RowAction
    let unavailable: Bool
    var nameHighlight: Range<String.Index>? = nil
    var isCelebrating = false
    var celebrationTick = 0
    let onTap: () -> Void
    let onAdd: () -> Void

    @State private var flashOpacity: Double = 0
    @State private var badgeScale: CGFloat = 1
    @State private var badgeOpacity: Double = 1
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let title = MailFinderPresentation.title(candidate)
        let state = MailFinderPresentation.rowState(candidate, isAdded: action == .added)
        let meta = MailFinderPresentation.metaLine(
            candidate, state: state, category: category?.name, now: now, locale: locale
        )
        let price = ImportMoney.price(candidate, locale: locale)

        ImportRowShell(
            name: title.name,
            product: title.product,
            stored: action == .added ? stored : nil,
            logo: logo,
            hue: category?.tint,
            meta: meta,
            price: price,
            nameHighlight: nameHighlight,
            onTap: onTap
        ) {
            switch action {
            case .add:
                Button("Add", action: onAdd)
                    .buttonStyle(FormPillStyle(height: 30))
                    .disabled(unavailable)
            case .added:
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: "Added")
                }
                .font(DesignSystem.font(.monoMedium, 11))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(DesignSystem.Palette.positive)
                .frame(minHeight: 30)
                .scaleEffect(badgeScale, anchor: .trailing)
                .opacity(badgeOpacity)
            }
        }
        .background(DesignSystem.Palette.positive.opacity(flashOpacity))
        .task(id: isCelebrating ? celebrationTick : 0) {
            guard isCelebrating, celebrationTick > 0, action == .added, !reduceMotion else { return }
            badgeScale = 0.55
            badgeOpacity = 0
            flashOpacity = 0
            withAnimation(.spring(response: 0.36, dampingFraction: 0.58)) {
                badgeScale = 1
                badgeOpacity = 1
            }
            withAnimation(.easeOut(duration: 0.22)) {
                flashOpacity = 0.16
            }
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 1.5)) {
                flashOpacity = 0
            }
        }
    }
}

struct ImportRowShell<ActionView: View>: View {
    let name: String
    var product: String? = nil
    var stored: Subscription? = nil
    var logo: (logo: UIImage, dark: UIImage?)? = nil
    var hue: CategoryHue? = nil
    var neutralMarker = false
    let meta: MailFinderPresentation.MetaLine
    let price: MailFinderPresentation.PriceText
    var nameHighlight: Range<String.Index>? = nil
    let onTap: () -> Void
    @ViewBuilder let action: () -> ActionView

    var body: some View {
        HStack(spacing: 11) {
            Button(action: onTap) {
                HStack(spacing: 11) {
                    ImportMerchantTile(name: name, stored: stored, logo: logo, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(Self.marked(name, nameHighlight))
                                .foregroundStyle(DesignSystem.Palette.ink)
                            if let product {
                                Text(verbatim: product)
                                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                            }
                        }
                        .font(DesignSystem.font(.sansMedium, 15))
                        .lineLimit(1)

                        HStack(spacing: 6) {
                            ImportCategoryMarker(hue: hue, neutral: neutralMarker)
                            if let warning = meta.warning {
                                Text(verbatim: warning)
                                    .foregroundStyle(DesignSystem.Palette.warning)
                            } else if !meta.info.isEmpty {
                                Text(verbatim: meta.info)
                                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                            } else if let category = meta.category {
                                Text(verbatim: category)
                                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                            }
                        }
                        .font(DesignSystem.font(.mono, 11.5))
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        if price.flagged {
                            Text(verbatim: "~")
                                .foregroundStyle(DesignSystem.Palette.warning)
                        }
                        Text(verbatim: price.amount)
                            .foregroundStyle(DesignSystem.Palette.ink)
                        if !price.suffix.isEmpty {
                            Text(verbatim: price.suffix)
                                .font(DesignSystem.font(.mono, 11))
                                .foregroundStyle(DesignSystem.Palette.inkDisabled)
                        }
                    }
                    .font(DesignSystem.font(.mono, 13.5))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            action()
                .frame(minWidth: 58, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 64)
    }

    private static func marked(_ name: String, _ range: Range<String.Index>?) -> AttributedString {
        var text = AttributedString(name)
        if let range, let marked = Range<AttributedString.Index>(range, in: text) {
            text[marked].backgroundColor = DesignSystem.Palette.accentTint
        }
        return text
    }
}
