import OboloCore
import OboloImport
import SwiftUI
import UIKit

/// Import › Start (Screens 62 & 63): email setup (or Apple Intelligence notice when
/// unavailable), App Store screenshots guided flow, and Files picker.
struct ImportStartView: View {
    let model: Library
    let onAppStore: () -> Void
    let onChooseFiles: () -> Void
    let onChoosePhotos: () -> Void
    let onClose: () -> Void

    @State private var accountToRemove: SavedEmailAccount?
    @State private var showsDetails = false
    @Environment(\.locale) private var locale

    private var mailImport: MailImport { model.mailImport }
    private var setup: EmailSetup { mailImport.setup }
    private var modelAvailable: Bool { mailImport.finder.modelAvailable }

    var body: some View {
        VStack(spacing: 0) {
            ImportSheetHeader(
                "Import",
                isBack: mailImport.startCoversResults,
                onLeading: {
                    if mailImport.startCoversResults {
                        mailImport.backToResults()
                    } else {
                        onClose()
                    }
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(verbatim: EmailSetupPresentation.intro)
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineSpacing(3)
                        .padding(.horizontal, 4)

                    emailSection
                    appStoreSection
                    filesSection

                    if modelAvailable {
                        privacyFooter
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(DesignSystem.Palette.bg100)
        .alert(
            accountToRemove.map(EmailSetupPresentation.removeTitle) ?? "",
            isPresented: Binding(get: { accountToRemove != nil }, set: { if !$0 { accountToRemove = nil } }),
            presenting: accountToRemove
        ) { account in
            Button("Remove", role: .destructive) { mailImport.removeAccount(account) }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text(verbatim: EmailSetupPresentation.removeMessage(account))
        }
        .onAppear {
            mailImport.fetchAccountLogos(model)
        }
    }

    // MARK: - Email Section

    @ViewBuilder
    private var emailSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Email")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            if !modelAvailable {
                noAppleIntelligenceCard
            } else {
                if !setup.accounts.isEmpty {
                    savedAccountsCard
                }
                addAddressCard
                if let error = setup.startError {
                    Text(verbatim: error)
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.warning)
                        .lineSpacing(2)
                        .padding(.horizontal, 16)
                }
            }
        }
    }

