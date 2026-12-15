import SwiftUI
import OboloCore
import OboloImport

/// Import's Start screen: what Import does, and its two sources: email, with the saved
/// accounts and an address field to add one, and files the user chooses, with Choose files….
/// Scan reads every saved account together; Set up opens the Email account screen for the
/// address typed. Chosen files are read at once, and Import shows them reading.
struct ImportStartView: View {
    let mailImport: MailImport
    @State private var showsExplanation = false

    private var finder: MailFinder { mailImport.finder }
    private var setup: EmailSetup { mailImport.setup }

    var body: some View {
        // Scrolls only when the text is larger than the window; otherwise fills it, with
        // the privacy note at the bottom.
        GeometryReader { proxy in
            ScrollView(.vertical) {
                content.frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(spacing: 8) {
            intro
            Text("Email")
                .dsLabel()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            EmailStartCard(mailImport: mailImport)
                .padding(.horizontal, 18)
                .dsPanel()
            if let error = setup.startError {
                ImportErrorLine(text: error)
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
            }
            Text("Files")
                .dsLabel()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            filesRow
                .dsPanel()
            Spacer(minLength: 12)
            privacyNote
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var intro: some View {
        VStack(spacing: 0) {
            Image(systemName: "envelope.open")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(DS.Palette.inkMuted)
                .frame(width: 52, height: 52)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.Palette.bg200))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
                .accessibilityHidden(true)
            Text("Import your subscriptions")
                .font(DSFonts.font(DSFonts.sansMedium, size: 20))
                .foregroundStyle(DS.Palette.ink)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text(EmailSetupPresentation.intro)
                .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                .foregroundStyle(DS.Palette.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
        .padding(.horizontal, 64)
        .padding(.bottom, 6)
    }

    /// The Files card: a dashed drop area 8pt inside the panel. Files dropped anywhere on the
    /// window are read (`ImportDropTarget`); the border says so where the files are.
    private var filesRow: some View {
        HStack(spacing: 14) {
            FileSourceTile(glyph: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(MailFinderPresentation.filesTitle)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(MailFinderPresentation.filesTypes)
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 10))
                    .foregroundStyle(DS.Palette.inkDisabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Choose files…") { mailImport.chooseFiles() }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .disabled(!mailImport.canChooseFiles)
                .help(mailImport.chooseFilesUnavailableReason ?? MailFinderPresentation.filesHelp)
                .accessibilityIdentifier("import.chooseFiles")
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .frame(minHeight: 76)
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .strokeBorder(DS.Palette.lineStrong, style: StrokeStyle(lineWidth: DS.hairline, dash: [6, 4]))
                .accessibilityHidden(true)
        }
        .padding(8)
    }

    private var privacyNote: some View {
        VStack(spacing: 2) {
            Text("Obolo reads email over read-only IMAP and analyzes mail and files on this Mac. It keeps results and short excerpts, never whole emails or files.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("What Obolo looks for") { showsExplanation.toggle() }
                .buttonStyle(.plain)
                .underline()
                .foregroundStyle(DS.Palette.inkMuted)
                .dsFocusRing(Capsule())
                .popover(isPresented: $showsExplanation, arrowEdge: .top) {
                    ImportExplanation(modelAvailable: finder.modelAvailable)
                }
        }
        .font(DSFonts.font(DSFonts.sansRegular, size: 12))
        .foregroundStyle(DS.Palette.inkDisabled)
        .padding(.horizontal, 40)
        .padding(.bottom, 8)
    }
}

/// "What Obolo looks for": how a scan reads mail and decides a suggestion.
struct ImportExplanation: View {
    let modelAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What Obolo looks for").dsStyle(.heading).foregroundStyle(DS.Palette.ink)
            Text(MailFinderPresentation.mailSourceDescription)
            #if OBOLO_DIRECT
            Text("By default, Obolo downloads icons for its public catalog. Looking up websites from your results is a separate option in Settings → General. Google icon lookup can apply to both.")
            #else
            Text("Import uses cached icons. To request a website icon, open the subscription’s icon picker and choose Fetch.")
            #endif
            Text("Obolo lists billing emails, reads their headers and groups similar emails from one sender. It opens a sample of each group on this Mac, including readable PDFs, and applies what it found to the rest. A subscription is suggested from each merchant’s whole history: regular charges, stated terms, cancellations and refunds. Open a suggestion to see the emails behind it.")
            if !modelAvailable {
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
