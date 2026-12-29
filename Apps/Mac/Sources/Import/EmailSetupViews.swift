import SwiftUI
import OboloCore
import OboloImport

// The Email setup's views: the Start screen's Email card and the Email account screen. Every
// word and decision comes from `EmailSetupPresentation`.

/// The provider's mark on a `bg300` tile, as the boards draw saved accounts: "G", "i", "@".
struct EmailMarkTile: View {
    let mark: String
    var size: CGFloat = 36

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size / 4, style: .continuous)
        Text(mark)
            .font(DSFonts.font(DSFonts.monoMedium, size: 15))
            .foregroundStyle(DS.Palette.inkMuted)
            .frame(width: size, height: size)
            .background(shape.fill(DS.Palette.bg300))
            .overlay(shape.strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
            .accessibilityHidden(true)
    }
}

/// A field's box: `bg100`, a hairline in `border`, the accent while it has focus.
struct EmailFieldBox<Field: View>: View {
    var border: Color = DS.Palette.lineStrong
    var isFocused = false
    var width: CGFloat? = nil
    @ViewBuilder let field: Field

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        field
            .textFieldStyle(.plain)
            .foregroundStyle(DS.Palette.ink)
            .padding(.horizontal, 12)
            .frame(width: width, height: 34)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background(shape.fill(DS.Palette.bg100))
            .overlay(shape.strokeBorder(isFocused ? DS.Palette.accent : border, lineWidth: DS.hairline))
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

/// An error in place: a warning sign and the line in `danger`, read out as it appears.
struct ImportErrorLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11, weight: .regular))
                .accessibilityHidden(true)
            Text(text)
                .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .foregroundStyle(DS.Palette.danger)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(text)")
        .onAppear { AccessibilityNotification.Announcement(text).post() }
        .onChange(of: text) { _, new in AccessibilityNotification.Announcement(new).post() }
    }
}

/// The accent pill, or the outline one: Set up is accent only while no account is saved.
private struct EmailActionButton: View {
    let title: String
    let primary: Bool
    var identifier: String
    let action: () -> Void

    var body: some View {
        if primary {
            Button(title, action: action)
                .buttonStyle(DSPrimaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .accessibilityIdentifier(identifier)
        } else {
            Button(title, action: action)
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .accessibilityIdentifier(identifier)
        }
    }
}

// MARK: - Start

/// The Start screen's Email card: the saved accounts with Scan (or Scan all under two or
/// more), then the field that adds an address.
struct EmailStartCard: View {
    typealias P = EmailSetupPresentation
    let mailImport: MailImport
    @FocusState private var fieldFocused: Bool
    /// The saved account whose Remove… asks for confirmation.
    @State private var removing: SavedEmailAccount?

    private var setup: EmailSetup { mailImport.setup }
    private var finder: MailFinder { mailImport.finder }
    /// Signing in to the saved accounts (not from the account screen).
    private var signingIn: Bool { finder.phase == .connecting && setup.form == nil }

    var body: some View {
        let accounts = setup.accounts
        VStack(spacing: 0) {
            ForEach(accounts) { account in
                savedRow(account, showsScan: !P.showsScanAll(accountCount: accounts.count))
                FinderDivider()
            }
            if P.showsScanAll(accountCount: accounts.count) {
                scanAllRow(accounts)
                FinderDivider()
            }
            addRow(hasAccounts: !accounts.isEmpty)
        }
        // As Settings › Data asks; the results on screen stay.
        .confirmationDialog(
            removing.map(P.removeTitle) ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { account in
            Button("Remove", role: .destructive) { mailImport.removeAccount(account) }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text(P.removeMessage(account))
        }
    }

    private func savedRow(_ account: SavedEmailAccount, showsScan: Bool) -> some View {
        HStack(spacing: 14) {
            accountTile(account)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.address)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(showsScan && signingIn ? finder.detail : P.savedLabel(account, now: Date()))
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(P.removeButton) { removing = account }
                .buttonStyle(QuietRemoveButtonStyle())
                .dsFocusRing(Capsule())
                .padding(.trailing, -6)
                .disabled(finder.phase == .connecting)
                .accessibilityLabel(P.removeLabel(account))
                .accessibilityIdentifier("import.emailRemove")
            if showsScan { scanButton("Scan", label: "Scan \(account.address)") }
        }
        .frame(minHeight: 64)
        .padding(.vertical, 12)
    }

