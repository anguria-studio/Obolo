import Foundation

/// An email account Import remembers: everything but the password, which lives only in the
/// Keychain item (`EmailAccountStore`).
public struct SavedEmailAccount: Codable, Sendable, Equatable, Identifiable {
    public var address: String
    /// Nil for a server the user typed or Obolo guessed.
    public var providerID: EmailProvider.ID?
    public var host: String
    public var port: Int
    public var userName: String
    /// When it was saved: the order of the list.
    public var added: Date
    /// When a scan that read it last ended; nil before one has.
    public var lastRead: Date?

    public init(address: String, providerID: EmailProvider.ID?, host: String, port: Int, userName: String, added: Date, lastRead: Date?) {
        self.address = address
        self.providerID = providerID
        self.host = host
        self.port = port
        self.userName = userName
        self.added = added
        self.lastRead = lastRead
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        address = try container.decode(String.self, forKey: .address)
        // Resilient decoding: an unknown future providerID falls back to nil instead of hiding the saved account.
        providerID = try? container.decodeIfPresent(EmailProvider.ID.self, forKey: .providerID)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        userName = try container.decode(String.self, forKey: .userName)
        added = try container.decode(Date.self, forKey: .added)
        lastRead = try container.decodeIfPresent(Date.self, forKey: .lastRead)
    }

    /// The Keychain item's account name: the address, lowercased.
    public var id: String { Self.id(for: address) }
    public var provider: EmailProvider? { providerID.map(EmailProvider.with) }

    public static func id(for address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func emailAccount(password: String) -> EmailAccount {
        EmailAccount(host: host, port: port, username: userName, password: password, address: address)
    }
}

/// What the Email account screen holds while the user fills it in. Pure data: the screen
/// edits it, `EmailSetupPresentation` reads it.
public struct EmailAccountForm: Equatable, Sendable {
    public var address: String
    /// The recognised provider; nil for any other server.
    public var provider: EmailProvider?
    public var host: String
    public var port: String
    public var userName: String
    public var password = ""
    public var remember = true
    /// Obolo filled the server in from the domain's DNS records.
    public var guessed = false
    /// The account is saved already: a scan after a failed sign-in replaces its password.
    public var savedID: String?

    /// A form for `address`, from what the Start screen worked out. `lookup` is the DNS
    /// lookup's answer for a domain outside the table; nil when there was none.
    public init(address: String, provider: EmailProvider?, lookup: EmailLookupResult? = nil) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        self.address = address
        var provider = provider
        if provider == nil, case .provider(let hosted) = lookup { provider = hosted }
        self.provider = provider
        if let provider {
            let isCustomICloud = provider.id == .icloud && EmailProviders.provider(forDomain: EmailProviders.domain(of: address) ?? "") == nil
            host = provider.host
            port = String(provider.port)
            // iCloud+ custom domains authenticate with the user's primary iCloud account, not the custom address.
            userName = isCustomICloud ? "" : provider.userName(for: address)
        } else {
            if case .server(let host, let port) = lookup {
                self.host = host
                self.port = String(port)
                guessed = true
            } else {
                host = ""
                port = "993"
            }
            userName = address
        }
    }

    /// The form for a saved account whose sign-in failed: everything but the password.
    public init(saved: SavedEmailAccount) {
        address = saved.address
        provider = saved.provider
        host = saved.host
        port = String(saved.port)
        userName = saved.userName
        savedID = saved.id
    }

    public var domain: String { EmailProviders.domain(of: address) ?? address }

    /// True when a recognised provider needs an explicit IMAP user name (iCloud+ custom domains
    /// authenticate with the primary iCloud account rather than the custom domain address).
    public var needsEditableUserName: Bool {
        provider?.id == .icloud && EmailProviders.provider(forDomain: domain) == nil
    }
}

extension EmailAccountForm: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "EmailAccountForm(\(address) at \(host):\(port))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["address": address, "provider": provider?.id.rawValue as Any,
                                "host": host, "port": port, "userName": userName,
                                "remember": remember, "guessed": guessed, "savedID": savedID as Any],
               displayStyle: .struct)
    }
}

/// The Email setup's words and decisions: the Start screen's Email card, the Email account
/// screen, and Settings › Data's rows. Pure, so tests check each one.
public enum EmailSetupPresentation {
    // MARK: Start

