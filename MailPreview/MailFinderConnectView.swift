import AppKit
import SwiftUI
import OboloCore

/// Step 1: choose the mail to read. The Gmail and Apple Mail rows turn into their own
/// connected states in place (waiting for Google, the connected address with Find
/// subscriptions, the Apple Mail account and folder check) so it stays one screen.
struct MailFinderConnectView: View {
    let finder: MailFinder

    var body: some View {
        // Scrolls when the Apple Mail chooser makes it taller than the window; otherwise
        // fills it, with the privacy note at the bottom.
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
            sectionLabel("Connect")
            VStack(spacing: 0) {
                gmailRow
                FinderDivider()
                appleMailRow
                if finder.phase == .choose {
                    FinderDivider()
                    MailFinderAccountChooser(finder: finder)
                }
            }
            .padding(.horizontal, 18)
            .dsPanel()
            scopeRow
            if let error = finder.error {
                Text(error)
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
            }
            Spacer(minLength: 12)
            Text("Apple Intelligence reads the messages on this Mac. Obolo keeps no copy of your mail, only the subscriptions you add.")
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.inkDisabled)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
        }
        .padding(.horizontal, 8)
        .padding(.top, 28)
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
            Text("Find subscriptions in your mail")
                .font(DSFonts.font(DSFonts.sansMedium, size: 20))
                .foregroundStyle(DS.Palette.ink)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text("Obolo looks for receipts, renewals and price changes, and suggests what you pay for. You review each one before it’s added.")
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
        .padding(.horizontal, 48)
        .padding(.bottom, 14)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .dsStyle(.label)
            .foregroundStyle(DS.Palette.inkMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Gmail

    @ViewBuilder
    private var gmailRow: some View {
        switch finder.phase {
        case .authorizingGmail:
            sourceRow(isGmail: true, title: "Gmail", detail: "Waiting for Google sign-in in your browser…", busy: true) {
                Button("Cancel") { finder.disconnect() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
                    .accessibilityLabel("Cancel Google sign-in")
            }
        case .gmailReady:
            VStack(alignment: .leading, spacing: 0) {
                sourceRow(isGmail: true, title: "Gmail", detail: finder.gmailAddress.map { "Connected · \($0)" } ?? "Connected") {
                    Button("Disconnect") { finder.disconnect() }
                        .buttonStyle(DSSecondaryButtonStyle(height: 30))
                        .dsFocusRing(Capsule())
                        .accessibilityLabel("Disconnect Gmail")
                }
                VStack(alignment: .leading, spacing: 10) {
                    if !finder.modelAvailable {
                        Text("Apple Intelligence is unavailable. Receipts and membership terms that Obolo can read with rules are still included.")
                            .dsStyle(.bodySmall)
                            .foregroundStyle(DS.Palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Text("This preview keeps the sign-in session in memory while this window is open.")
                            .dsStyle(.bodySmall)
                            .foregroundStyle(DS.Palette.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        Button("Find subscriptions") { finder.scan() }
                            .buttonStyle(DSPrimaryButtonStyle(height: 32))
                            .dsFocusRing(Capsule())
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(.leading, 50)
                .padding(.bottom, 14)
            }
        default:
            sourceRow(isGmail: true, title: "Gmail",
                      detail: "Read-only, archived mail included. Also finds Google Play, App Store and PayPal receipts.") {
                Button("Connect") { finder.connectGmail() }
                    .buttonStyle(DSPrimaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
                    .disabled(finder.phase == .connecting)
                    .accessibilityLabel("Connect Gmail")
            }
        }
    }

    // MARK: Apple Mail

    @ViewBuilder
    private var appleMailRow: some View {
        switch finder.phase {
        case .connecting:
            sourceRow(isGmail: false, title: "Apple Mail", detail: "Waiting for Mail…", busy: true) {
                Button("Cancel") { finder.disconnect() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
                    .accessibilityLabel("Stop connecting to Apple Mail")
            }
        case .choose:
            sourceRow(isGmail: false, title: "Apple Mail", detail: "Choose the account to read.") {
                Button("Disconnect") { finder.disconnect() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
                    .accessibilityLabel("Choose another connection")
            }
        default:
            sourceRow(isGmail: false, title: "Apple Mail", detail: "Any account already in Mail on this Mac.") {
                Button("Connect") { finder.connect() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
                    .disabled(finder.phase == .authorizingGmail || finder.phase == .gmailReady)
                    .accessibilityLabel("Connect Apple Mail")
            }
        }
    }

    private func sourceRow<Trailing: View>(isGmail: Bool, title: String, detail: String, busy: Bool = false,
                                           @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            MailSourceTile(isGmail: isGmail)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DSFonts.font(DSFonts.sansRegular, size: 14)).foregroundStyle(DS.Palette.ink)
                HStack(spacing: 6) {
                    if busy { ProgressView().controlSize(.mini) }
                    Text(detail)
                        .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                        .foregroundStyle(DS.Palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            trailing()
        }
        .frame(minHeight: 68)
        .padding(.vertical, 12)
    }

    // MARK: Scope

    /// What a scan reads. The scan's scope is fixed, so this is a statement, not a control.
    private var scopeRow: some View {
        let showsGmail = finder.phase != .choose && finder.phase != .connecting
        let showsAppleMail = finder.phase != .gmailReady && finder.phase != .authorizingGmail
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Reads")
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                if showsGmail { Text("Gmail · " + MailFinderPresentation.scope(gmail: true)) }
                if showsAppleMail { Text("Apple Mail · " + MailFinderPresentation.scope(gmail: false)) }
            }
            .dsStyle(.bodySmall)
            .foregroundStyle(DS.Palette.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
    }
}

/// The Apple Mail account picker and folder check, inside the Connect card.
struct MailFinderAccountChooser: View {
    let finder: MailFinder

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if finder.accounts.isEmpty {
                Text("Apple Mail hasn’t returned any accounts. Add Google in Internet Accounts, enable Mail, and wait for your inbox to sync.")
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("Account").dsStyle(.label).foregroundStyle(DS.Palette.inkMuted)
                    Spacer()
                    Picker("Mail account", selection: Binding(get: { finder.selectedID }, set: finder.chooseAccount)) {
                        Text("Select an account").tag(nil as String?)
                        ForEach(finder.accounts) { account in
                            Text(account.address.isEmpty ? account.name : "\(account.name) · \(account.address)").tag(Optional(account.id))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Mail account")
                }
                HStack(spacing: 8) {
                    if finder.checkingFolders {
                        ProgressView().controlSize(.mini)
                        Text("Checking folder access…")
                    } else if !finder.mailboxes.isEmpty {
                        Image(systemName: "checkmark.circle").foregroundStyle(DS.Palette.positive).accessibilityHidden(true)
                        Text("Ready to search · " + (finder.mailboxes.count == 1 ? finder.mailboxes[0].label : "\(finder.mailboxes.count) folders"))
                            .help(finder.mailboxes.map { $0.path.joined(separator: " / ") }.joined(separator: "\n"))
                    } else if finder.selectedID != nil {
                        Button("Refresh folder list") { finder.chooseAccount(finder.selectedID) }
                            .buttonStyle(DSSecondaryButtonStyle(height: 28))
                            .dsFocusRing(Capsule())
                    }
                    Spacer()
                    Button("Find subscriptions") { finder.scan() }
                        .buttonStyle(DSPrimaryButtonStyle(height: 32))
                        .dsFocusRing(Capsule())
                        .keyboardShortcut(.defaultAction)
                        .disabled(finder.checkingFolders || finder.mailboxes.isEmpty)
                }
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.ink)
                Text("If Mail is downloading messages, wait for it to finish to include older receipts.")
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if finder.unavailableFolders > 0 {
                Text("Some folders were unavailable in Apple Mail. You can refresh after Mail finishes syncing.")
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                Button("Refresh accounts") { finder.connect() }
                    .buttonStyle(.link)
                Button("Open Internet Accounts…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!)
                }
                .buttonStyle(.link)
                .help("To add Gmail, open Internet Accounts, choose Google, and enable Mail.")
            }
            .dsStyle(.bodySmall)
        }
        .padding(.leading, 50)
        .padding(.vertical, 14)
    }
}
