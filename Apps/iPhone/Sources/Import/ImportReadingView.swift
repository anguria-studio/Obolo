import OboloCore
import OboloImport
import SwiftUI

/// Import › Reading (Screens 67 & 70): live source progress card with segmented tick bar,
/// elapsed timer, live "Found so far" rows that can be added immediately while scanning,
/// and Stop.
struct ImportReadingView: View {
    let model: Library
    let onClose: () -> Void

    @Environment(\.locale) private var locale

    private var mailImport: MailImport { model.mailImport }
    private var finder: MailFinder { mailImport.finder }

    var body: some View {
        let library = mailImport.library(model)
        let groups = MailFinderPresentation.groups(
            finder.candidates, library: library, addedHere: Set(mailImport.added.values)
        )
        let ordered = MailFinderPresentation.ordered(groups.main) { candidate in
            let isAdded = MailFinderPresentation.addedSubscription(for: candidate, added: mailImport.added, library: library) != nil
            return MailFinderPresentation.sortsAsAdded(
                isAdded: isAdded, addedThisVisit: mailImport.addedThisVisit.contains(candidate.id)
            )
        }
        let addedCount = groups.main.filter {
            MailFinderPresentation.addedSubscription(for: $0, added: mailImport.added, library: library) != nil
        }.count
        let toCheck = MailFinderPresentation.toCheck(groups.main) {
            MailFinderPresentation.addedSubscription(for: $0, added: mailImport.added, library: library) != nil
        }

        VStack(spacing: 0) {
            ImportSheetHeader("Import", onLeading: onClose)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let progress = mailImport.progress(at: context.date)
                        sourceCard(progress: progress, found: groups.main.count, toCheck: toCheck, added: addedCount)
                    }

                    foundSoFarSection(ordered: ordered, library: library)

                    Text(verbatim: helperNote)
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineSpacing(2)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }

            VStack(spacing: 0) {
                Rectangle().fill(DesignSystem.Palette.line).frame(height: 1)
                Button("Stop") {
                    finder.cancel()
                }
                .buttonStyle(AppButtonStyle(isPrimary: false))
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .accessibilityIdentifier("import-stop")
            }
            .background(DesignSystem.Palette.bg100)
        }
        .background(DesignSystem.Palette.bg100)
    }

    private func sourceCard(
        progress: MailFinderPresentation.Progress,
        found: Int,
        toCheck: Int,
        added: Int
    ) -> some View {
        let readingFile = finder.fileReading.flatMap {
            MailFinderPresentation.readingSource(names: finder.fileReadingNames, done: $0.done)
        }
        let title: String
        let tile: ImportSourceTile.Kind
        if let readingFile {
            title = readingFile.name
            switch MailFinderPresentation.readingKind(readingFile.name) {
            case .csv: tile = .fileBadge("CSV")
            case .pdf: tile = .fileBadge("PDF")
            case .image: tile = .fileBadge("IMG")
            case nil: tile = .document
            }
        } else {
            let source = MailFinderPresentation.sourceTitle(
                addresses: finder.scanAccounts.map(\.account.name),
                files: finder.filesRead,
                mail: finder.hasMail,
                skippedAccounts: finder.skippedAccounts.count,
                now: model.now(),
                locale: locale
            )
            title = source.detail.isEmpty ? source.name : "\(source.name) \(source.detail)"
            tile = sourceTileKind
        }

        let status = MailFinderPresentation.status(progress, found: found, toCheck: toCheck, added: added)
        let startedAt = finder.fileReading != nil ? finder.fileReadStartedAt : finder.runStartedAt

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ImportSourceTile(kind: tile, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(DesignSystem.font(.sansMedium, 15))
                        .foregroundStyle(DesignSystem.Palette.ink)
                        .lineLimit(1)
                    Text(verbatim: status)
                        .font(DesignSystem.font(.mono, 11.5))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: MailFinderPresentation.clock(progress.elapsed))
                    .font(DesignSystem.font(.mono, 14))
                    .monospacedDigit()
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
            }

            ImportTickBar(progress: progress, startedAt: startedAt)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .phoneCard()
    }

    private var sourceTileKind: ImportSourceTile.Kind {
        switch mailImport.sourceTile {
        case .logo(let domain):
            let logo = mailImport.accountLogos.images(for: domain)
            let mark = EmailSetupPresentation.mark(mailImport.sourceProviders.first.flatMap { $0 }.map(EmailProvider.with))
            return .provider(name: mark, logo: logo)
        case .envelope:
            return .envelope
        case .files:
            return .document
        }
    }

    private func foundSoFarSection(ordered: [SubscriptionCandidate], library: [Subscription]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: ordered.isEmpty ? "Found so far" : "Found so far · \(ordered.count)")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                ForEach(ordered) { candidate in
                    let addedID = MailFinderPresentation.addedSubscription(
                        for: candidate, added: mailImport.added, library: library
                    )
                    let stored = addedID.flatMap { id in library.first { $0.id == id } }
                    ImportCandidateRow(
                        candidate: candidate,
                        stored: stored,
                        category: stored.flatMap { model.document.category(id: $0.categoryID) },
                        logo: mailImport.logoImages(for: mailImport.resolvedDomain(for: candidate.merchant, product: candidate.product)),
                        now: model.now(),
                        action: MailFinderPresentation.action(isAdded: addedID != nil),
                        unavailable: mailImport.unavailableReason(model) != nil,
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

                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(DesignSystem.Palette.inkMuted)
                    Text(verbatim: "Looking for more…")
                        .font(DesignSystem.font(.sans, 14))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            }
        }
    }

    private var helperNote: String {
        if let reading = finder.fileReading, reading.total <= 1 {
            return "A statement has no page count to measure, so the ticks sweep until it’s read. Add any row as soon as it appears."
        }
        return "You can close this sheet and keep using Obolo while it reads, or add any row now."
    }
}
