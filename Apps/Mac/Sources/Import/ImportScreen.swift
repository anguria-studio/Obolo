import SwiftUI
import OboloCore
import OboloImport

/// The Import screen inside the main window, in place of the panel and the bottom bar while
/// `AppModel.isShowingImport`: the Start screen until a scan has begun, then the scan and its
/// results. The top bar's "‹ Home" and centred "IMPORT" come from `WindowToolbar`.
///
/// Everything it shows lives in `AppModel.mailImport`, so going back to Home and returning
/// shows the same running scan or results.
struct ImportScreen: View {
    let model: AppModel

    private var mailImport: MailImport { model.mailImport }
    private var finder: MailFinder { mailImport.finder }
    /// The window is the active one: with Import showing, the user is looking at it.
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if mailImport.page == .account {
                EmailAccountFooter(mailImport: mailImport)
            } else {
                ImportFooter(model: model)
            }
        }
        // Observe the preference too, so opting in can populate existing results.
        .onChange(of: model.allowsImportLogoRequests ? mailImport.logoRequests(model) : nil, initial: true) { _, requests in
            if requests != nil { mailImport.fetchLogos(model) }
        }
        .onChange(of: model.allowsImportLogoRequests ? mailImport.accountLogoRequests(done: mailImport.accountLogos.held) : nil,
                  initial: true) { _, requests in
            if requests != nil { mailImport.fetchAccountLogos(model) }
        }
        // Looked at, a scan's results are seen: the bottom bar's done chip goes. On appear,
        // and when the window comes forward again (un-minimised, uncovered, the app back in
        // front) with Import still showing; also when a scan ends while it is in front.
        .onAppear {
            mailImport.importShown(windowActive: appearsActive)
            // The service list's logos, fetched ahead once per launch from here or the New sheet.
            mailImport.startServiceLogos(model)
        }
        // Leaving Import: results come back over Start, and a typed password is forgotten.
        .onDisappear { mailImport.importHidden() }
        .onChange(of: appearsActive) { _, active in mailImport.importShown(windowActive: active) }
        .onChange(of: mailImport.unseen) { _, _ in mailImport.importShown(windowActive: appearsActive) }
        .accessibilityIdentifier("import")
    }

    @ViewBuilder
    private var content: some View {
        switch mailImport.page {
        case .start:
            ImportStartView(mailImport: mailImport)
        case .account:
            EmailAccountView(mailImport: mailImport)
        case .results:
            MailFinderResultsView(
                finder: finder, library: mailImport.library(model), added: mailImport.added,
                addedThisVisit: mailImport.addedThisVisit,
                unavailableReason: mailImport.unavailableReason(model),
                logo: { mailImport.logoImages(for: mailImport.resolvedDomain(for: $0)) },
                sourceTile: mailImport.sourceTile,
                sourceLogo: mailImport.accountLogos.images(for: mailImport.sourceLogoDomain),
                storedEnd: mailImport.storedEnd,
                gmailLinks: mailImport.gmailLinks,
                category: { model.category($0.categoryID) },
                actions: MailFinderActions(
                    add: { mailImport.add($0, model: model) },
                    addAnyway: { mailImport.addAnyway($0, model: model) },
                    openExisting: { mailImport.openExisting($0, model: model) },
                    overrideExisting: { mailImport.overrideExisting($0, with: $1, model: model) },
                    newScan: { mailImport.showStart() }
                )
            )
        }
    }
}

/// Import's 60pt footer: what was read on the left, on one line, then Add files… on the
/// results, and Done on the right, "Run in background" while a scan reads: leaving Import
/// never stops it.
private struct ImportFooter: View {
    let model: AppModel

    private var finder: MailFinder { model.mailImport.finder }
    private var onResults: Bool { model.mailImport.page == .results }

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                footerLine(MailFinderPresentation.footer(model.mailImport.progress(at: context.date)))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(onResults ? 1 : 0)
            if onResults {
                Button {
                    model.mailImport.chooseFiles()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 12, weight: .regular))
                        Text("Add files…")
                    }
                }
                .buttonStyle(DSSecondaryButtonStyle())
                .dsFocusRing(Capsule())
                .disabled(!model.mailImport.canChooseFiles)
                .help(model.mailImport.chooseFilesUnavailableReason ?? MailFinderPresentation.filesHelp)
                .accessibilityIdentifier("import.addFiles")
            }
            Button(MailFinderPresentation.doneLabel(finder.phase)) { model.closeImport() }
                .buttonStyle(DSSecondaryButtonStyle())
                .dsFocusRing(Capsule())
                .accessibilityIdentifier("import.done")
        }
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .frame(height: DS.Size.bottomBar)
    }

    private func footerLine(_ text: String) -> some View {
        Text(text)
            .dsStyle(.label)
            .font(DSFonts.font(DSFonts.monoMedium, size: 11))
            .foregroundStyle(DS.Palette.inkMuted)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// What Import does for the main window whichever screen is on: it learns which row the
/// New subscription sheet stored for a suggestion, and lets go of an Add whose sheet was
/// cancelled.
struct ImportWiring: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content.onChange(of: model.activeSheet?.id) { _, sheet in
            model.mailImport.sheetChanged(to: sheet)
        }
    }
}
