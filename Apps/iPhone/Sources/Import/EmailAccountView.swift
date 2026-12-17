import OboloImport
import SwiftUI
import UIKit

/// Import › Email account (Screens 64, 65 & 66): guided app-password steps with
/// `EmailSetupLead` progression, Safari round-trip checkmarks, Paste button, Keychain
/// toggle, and custom IMAP server fields when the provider isn't in the known table.
struct EmailAccountView: View {
    let model: Library

    @State private var lead = EmailSetupLead(steps: [])
    @FocusState private var focus: Field?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private enum Field: Hashable { case host, port, userName, password }

    private var mailImport: MailImport { model.mailImport }
    private var setup: EmailSetup { mailImport.setup }
    private var isConnecting: Bool { mailImport.finder.phase == .connecting }

    var body: some View {
        if let form = setup.form {
            VStack(spacing: 0) {
                ImportSheetHeader(EmailSetupPresentation.screenTitle, isBack: true) {
                    mailImport.closeAccountScreen()
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        accountCard(form)

                        if let provider = form.provider {
                            providerStepsSection(form, provider: provider)
                        } else {
                            customServerSection(form)
                        }

                        rememberCard(form)

                        Text(verbatim: EmailSetupPresentation.lockNote(form.provider))
                            .font(DesignSystem.font(.sans, 13))
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .lineSpacing(2)
                            .padding(.horizontal, 4)

                        if let error = setup.formError {
                            Text(verbatim: error)
                                .font(DesignSystem.font(.sans, 13))
                                .foregroundStyle(DesignSystem.Palette.warning)
                                .lineSpacing(2)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)

                scanFooter(form)
            }
            .background(DesignSystem.Palette.bg100)
            .onAppear {
                lead = EmailSetupLead(form: form)
                applyFocus(form)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                if lead.becameActive() {
                    applyFocus(form)
                }
            }
            .onChange(of: form.password) { _, text in
                lead.typed(text)
            }
        }
    }

    // MARK: - Account Header Card

    private func accountCard(_ form: EmailAccountForm) -> some View {
        let logoDomain = MailFinderPresentation.accountLogoDomain(form.provider?.id)
        let logo = mailImport.accountLogos.images(for: logoDomain)
        return HStack(spacing: 12) {
            ImportSourceTile(
                kind: .provider(name: EmailSetupPresentation.mark(form.provider), logo: logo),
                size: 36
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: form.address)
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .lineLimit(1)
                Text(verbatim: EmailSetupPresentation.serverLabel(form))
                    .font(DesignSystem.font(.mono, 11.5))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Change") {
                mailImport.closeAccountScreen()
            }
            .font(DesignSystem.font(.sans, 14))
            .foregroundStyle(DesignSystem.Palette.accent)
            .buttonStyle(.plain)
            .disabled(isConnecting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .phoneCard()
    }

    // MARK: - Known Provider Steps (Screens 64–66)

    private func providerStepsSection(_ form: EmailAccountForm, provider: EmailProvider) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: provider.stepsTitle)
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                ForEach(Array(provider.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 12) {
                        ImportStepBadge(number: index + 1, isDone: lead.mark(index) == .done)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: step.title)
                                .font(DesignSystem.font(.sansMedium, 15))
                                .foregroundStyle(DesignSystem.Palette.ink)
                            if !step.detail.isEmpty {
                                Text(verbatim: step.detail)
                                    .font(DesignSystem.font(.sans, 13))
                                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                                    .lineSpacing(2)
                            }
                            if let buttonTitle = step.button, let url = step.url {
                                let isLead = lead.buttonLook(index) == .lead
                                Button {
                                    lead.opened(index)
                                    openURL(url)
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(verbatim: buttonTitle)
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .font(DesignSystem.font(.sansMedium, 15))
                                    .foregroundStyle(isLead ? DesignSystem.Palette.accentInk : DesignSystem.Palette.ink)
                                    .padding(.horizontal, 16)
                                    .frame(height: 40)
                                    .background(Capsule().fill(isLead ? DesignSystem.Palette.accent : .clear))
                                    .overlay(Capsule().strokeBorder(isLead ? .clear : DesignSystem.Palette.lineStrong, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 8)
                            }
                            if index == provider.steps.count - 1 {
                                if form.needsEditableUserName {
                                    userNameField(form)
                                        .padding(.top, 8)
                                }
                                passwordField(form, placeholder: provider.fieldPlaceholder)
                                    .padding(.top, 8)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
        }
    }

    // MARK: - Custom IMAP Server Fields

    private func customServerSection(_ form: EmailAccountForm) -> some View {
        let fields = EmailSetupPresentation.otherFields(guessed: form.guessed)
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: EmailSetupPresentation.otherTitle)
                .phoneLabel(size: 11)
                .padding(.leading, 16)
                .accessibilityAddTraits(.isHeader)

            FormCard {
                FormRow("Server") {
                    FormTextField(
                        text: formBinding(form, \.host),
                        prompt: fields.serverPlaceholder,
                        face: .mono
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .focused($focus, equals: .host)
                }
                FormRow("Port") {
                    FormTextField(text: formBinding(form, \.port), prompt: "993", face: .mono)
                        .keyboardType(.numberPad)
                        .focused($focus, equals: .port)
                }
                FormRow("User name") {
                    FormTextField(text: formBinding(form, \.userName), prompt: form.address, face: .mono)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .focused($focus, equals: .userName)
                }
                VStack(alignment: .leading, spacing: 8) {
                    passwordField(form, placeholder: "Password")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Text(verbatim: EmailSetupPresentation.otherNote(domain: form.domain, guessed: form.guessed))
                .font(DesignSystem.font(.sans, 13))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .lineSpacing(2)
                .padding(.horizontal, 16)
        }
    }

    // MARK: - Fields & Keychain

    private func userNameField(_ form: EmailAccountForm) -> some View {
        TextField(
            "",
            text: formBinding(form, \.userName),
            prompt: Text(verbatim: "Primary iCloud email").foregroundStyle(DesignSystem.Palette.inkDisabled)
        )
        .font(DesignSystem.font(.mono, 15))
        .foregroundStyle(DesignSystem.Palette.ink)
        .tint(DesignSystem.Palette.accent)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.emailAddress)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DesignSystem.Palette.bg100))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DesignSystem.Palette.lineStrong, lineWidth: 1))
        .focused($focus, equals: .userName)
    }

    private func passwordField(_ form: EmailAccountForm, placeholder: String) -> some View {
        let border = lead.fieldBorder(focused: focus == .password, password: form.password)
        return HStack(spacing: 8) {
            SecureField(
                "",
                text: formBinding(form, \.password),
                prompt: Text(verbatim: placeholder).foregroundStyle(DesignSystem.Palette.inkDisabled)
            )
            .font(DesignSystem.font(.mono, 15))
            .foregroundStyle(DesignSystem.Palette.ink)
            .tint(DesignSystem.Palette.accent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .focused($focus, equals: .password)
            .onSubmit {
                if EmailSetupLead.returnScans(form) {
                    mailImport.scanAccountScreen()
                }
            }
            .accessibilityIdentifier("import-password-field")

            if form.password.isEmpty {
                PasteButton(payloadType: String.self) { strings in
                    if let pasted = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
                        setup.form?.password = pasted
                        lead.typed(pasted)
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .tint(DesignSystem.Palette.accent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DesignSystem.Palette.bg100))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(border == .accent ? DesignSystem.Palette.accent : DesignSystem.Palette.lineStrong, lineWidth: border == .accent ? 1.5 : 1)
        )
    }

    private func rememberCard(_ form: EmailAccountForm) -> some View {
        FormCard {
            Toggle(isOn: formBinding(form, \.remember)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: EmailSetupPresentation.rememberTitle)
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.ink)
                    Text(verbatim: EmailSetupPresentation.rememberDetail(form.remember))
                        .font(DesignSystem.font(.sans, 12))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                }
            }
            .tint(DesignSystem.Palette.accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
        }
    }

    private func scanFooter(_ form: EmailAccountForm) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(DesignSystem.Palette.line).frame(height: 1)
            Button {
                focus = nil
                mailImport.scanAccountScreen()
            } label: {
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView().tint(DesignSystem.Palette.accentInk)
                    }
                    Text(verbatim: EmailSetupPresentation.scanButton(signingIn: isConnecting))
                }
            }
            .buttonStyle(AppButtonStyle(isPrimary: true))
            .disabled(!EmailSetupPresentation.canScan(form) || isConnecting)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .accessibilityIdentifier("import-account-scan")
        }
        .background(DesignSystem.Palette.bg100)
    }

    // MARK: - Helpers

    private func formBinding<T>(_ snapshot: EmailAccountForm, _ keyPath: WritableKeyPath<EmailAccountForm, T>) -> Binding<T> {
        let fallback = snapshot[keyPath: keyPath]
        return Binding(
            get: { setup.form?[keyPath: keyPath] ?? fallback },
            set: { setup.form?[keyPath: keyPath] = $0 }
        )
    }

    private func applyFocus(_ form: EmailAccountForm) {
        switch lead.focus(form) {
        case .linkStep: focus = nil
        case .password: focus = .password
        case .userName: focus = .userName
        case .host: focus = .host
        }
    }
}