    public static let intro = "Obolo reads receipts, renewals and invoices from your email and files, and suggests what you pay for. You add each one yourself."
    public static let privacyNote = "To read your email, Obolo connects only to your mail server, read-only, and Apple Intelligence reads everything on \(ImportDevice.thisDevice). It keeps the subscriptions you add and the last scan’s results, never whole emails or files."
    public static let defaultLine = "Gmail, iCloud, Fastmail, Yahoo and most others. Read-only, over IMAP."
    public static let outlookLine = "Outlook, Hotmail and Live can’t be read yet: Microsoft turned off app passwords for personal accounts. Import your invoices as PDF below instead."

    public static func microsoft365Line(_ domain: String) -> String {
        "\(domain)’s email is on Microsoft 365, which can’t be read with a password yet. Import your invoices as PDF below instead."
    }

    public static func noPublicIMAPLine(_ provider: String) -> String {
        "\(provider) doesn’t offer direct IMAP access. Import your invoices as PDF below instead."
    }

    public static func checkingLine(_ domain: String) -> String { "Checking \(domain)…" }
    public static func lookUpLine(_ domain: String) -> String { "Obolo will look up the mail server for \(domain)" }
    public static func serverFoundLine(_ host: String) -> String { "Mail server found: \(host)" }
    public static func manualServerLine(_ domain: String) -> String { "Enter mail server details for \(domain)" }

    /// The lookup of a domain outside the table, as the Start screen holds it.
    public enum StartLookup: Equatable, Sendable {
        case none
        case checking(domain: String)
        case done(domain: String, EmailLookupResult)
    }

    /// The line under the address field, and what it does to Set up.
    public struct StartLine: Equatable, Sendable {
        public enum Tone: Equatable, Sendable { case muted, warning }
        public let text: String
        public let tone: Tone
        /// Set up is off: the address can't be read, or is not complete.
        public let setUpEnabled: Bool
        /// Announced as an alert, with the field's border in the warning colour.
        public var isAlert: Bool { tone == .warning }
    }

    public static func startLine(address: String, lookup: StartLookup) -> StartLine {
        switch EmailProviders.recognise(address) {
        case .incomplete:
            return StartLine(text: defaultLine, tone: .muted, setUpEnabled: false)
        case .microsoftPersonal:
            return StartLine(text: outlookLine, tone: .warning, setUpEnabled: false)
        case .noPublicIMAP(let provider):
            return StartLine(text: noPublicIMAPLine(provider), tone: .warning, setUpEnabled: false)
        case .provider(let provider):
            return StartLine(text: provider.startLine, tone: .muted, setUpEnabled: true)
        case .lookUp(let domain):
            switch lookup {
            case .checking(let checked) where checked == domain:
                return StartLine(text: checkingLine(domain), tone: .muted, setUpEnabled: true)
            case .done(let checked, let result) where checked == domain:
                switch result {
                case .microsoft365: return StartLine(text: microsoft365Line(domain), tone: .warning, setUpEnabled: false)
                case .noPublicIMAP(let provider): return StartLine(text: noPublicIMAPLine(provider), tone: .warning, setUpEnabled: false)
                case .provider(let provider): return StartLine(text: provider.startLine, tone: .muted, setUpEnabled: true)
                case .server(let host, _): return StartLine(text: serverFoundLine(host), tone: .muted, setUpEnabled: true)
                case .notFound: return StartLine(text: manualServerLine(domain), tone: .muted, setUpEnabled: true)
                }
            default:
                return StartLine(text: lookUpLine(domain), tone: .muted, setUpEnabled: true)
            }
        }
    }

    /// The domain the Start screen should look up for `address`, once it is complete; nil for
    /// one in the table, a Microsoft one, or an incomplete address.
    public static func domainToLookUp(_ address: String) -> String? {
        if case .lookUp(let domain) = EmailProviders.recognise(address) { return domain }
        return nil
    }

    public static func addressPlaceholder(hasAccounts: Bool) -> String { hasAccounts ? "Add another address" : "you@example.com" }

    /// Set up is the accent button only while no account is saved.
    public static func setUpIsPrimary(hasAccounts: Bool) -> Bool { !hasAccounts }

    /// The tile's letter for a saved account: the provider's, "@" for any other server.
    public static func mark(_ provider: EmailProvider?) -> String { provider?.mark ?? "@" }