    private var noAppleIntelligenceCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "apple.intelligence")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .frame(width: 24, height: 24)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Reading email needs Apple Intelligence")
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                Text(verbatim: "This iPhone can’t run it. Import from Obolo on your Mac: what you add there arrives here through iCloud.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .phoneCard()
    }

    private var savedAccountsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            FormCard {
                ForEach(setup.accounts) { account in
                    HStack(spacing: 12) {
                        let logoDomain = MailFinderPresentation.accountLogoDomain(account.providerID)
                        let logo = mailImport.accountLogos.images(for: logoDomain)
                        ImportSourceTile(
                            kind: .provider(name: EmailSetupPresentation.mark(account.provider), logo: logo),
                            size: 34
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: account.address)
                                .font(DesignSystem.font(.sans, 15))
                                .foregroundStyle(DesignSystem.Palette.ink)
                                .lineLimit(1)
                            Text(verbatim: EmailSetupPresentation.savedLabel(account, now: model.now(), locale: locale))
                                .font(DesignSystem.font(.mono, 11.5))
                                .foregroundStyle(DesignSystem.Palette.inkMuted)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Button {
                            accountToRemove = account
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DesignSystem.Palette.inkMuted)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(EmailSetupPresentation.removeLabel(account))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(minHeight: 60)
                }
            }

            let isConnecting = mailImport.finder.phase == .connecting
            Button {
                mailImport.startScan()
            } label: {
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView().tint(DesignSystem.Palette.accentInk)
                    }
                    Text(verbatim: isConnecting
                         ? "Signing in…"
                         : EmailSetupPresentation.showsScanAll(accountCount: setup.accounts.count) ? "Scan all" : "Scan")
                }
            }
            .buttonStyle(AppButtonStyle(isPrimary: true))
            .disabled(isConnecting)
            .accessibilityIdentifier("import-scan-saved")
        }
    }

    private var addAddressCard: some View {
        let hasAccounts = !setup.accounts.isEmpty
        let line = setup.startLine
        return VStack(alignment: .leading, spacing: 0) {
            FormCard {
                TextField(
                    "",
                    text: Binding(get: { setup.address }, set: { setup.address = $0 }),
                    prompt: Text(verbatim: hasAccounts ? "Add another address" : "you@gmail.com")
                        .foregroundStyle(DesignSystem.Palette.inkDisabled)
                )
                .font(DesignSystem.font(.mono, 16))
                .foregroundStyle(DesignSystem.Palette.ink)
                .tint(DesignSystem.Palette.accent)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .onSubmit {
                    if line.setUpEnabled { setup.setUp() }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .accessibilityLabel("Email address")
                .accessibilityIdentifier("import-email-field")
            }

            Text(verbatim: line.text)
                .font(DesignSystem.font(.sans, 13))
                .foregroundStyle(line.tone == .warning ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
                .lineSpacing(2)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)

            Button("Set up") {
                setup.setUp()
            }
            .buttonStyle(AppButtonStyle(isPrimary: EmailSetupPresentation.setUpIsPrimary(hasAccounts: hasAccounts)))
            .disabled(!line.setUpEnabled)
            .accessibilityIdentifier("import-email-setup")
        }
    }

    // MARK: - App Store Section

    private var appStoreSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "App Store")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                Button(action: onAppStore) {
                    HStack(spacing: 12) {
                        SettingsLines(
                            title: "Subscriptions paid through Apple",
                            detail: "From screenshots of your Subscriptions list"
                        )
                        Image(systemName: "chevron.right")
                            .phoneSymbol(11, weight: .medium)
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .frame(minWidth: 16)
                    }
                    .padding(.horizontal, 16)
                    .largerTextPadding()
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("import-app-store")
            }
        }
    }

    // MARK: - Files & Photos Section

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Files & photos")
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                Button(action: onChooseFiles) {
                    HStack(spacing: 12) {
                        SettingsLines(
                            title: "Choose files…",
                            detail: modelAvailable ? "PDF · CSV · Images" : "Subscription lists · Bank CSV"
                        )
                        Image(systemName: "chevron.right")
                            .phoneSymbol(11, weight: .medium)
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .frame(minWidth: 16)
                    }
                    .padding(.horizontal, 16)
                    .largerTextPadding()
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!mailImport.canChooseFiles)
                .accessibilityIdentifier("import-choose-files")

                Button(action: onChoosePhotos) {
                    HStack(spacing: 12) {
                        SettingsLines(
                            title: "Choose from Photos…",
                            detail: modelAvailable ? "Screenshots · Receipts · Invoices" : "Screenshots of a subscriptions list"
                        )
                        Image(systemName: "chevron.right")
                            .phoneSymbol(11, weight: .medium)
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .frame(minWidth: 16)
                    }
                    .padding(.horizontal, 16)
                    .largerTextPadding()
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!mailImport.canChooseFiles)
                .accessibilityIdentifier("import-choose-photos")
            }

            Text(verbatim: modelAvailable
                 ? "You can also share a subscription CSV, statement, invoice or screenshot directly to Obolo."
                 : "PDFs and other images need Apple Intelligence too. You can import subscription CSVs, bank CSVs and screenshots of subscription lists.")
                .font(DesignSystem.font(.sans, 13))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .lineSpacing(2)
                .padding(.horizontal, 16)
        }
    }

    // MARK: - Privacy Footer & Disclosure

    private var privacyFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: EmailSetupPresentation.privacyNote)
                .font(DesignSystem.font(.sans, 13))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .lineSpacing(2)
                .padding(.horizontal, 4)

            Button {
                withAnimation(.easeOut(duration: 0.2)) { showsDetails.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: "What Obolo looks for")
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.ink)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .rotationEffect(.degrees(showsDetails ? 180 : 0))
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showsDetails {
                Text(verbatim: "Obolo checks the last two years of mail for billing receipts, renewals, trials, price changes, and cancellations. Personal correspondence is skipped, and nothing is ever sent, moved, deleted, or marked as read.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .phoneCard()
            }
        }
    }
}