    /// The provider's logo kept with the account, else its letter.
    @ViewBuilder
    private func accountTile(_ account: SavedEmailAccount) -> some View {
        switch MailFinderPresentation.accountTile(account.providerID, held: mailImport.accountLogos.held) {
        case .logo(let domain):
            CandidateTile(name: account.provider?.name ?? account.address,
                          logo: mailImport.accountLogos.images(for: domain), size: 36)
                .accessibilityHidden(true)
        case .mark(let mark):
            EmailMarkTile(mark: mark)
        }
    }

    private func scanAllRow(_ accounts: [SavedEmailAccount]) -> some View {
        HStack(spacing: 14) {
            Text(signingIn ? finder.detail : P.scanAllLabel(accounts, now: Date()))
                .dsStyle(.label)
                .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                .foregroundStyle(DS.Palette.inkMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
            scanButton("Scan all", label: "Scan all \(accounts.count) accounts")
        }
        .frame(minHeight: 52)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func scanButton(_ title: String, label: String) -> some View {
        if signingIn {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Button("Cancel") { finder.cancel() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 30))
                    .dsFocusRing(Capsule())
                    .accessibilityLabel("Stop signing in")
            }
        } else {
            Button(title) { mailImport.startScan() }
                .buttonStyle(DSPrimaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .disabled(finder.phase == .connecting || finder.phase == .scanning)
                .accessibilityLabel(label)
                .accessibilityIdentifier("import.emailScan")
        }
    }

    private func addRow(hasAccounts: Bool) -> some View {
        let line = setup.startLine
        return HStack(alignment: .top, spacing: 14) {
            MailSourceTile()
            VStack(alignment: .leading, spacing: 6) {
                EmailFieldBox(border: line.isAlert ? DS.Palette.warning : DS.Palette.lineStrong, isFocused: fieldFocused) {
                    TextField("", text: Bindable(setup).address,
                              prompt: Text(P.addressPlaceholder(hasAccounts: hasAccounts)).foregroundStyle(DS.Palette.inkDisabled))
                        .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                        .autocorrectionDisabled()
                        .focused($fieldFocused)
                        .onSubmit {
                            guard finder.phase != .connecting && finder.phase != .scanning else { return }
                            setup.setUp()
                        }
                        .accessibilityLabel("Email address")
                        .accessibilityIdentifier("import.emailAddress")
                }
                Text(line.text)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .foregroundStyle(line.isAlert ? DS.Palette.warning : DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(line.isAlert ? "Warning: \(line.text)" : line.text)
                    .onChange(of: line.text) { _, text in
                        if setup.startLine.isAlert { AccessibilityNotification.Announcement(text).post() }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            EmailActionButton(title: "Set up", primary: P.setUpIsPrimary(hasAccounts: hasAccounts),
                              identifier: "import.emailSetUp") { setup.setUp() }
                .disabled(!line.setUpEnabled || finder.phase == .connecting || finder.phase == .scanning)
                .padding(.top, 2)
        }
        .frame(minHeight: 68)
        .padding(.vertical, 12)
    }
}

// MARK: - Email account screen

/// The Email account screen: where Obolo will connect, how to get the password (or the
/// server, for a provider it doesn't know), Remember in Keychain, and the lock note. Scan is
/// in Import's footer (`EmailAccountFooter`).
struct EmailAccountView: View {
    typealias P = EmailSetupPresentation
    let mailImport: MailImport
    @FocusState private var focus: Field?
    /// Which step leads, for the account shown.
    @State private var lead = EmailSetupLead(steps: [])
    @Environment(\.openURL) private var openURL

    private enum Field: Hashable { case password, host, port, userName }

    private var setup: EmailSetup { mailImport.setup }
    private var signingIn: Bool { mailImport.finder.phase == .connecting }

    /// The account shown: a new one starts the steps over.
    private var accountKey: String {
        guard let form = setup.form else { return "" }
        return "\(form.address)|\(form.provider?.id.rawValue ?? "")"
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                if let form = setup.form {
                    content(form).frame(minHeight: proxy.size.height)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear(perform: arrive)
        .onChange(of: accountKey) { arrive() }
        .onChange(of: setup.form?.password ?? "") { _, password in lead.typed(password) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard lead.becameActive(), let form = setup.form else { return }
            moveFocus(to: lead.focus(form))
        }
        .accessibilityIdentifier("import.emailAccount")
    }

    /// A new account: its first link step leads, or the form takes the focus.
    private func arrive() {
        lead = EmailSetupLead(form: setup.form)
        lead.typed(setup.form?.password ?? "")
        guard let form = setup.form else { return }
        moveFocus(to: lead.focus(form))
    }

    /// A link step's button needs no focus: it is the default action, so the field lets go.
    private func moveFocus(to target: EmailSetupLead.Focus) {
        switch target {
        case .linkStep: focus = nil
        case .password: focus = .password
        case .userName: focus = .userName
        case .host: focus = .host
        }
    }

    /// The form, edited in place. Editing credentials or server details clears the last error.
    private var binding: Binding<EmailAccountForm> {
        Binding(get: { setup.form ?? EmailAccountForm(address: "", provider: nil) }, set: { new in
            guard let old = setup.form else { return }
            if new.password != old.password || new.host != old.host || new.port != old.port || new.userName != old.userName {
                setup.formError = nil
            }
            setup.form = new
        })
    }

    private func content(_ form: EmailAccountForm) -> some View {
        VStack(spacing: 8) {
            header(form)
                .padding(.horizontal, 18)
                .dsPanel()
            if let provider = form.provider {
                sectionLabel(provider.stepsTitle)
                steps(provider, needsUserName: form.needsEditableUserName)
                    .padding(.horizontal, 18)
                    .dsPanel()
                if let error = setup.formError { ImportErrorLine(text: error).padding(.horizontal, 18).padding(.top, 2) }
            } else {
                sectionLabel(P.otherTitle)
                serverFields(form)
                    .padding(.horizontal, 18)
                    .dsPanel()
                if let error = setup.formError { ImportErrorLine(text: error).padding(.horizontal, 18).padding(.top, 2) }
                Text(P.otherNote(domain: form.domain, guessed: form.guessed))
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .foregroundStyle(DS.Palette.inkDisabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
            }
            remember(form)
                .padding(.horizontal, 18)
                .dsPanel()
                .padding(.top, 2)
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock")
                    .font(.system(size: 12, weight: .regular))
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(P.lockNote(form.provider))
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(DS.Palette.inkDisabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .dsLabel()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .accessibilityAddTraits(.isHeader)
    }

    private func header(_ form: EmailAccountForm) -> some View {
        HStack(spacing: 14) {
            EmailMarkTile(mark: P.mark(form.provider))
            VStack(alignment: .leading, spacing: 3) {
                Text(form.address)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(P.serverLabel(form))
                    .dsStyle(.label)
                    .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                    .foregroundStyle(DS.Palette.inkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Change") { mailImport.closeAccountScreen() }
                .buttonStyle(DSSecondaryButtonStyle(height: 30))
                .dsFocusRing(Capsule())
                .help("Back to Import, to use another address")
                .accessibilityIdentifier("import.emailChange")
        }
        .frame(minHeight: 64)
        .padding(.vertical, 12)
    }

    private func steps(_ provider: EmailProvider, needsUserName: Bool) -> some View {
        // SwiftUI can lay out rows before arrive() updates the state for a new account.
        // Capture the same steps for the rows, their progress and both VoiceOver labels.
        let progress = lead.steps == provider.steps ? lead : EmailSetupLead(steps: provider.steps)
        return VStack(spacing: 0) {
            if needsUserName {
                fieldRow("iCloud address", hint: "Primary", isFocused: focus == .userName) {
                    TextField("", text: binding.userName, prompt: placeholder("you@icloud.com"))
                        .focused($focus, equals: .userName)
                        .accessibilityIdentifier("import.emailUserName")
                }
                .disabled(signingIn)
                FinderDivider()
            }
            ForEach(Array(progress.steps.enumerated()), id: \.offset) { index, step in
                if index > 0 { FinderDivider() }
                HStack(spacing: 14) {
                    stepMark(progress.mark(index))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                            .foregroundStyle(DS.Palette.ink)
                        Text(step.detail)
                            .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                            .foregroundStyle(DS.Palette.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(progress.stepLabel(index))
                    if let button = step.button, let url = step.url {
                        linkButton(button, url: url, index: index, progress: progress)
                    } else if index == progress.steps.count - 1 {
                        let password = setup.form?.password ?? ""
                        let border = progress.fieldBorder(focused: focus == .password, password: password)
                        EmailFieldBox(border: border == .accent ? DS.Palette.accent : DS.Palette.lineStrong, width: 232) {
                            SecureField("", text: binding.password,
                                        prompt: Text(provider.fieldPlaceholder).foregroundStyle(DS.Palette.inkDisabled))
                                .font(DSFonts.font(DSFonts.monoRegular, size: 14))
                                .focused($focus, equals: .password)
                                .onSubmit {
                                    guard let form = setup.form, EmailSetupLead.returnScans(form) else { return }
                                    mailImport.scanAccountScreen()
                                }
                                .accessibilityLabel(provider.fieldLabel)
                                .accessibilityIdentifier("import.emailPassword")
                        }
                        .animation(.easeOut(duration: 0.12), value: border)
                        .disabled(signingIn)
                    }
                }
                .frame(minHeight: 58)
                .padding(.vertical, 11)
            }
        }
    }

    /// The step's number in a `lineStrong` ring, or a tick in `inkMuted` in a `line` ring once done.
    @ViewBuilder
    private func stepMark(_ mark: EmailSetupLead.Mark) -> some View {
        let done = mark == .done
        Group {
            switch mark {
            case .number(let number):
                Text("\(number)")
                    .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                    .foregroundStyle(DS.Palette.ink)
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(DS.Palette.inkMuted)
            }
        }
        .frame(width: 22, height: 22)
        .overlay(Circle().strokeBorder(done ? DS.Palette.line : DS.Palette.lineStrong, lineWidth: DS.hairline))
        .animation(.easeOut(duration: 0.12), value: done)
        .accessibilityHidden(true)
    }

    /// A step's link: the accent pill while it leads, which Return opens while no field is
    /// being edited; the outline pill otherwise, still there for a second try.
    private func linkButton(_ title: String, url: URL, index: Int, progress: EmailSetupLead) -> some View {
        let leads = progress.buttonLook(index) == .lead
        let returnOpens = progress.returnOpens(editing: focus != nil) == index
        return Button {
            lead.opened(index)
            openURL(url)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(leads ? DS.Palette.accentInk : DS.Palette.inkMuted)
            }
        }
        .buttonStyle(EmailLinkButtonStyle(leads: leads, ring: progress.showsRing(index, editing: focus != nil)))
        .keyboardShortcut(returnOpens ? KeyboardShortcut.defaultAction : nil)
        .dsFocusRing(Capsule())
        .help(url.absoluteString)
        .accessibilityLabel(progress.buttonLabel(index))
    }

    private func serverFields(_ form: EmailAccountForm) -> some View {
        let fields = P.otherFields(guessed: form.guessed)
        return VStack(spacing: 0) {
            fieldRow("IMAP server", hint: fields.serverHint, isFocused: focus == .host) {
                TextField("", text: binding.host, prompt: placeholder(fields.serverPlaceholder))
                    .focused($focus, equals: .host)
                    .accessibilityIdentifier("import.emailHost")
            }
            FinderDivider()
            fieldRow("Port", hint: "SSL / TLS", isFocused: focus == .port) {
                TextField("", text: binding.port, prompt: placeholder("993"))
                    .focused($focus, equals: .port)
                    .accessibilityIdentifier("import.emailPort")
            }
            FinderDivider()
            fieldRow("User name", hint: nil, isFocused: focus == .userName) {
                TextField("", text: binding.userName, prompt: placeholder(form.address))
                    .focused($focus, equals: .userName)
                    .accessibilityIdentifier("import.emailUserName")
            }
            FinderDivider()
            fieldRow("Password", hint: nil, isFocused: focus == .password) {
                SecureField("", text: binding.password, prompt: placeholder("App password"))
                    .focused($focus, equals: .password)
                    .onSubmit { mailImport.scanAccountScreen() }
                    .accessibilityIdentifier("import.emailPassword")
            }
        }
        .disabled(signingIn)
    }

    private func placeholder(_ text: String) -> Text { Text(text).foregroundStyle(DS.Palette.inkDisabled) }

    private func fieldRow<F: View>(_ name: String, hint: String?, isFocused: Bool = false, @ViewBuilder field: () -> F) -> some View {
        HStack(spacing: 14) {
            Text(name)
                .dsLabel()
                .frame(width: 112, alignment: .leading)
                .accessibilityHidden(true)
            EmailFieldBox(border: DS.Palette.line, isFocused: isFocused) {
                field()
                    .font(DSFonts.font(DSFonts.monoRegular, size: 14))
                    .autocorrectionDisabled()
                    .accessibilityLabel(name)
            }
            Text(hint ?? "")
                .dsStyle(.label)
                .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                .foregroundStyle(DS.Palette.inkDisabled)
                .frame(width: 84, alignment: .trailing)
                .accessibilityHidden(hint == nil)
        }
        .frame(minHeight: 50)
        .padding(.vertical, 8)
    }

    private func remember(_ form: EmailAccountForm) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(P.rememberTitle)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                Text(P.rememberDetail(form.remember))
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            Toggle(P.rememberTitle, isOn: binding.remember)
                .dsSwitch()
                .disabled(signingIn)
                .accessibilityLabel(P.rememberTitle)
                .accessibilityHint(P.rememberDetail(form.remember))
                .accessibilityIdentifier("import.emailRemember")
        }
        .frame(minHeight: 58)
        .padding(.vertical, 11)
    }
}

/// The account screen's footer: what a scan reads, and Scan ("Signing in…" while it signs in).
struct EmailAccountFooter: View {
    let mailImport: MailImport

    var body: some View {
        let signingIn = mailImport.finder.phase == .connecting
        let ready = mailImport.setup.form.map(EmailSetupPresentation.canScan) ?? false
        HStack(spacing: 10) {
            Text(EmailSetupPresentation.footer)
                .dsStyle(.label)
                .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                .foregroundStyle(DS.Palette.inkMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if signingIn {
                ProgressView().controlSize(.small)
                Button("Cancel") { mailImport.finder.cancel() }
                    .buttonStyle(DSSecondaryButtonStyle(height: 34))
                    .dsFocusRing(Capsule())
                    .accessibilityLabel("Stop signing in")
            }
            Button(EmailSetupPresentation.scanButton(signingIn: signingIn)) { mailImport.scanAccountScreen() }
                .buttonStyle(DSPrimaryButtonStyle(height: 34))
                .dsFocusRing(Capsule())
                .disabled(!ready || signingIn)
                .accessibilityIdentifier("import.emailAccountScan")
        }
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .frame(height: DS.Size.bottomBar)
    }
}

/// A quiet text button for removing: `inkMuted` with no border, `danger` on a `bg300`
/// capsule while the pointer is over it.
struct QuietRemoveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            let lit = isEnabled && (isHovering || configuration.isPressed)
            configuration.label
                .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                .foregroundStyle(!isEnabled ? DS.Palette.inkDisabled : lit ? DS.Palette.danger : DS.Palette.inkMuted)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(lit ? DS.Palette.bg300 : .clear))
                .contentShape(Capsule())
                .onHover { isHovering = $0 }
        }
    }
}

/// A step's link pill. Leading: filled `accent` with an `accentInk` label in Geist Medium and
/// an `accent` border, with a 2pt ring in `accent` at 45% outside it while Return opens it.
/// Otherwise the outline pill, as `DSSecondaryButtonStyle` draws it.
struct EmailLinkButtonStyle: ButtonStyle {
    let leads: Bool
    var ring = false

    func makeBody(configuration: Configuration) -> some View {
        if leads {
            Lead(configuration: configuration, ring: ring)
        } else {
            DSSecondaryButtonStyle(height: 30, sidePadding: 14).makeBody(configuration: configuration)
        }
    }

    private struct Lead: View {
        static let text = DSTextStyle(face: DSFonts.sansMedium, size: 15, lineHeight: 20, tracking: 0, uppercase: false, tabular: false)
        let configuration: ButtonStyleConfiguration
        let ring: Bool
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .dsStyle(Self.text)
                .foregroundStyle(DS.Palette.accentInk)
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .frame(height: 30)
                .background(
                    Capsule().fill(DS.Palette.accent)
                        .brightness(configuration.isPressed ? -0.08 : isHovering ? 0.04 : 0)
                )
                .overlay(Capsule().strokeBorder(DS.Palette.accent, lineWidth: DS.hairline))
                .overlay {
                    Capsule()
                        .inset(by: -3)
                        .stroke(DS.Palette.accent.opacity(0.45), lineWidth: 2)
                        .opacity(ring ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: ring)
        }
    }
}