    /// "Gmail · password in Keychain · last read 3 Dec"; without "last read" before any scan.
    public static func savedLabel(_ account: SavedEmailAccount, now: Date, locale: Locale = .current,
                           timeZone: TimeZone = .current) -> String {
        var parts = [account.provider?.name ?? account.host, "password in Keychain"]
        if let read = account.lastRead {
            parts.append("last read " + MailFinderPresentation.readDay(read, now: now, locale: locale, timeZone: timeZone))
        }
        return parts.joined(separator: " · ")
    }

    /// The newest "last read" of `accounts`.
    public static func lastRead(_ accounts: [SavedEmailAccount]) -> Date? { accounts.compactMap(\.lastRead).max() }

    /// "2 accounts · last read 3 Dec": the row over Scan all.
    public static func scanAllLabel(_ accounts: [SavedEmailAccount], now: Date, locale: Locale = .current,
                             timeZone: TimeZone = .current) -> String {
        let count = "\(accounts.count) accounts"
        guard let read = lastRead(accounts) else { return count }
        return count + " · last read " + MailFinderPresentation.readDay(read, now: now, locale: locale, timeZone: timeZone)
    }

    /// One saved account: Scan on its row. Two or more: one Scan all row under them.
    public static func showsScanAll(accountCount: Int) -> Bool { accountCount > 1 }

    // MARK: Email account screen

    public static let screenTitle = "Email account"
    public static let otherTitle = "Mail server · check it before you scan"
    public static let footer = "All received mail · the last 2 years"
    public static let rememberTitle = "Remember in Keychain"

    /// "Gmail · imap.gmail.com · 993", or "Provider not recognised".
    public static func serverLabel(_ form: EmailAccountForm) -> String {
        guard let provider = form.provider else { return "Provider not recognised" }
        return "\(provider.name) · \(provider.host) · \(provider.port)"
    }

    public static func rememberDetail(_ on: Bool) -> String {
        on ? "So you can scan again without making a new password. Remove it any time in Settings › Data."
            : "Off: Obolo forgets the password when this scan ends, and asks again next time."
    }

    /// The note by the lock, under the cards.
    public static func lockNote(_ provider: EmailProvider?) -> String {
        let to = provider?.company ?? "your mail server"
        let base = "Obolo opens your mailboxes read-only, straight from \(ImportDevice.thisDevice) to \(to). It can’t send, delete, move or mark anything as read."
        guard let revoke = provider?.revoke else { return base }
        return base + " " + revoke
    }

    /// The note under an unrecognised provider's fields.
    public static func otherNote(domain: String, guessed: Bool) -> String {
        guessed
            ? "Obolo guessed this server from \(domain)’s settings. Your password is only sent to the server shown here. If your provider offers app passwords, use one instead of your main password."
            : "Obolo couldn’t find \(domain)’s mail server. Ask your provider for its IMAP server name. Your password is only sent to the server shown here."
    }

    public static func otherFields(guessed: Bool) -> (serverPlaceholder: String, serverHint: String?) {
        ("imap.example.com", guessed ? "Guessed" : nil)
    }

    /// The password as it is sent. Only for providers whose app passwords are 16 letters are
    /// spaces and dashes tidied; iCloud Mail expects its canonical `xxxx-xxxx-xxxx-xxxx` form,
    /// while Gmail/Yahoo/Fastmail strip spaces and dashes. Any other password is sent as typed.
    public static func normalisedPassword(_ password: String, provider: EmailProvider?) -> String {
        guard let provider, provider.isSixteenLetters else { return password }
        let stripped = String(password.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "-" }
            .map(Character.init))
        if provider.formatsHyphenated, stripped.count == 16 {
            let chars = Array(stripped)
            return stride(from: 0, to: 16, by: 4).map { String(chars[$0..<($0 + 4)]) }.joined(separator: "-")
        }
        return stripped
    }

    public static func port(_ text: String) -> Int? {
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else { return nil }
        return port
    }

    /// Scan is on once the form can sign in.
    public static func canScan(_ form: EmailAccountForm) -> Bool {
        let password = normalisedPassword(form.password, provider: form.provider)
        if let provider = form.provider {
            let passwordReady: Bool
            if provider.isSixteenLetters {
                let rawCount = password.filter { $0 != "-" }.count
                passwordReady = rawCount == 16
            } else {
                passwordReady = !password.isEmpty
            }
            if form.needsEditableUserName {
                return passwordReady && !form.userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return passwordReady
        }
        return !password.isEmpty
            && EmailLookup.isValidHost(form.host)
            && !form.userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && port(form.port) != nil
    }

    /// The account the form signs in with; nil while it can't.
    public static func account(_ form: EmailAccountForm) -> EmailAccount? {
        guard canScan(form), let port = port(form.port) else { return nil }
        return EmailAccount(host: EmailLookup.normalised(form.host), port: port,
                            username: form.userName.trimmingCharacters(in: .whitespacesAndNewlines),
                            password: normalisedPassword(form.password, provider: form.provider), address: form.address)
    }

    /// What the account screen saves after a sign-in, password apart.
    public static func saved(_ form: EmailAccountForm, account: EmailAccount, now: Date, keeping old: SavedEmailAccount? = nil) -> SavedEmailAccount {
        SavedEmailAccount(address: form.address, providerID: form.provider?.id, host: account.host, port: account.port,
                          userName: account.username, added: old?.added ?? now, lastRead: old?.lastRead)
    }

    /// "Signing in…" while the sign-in runs.
    public static func scanButton(signingIn: Bool) -> String { signingIn ? "Signing in…" : "Scan" }

    // MARK: Errors

    /// The line the account screen (or Start, for a saved account that could not be reached)
    /// shows for a failed sign-in. Never includes what the server said: that can echo input.
    public static func errorLine(_ error: Error, provider: EmailProvider?, port: Int) -> String {
        guard let error = error as? EmailError else { return unreachable }
        switch error {
        case .signInRefused:
            if let provider, provider.isSixteenLetters {
                let what = provider.id == .fastmail ? "characters" : "letters"
                return "\(provider.company) didn’t accept this password. Check you copied all 16 \(what), or make a new one."
            }
            return "The server didn’t accept this user name or password."
        case .passwordSignInNotAllowed:
            return "Your organisation doesn’t allow app passwords on this account. Ask your admin, or import your invoices as PDF instead."
        case .appPasswordRequired:
            return "This provider needs an app password, not your main password."
        case .serverNotFound:
            return "Obolo couldn’t find this server. Check the server name."
        case .couldNotConnect, .timedOut, .connectionLost:
            return unreachable
        case .certificateNotTrusted:
            return "The server’s security certificate isn’t trusted, so Obolo didn’t send your password."
        case .unexpectedServer:
            return "This server didn’t answer as a mail server on port \(port)."
        case .serverUnavailable:
            return "The mail server is unavailable right now. Try again later."
        case .messageUnavailable, .commandRejected, .unreadableResponse, .forbiddenCommand:
            return "The mail server answered in a way Obolo couldn’t read. Try again later."
        }
    }

    public static let unreachable = "Obolo couldn’t reach the server. Check your connection and the server name."

    /// A failure the user fixes on the account screen (the password or the account); any other
    /// failure of a saved account is shown on Start.
    public static func needsAccountScreen(_ error: Error) -> Bool {
        switch error as? EmailError {
        case .signInRefused, .appPasswordRequired, .passwordSignInNotAllowed: true
        default: false
        }
    }

    /// The Start screen's line for a saved account that failed in another way: "you@…: Obolo
    /// couldn’t reach the server…".
    public static func startError(address: String, error: Error, provider: EmailProvider?, port: Int) -> String {
        "\(address): " + errorLine(error, provider: provider, port: port)
    }

    public static func keychainErrorLine(address: String) -> String {
        "\(address): Obolo couldn’t access its password in your Keychain. Unlock your Keychain or allow access and try again."
    }

    // MARK: Pages

    /// What Import shows.
    public enum Page: Equatable, Sendable { case start, account, results }

    /// Start until a scan has begun, then the scan and its results. Start comes back over
    /// results when asked for (`showsStart`: New scan, an account to fix), never over a scan
    /// that reads. The account screen is Start's, while its form is open.
    public static func page(screen: MailFinderPresentation.Screen, showsStart: Bool, phase: MailFinder.Phase,
                     formOpen: Bool) -> Page {
        let start = screen == .start || (showsStart && phase != .scanning)
        guard start else { return .results }
        return formOpen ? .account : .start
    }

    /// Whether Start is over results that are kept, so ‹ goes back to them rather than out
    /// of Import. Not while signing in: that is Start's own, as on a first scan.
    public static func startCoversResults(screen: MailFinderPresentation.Screen, page: Page) -> Bool {
        page == .start && screen == .results
    }

    /// The top bar's ‹ title over Start when results are kept.
    public static let backToResults = "Results"

    // MARK: Kept results

    /// What the kept results call an email account that is not saved: its address is not
    /// kept once the account is forgotten.
    public static let forgottenAccount = "Email account"

    /// An account's name as the kept results store it: an address only while its account is
    /// saved. Names that are not addresses (Mail's account names, from older results) stay.
    public static func storedAccountName(_ name: String, saved: Bool) -> String {
        saved || !name.contains("@") ? name : forgottenAccount
    }

    // MARK: Settings › Data

    public static let settingsTitle = "Email"
    public static let settingsButton = "Scan email…"

    /// "you@gmail.com, read-only over IMAP. Receipts, renewals and price changes. Last read 3 Dec."
    public static func settingsDescription(_ accounts: [SavedEmailAccount], now: Date, locale: Locale = .current,
                                    timeZone: TimeZone = .current) -> String {
        let read = lastRead(accounts).map { " Last read " + MailFinderPresentation.readDay($0, now: now, locale: locale, timeZone: timeZone) + "." } ?? ""
        let who: String
        switch accounts.count {
        case 0: return "Gmail, iCloud, Fastmail, Yahoo and most others, read-only over IMAP. Receipts, renewals and price changes."
        case 1: who = accounts[0].address
        case 2: who = "\(accounts[0].address) and \(accounts[1].address)"
        default: who = "\(accounts.count) accounts"
        }
        return "\(who), read-only over IMAP. Receipts, renewals and price changes." + read
    }

    /// "Gmail · app password in Keychain. Removing it deletes the password from this Mac; revoke it at Google too."
    public static func settingsAccountDescription(_ account: SavedEmailAccount) -> String {
        let provider = account.provider
        let kind = provider?.usesAppPassword == true ? "app password" : "password"
        let base = "\(provider?.name ?? account.host) · \(kind) in Keychain. Removing it deletes the password from \(ImportDevice.thisDevice)"
        guard let revoke = provider?.revokeShort else { return base + "." }
        return base + "; " + revoke + "."
    }

    public static func removeTitle(_ account: SavedEmailAccount) -> String { "Remove \(account.address)?" }

    /// Remove… on a saved account's row, and what VoiceOver reads for it.
    public static let removeButton = "Remove…"
    public static func removeLabel(_ account: SavedEmailAccount) -> String { "Remove \(account.address)…" }

    /// Remove…'s message, the same in Settings › Data and on Import's Start.
    public static func removeMessage(_ account: SavedEmailAccount) -> String { removeMessage(account.provider) }

    /// "Obolo deletes its saved password from Keychain. To stop it working entirely, revoke the
    /// app password in your Google account." Only the first sentence for a provider whose
    /// pages say nothing about revoking, and for a server the user typed.
    public static func removeMessage(_ provider: EmailProvider?) -> String {
        let base = "Obolo deletes its saved password from Keychain."
        guard let provider, provider.revoke != nil else { return base }
        let kind = provider.usesAppPassword ? provider.fieldLabel.lowercased() : "password"
        return base + " To stop it working entirely, revoke the \(kind) in your \(revokePlace(provider))."
    }

    /// Where the provider's passwords are revoked: "Google account", "Apple Account" for iCloud (Apple’s own name for it).
    public static func revokePlace(_ provider: EmailProvider) -> String {
        provider.company == "Apple" ? "Apple Account" : "\(provider.company) account"
    }
}

/// Which of the account screen's steps leads, for one account: on arrival the first step with
/// a link is the accent button and Return opens it; once the user comes back to Obolo after
/// opening it, it is ticked and the next link step leads, until none is left and the keyboard
/// focus goes to the form. Typing or pasting a password ticks every link step at once. Pure,
/// so tests check each decision; the screen holds one and only draws from it.
public struct EmailSetupLead: Equatable, Sendable {
    /// A step's mark in its circle.
    public enum Mark: Equatable, Sendable {
        /// The step's number, from 1.
        case number(Int)
        /// A tick: the step is done.
        case done
    }

    /// A link button's look: the accent pill that leads, or the plain outline one.
    public enum ButtonLook: Equatable, Sendable { case lead, plain }

    /// The password box's border.
    public enum FieldBorder: Equatable, Sendable { case accent, lineStrong }

    /// Where the keyboard focus belongs: a link step's button (Return opens it), or a field.
    public enum Focus: Equatable, Sendable {
        case linkStep(Int)
        case password, userName, host
    }

    /// The provider's steps; empty for a server the user types.
    public let steps: [EmailProvider.Step]
    /// Link steps opened since the app last became active.
    private(set) var pending: Set<Int> = []
    /// Link steps that are done.
    private(set) var ticked: Set<Int> = []

    public init(steps: [EmailProvider.Step]) { self.steps = steps }

    /// The lead for `form`'s provider; none for a server the user types.
    public init(form: EmailAccountForm?) { self.init(steps: form?.provider?.steps ?? []) }

    /// The steps with a button that opens a page, in order.
    public var linkSteps: [Int] { steps.indices.filter { steps[$0].button != nil && steps[$0].url != nil } }

    /// The first link step not yet ticked; nil once every one is.
    public var lead: Int? { linkSteps.first { !ticked.contains($0) } }

    // MARK: Events

    /// The user opened step `index`'s link (a second try on a ticked step too).
    public mutating func opened(_ index: Int) {
        guard linkSteps.contains(index) else { return }
        pending.insert(index)
    }

    /// The app became active again: every link opened since the last time is ticked. True
    /// when the user came back from one, so the screen moves the focus on.
    @discardableResult
    public mutating func becameActive() -> Bool {
        guard !pending.isEmpty else { return false }
        ticked.formUnion(pending)
        pending.removeAll()
        return true
    }

    /// The password field now holds `text`: anything in it ticks every link step, since the
    /// user plainly has the password already. Emptying it again ticks nothing back.
    public mutating func typed(_ text: String) {
        guard !text.isEmpty else { return }
        ticked.formUnion(linkSteps)
    }

    /// Back to arrival, for another account or provider.
    public mutating func reset(steps: [EmailProvider.Step]) { self = EmailSetupLead(steps: steps) }

    // MARK: Decisions

    /// A link step is ticked once done; every other step keeps its number.
    public func mark(_ index: Int) -> Mark { ticked.contains(index) ? .done : .number(index + 1) }

    /// The leading link step is the accent pill; the others, ticked or waiting, are plain.
    public func buttonLook(_ index: Int) -> ButtonLook { index == lead ? .lead : .plain }

    /// The link step that Return opens: the lead, while no field is being edited, so Return in
    /// a field stays the field's.
    public func returnOpens(editing: Bool) -> Int? { editing ? nil : lead }

    /// The lead's ring (2pt accent at 45%) shows while Return opens it.
    public func showsRing(_ index: Int, editing: Bool) -> Bool { returnOpens(editing: editing) == index }

    /// The password box is the accent while it has the focus and is empty, so ⌘V is the
    /// next thing to do; otherwise `lineStrong`.
    public func fieldBorder(focused: Bool, password: String) -> FieldBorder {
        focused && password.isEmpty ? .accent : .lineStrong
    }

    /// Where the focus belongs: the lead step while there is one, else the form's first field
    /// to fill in.
    public func focus(_ form: EmailAccountForm) -> Focus {
        if let lead { return .linkStep(lead) }
        return Self.formFocus(form)
    }

    /// The form's first field: the password of a saved account, the iCloud address of an
    /// iCloud+ custom domain until it is filled, the server of one Obolo doesn't know, else
    /// the password.
    public static func formFocus(_ form: EmailAccountForm) -> Focus {
        if form.savedID != nil { return .password }
        if form.needsEditableUserName {
            return form.userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .userName : .password
        }
        return form.provider == nil ? .host : .password
    }

    /// Return in the password field scans once Scan is on (16 letters for an app password
    /// that has them, spaces and dashes aside); before that it does nothing.
    public static func returnScans(_ form: EmailAccountForm) -> Bool { EmailSetupPresentation.canScan(form) }

    // MARK: VoiceOver

    /// "Step 1: Create an app password. Call it “Obolo”.", or "Step 1, done: …" once ticked.
    public func stepLabel(_ index: Int) -> String {
        let step = steps[index]
        let done = ticked.contains(index) ? ", done" : ""
        return "Step \(index + 1)\(done): \(step.title). \(step.detail)"
    }

    /// "Open Google, opens in your browser".
    public func buttonLabel(_ index: Int) -> String { "\(steps[index].button ?? ""), opens in your browser" }
}
