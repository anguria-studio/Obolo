import Foundation
import Observation
import OSLog

/// The email accounts Import reads, and the setup that adds one: the Start screen's address
/// field with its lookup, and the Email account screen. The scans themselves run through
/// `MailImport` and `MailFinder`.
///
/// The store and the resolver are parameters: the app passes the Keychain and the system
/// resolver; tests and the demo pass in-memory ones that touch neither.
@MainActor @Observable
public final class EmailSetup {
    typealias P = EmailSetupPresentation

    @ObservationIgnored public private(set) var store: any EmailAccountStore
    @ObservationIgnored public private(set) var resolver: any EmailDNSResolver
    /// The saved accounts, oldest first.
    public private(set) var accounts: [SavedEmailAccount] = []
    /// The Start screen's address field.
    public var address = "" {
        didSet { if address != oldValue { addressChanged() } }
    }
    /// The lookup of the address's domain, when it is outside the table.
    public private(set) var lookup: EmailSetupPresentation.StartLookup = .none
    /// The Email account screen, while it is open.
    public var form: EmailAccountForm?
    /// The account screen's error line, in place under the steps or the fields.
    public var formError: String?
    /// Start's error line, for saved accounts that could not be reached. Apart from the
    /// scan's own error, so a failed sign-in never touches the last results' notice.
    public var startError: String?
    /// How long the field waits after typing stops before it looks a domain up.
    @ObservationIgnored public var lookupDelay: Duration = .milliseconds(600)
    @ObservationIgnored private var lookupTask: Task<Void, Never>?
    @ObservationIgnored private var pendingOpen = false
    nonisolated private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview",
                                                category: "EmailSetup")

    public init(store: any EmailAccountStore, resolver: any EmailDNSResolver) {
        self.store = store
        self.resolver = resolver
        accounts = store.accounts()
    }

    /// The demo's: invented accounts, in memory, and no DNS.
    public func replace(store: any EmailAccountStore, resolver: any EmailDNSResolver) {
        lookupTask?.cancel()
        lookupTask = nil
        pendingOpen = false
        self.store = store
        self.resolver = resolver
        reload()
    }

    public func reload() { accounts = store.accounts() }

    public var startLine: EmailSetupPresentation.StartLine { P.startLine(address: address, lookup: lookup) }

    // MARK: Start

    private func addressChanged() {
        lookupTask?.cancel()
        lookupTask = nil
        pendingOpen = false
        guard let domain = P.domainToLookUp(address) else {
            lookup = .none
            return
        }
        if case .done(let known, _) = lookup, known == domain { return }
        lookup = .none
        let delay = lookupDelay
        lookupTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.runLookup(domain)
        }
    }

    private func runLookup(_ domain: String) async {
        lookup = .checking(domain: domain)
        let result = await EmailDiscovery.lookUp(domain, resolver: resolver)
        guard !Task.isCancelled, P.domainToLookUp(address) == domain else { return }
        lookup = .done(domain: domain, result)
        let shouldOpen = pendingOpen
        pendingOpen = false
        if shouldOpen { setUp() }
    }

    /// Set up: the account screen for the address. A domain outside the table is looked up
    /// first, at once if typing has not settled yet.
    public func setUp() {
        guard startLine.setUpEnabled else { return }
        switch EmailProviders.recognise(address) {
        case .provider(let provider):
            open(EmailAccountForm(address: address, provider: provider))
        case .lookUp(let domain):
            if case .done(let known, let result) = lookup, known == domain {
                open(EmailAccountForm(address: address, provider: nil, lookup: result))
            } else if case .checking(let checked) = lookup, checked == domain {
                // Coalesce with the in-flight lookup instead of cancelling and restarting DNS.
                pendingOpen = true
            } else {
                lookupTask?.cancel()
                pendingOpen = true
                lookupTask = Task { [weak self] in await self?.runLookup(domain) }
            }
        case .incomplete, .microsoftPersonal, .noPublicIMAP:
            return
        }
    }

    public func open(_ form: EmailAccountForm, error: String? = nil) {
        self.form = form
        formError = error
    }

    /// ‹ Import and Change: back to Start. The password typed goes with the form.
    public func closeForm() {
        lookupTask?.cancel()
        lookupTask = nil
        pendingOpen = false
        form = nil
        formError = nil
    }

    // MARK: Saved accounts

    /// The saved accounts with their passwords, for a scan. An account whose Keychain item
    /// has no password any more is returned in `missing`; a Keychain access error is returned
    /// in `keychainError` so the UI surfaces it instead of pretending the password vanished.
    public func savedForScan() -> (accounts: [EmailAccount], saved: [SavedEmailAccount], missing: SavedEmailAccount?, keychainError: String?) {
        reload()
        var ready = [EmailAccount]()
        var saved = [SavedEmailAccount]()
        for account in accounts {
            switch store.passwordLookup(for: account.id) {
            case .found(let password) where !password.isEmpty:
                ready.append(account.emailAccount(password: password))
                saved.append(account)
            case .found, .notFound:
                return ([], [], account, nil)
            case .failed:
                return ([], [], nil, P.keychainErrorLine(address: account.address))
            }
        }
        return (ready, saved, nil, nil)
    }

    /// After a sign-in from the account screen: remembered, or (Remember off) forgotten,
    /// including any earlier save of the same address.
    public func signedIn(_ form: EmailAccountForm, account: EmailAccount, now: Date) {
        let id = SavedEmailAccount.id(for: form.address)
        let old = accounts.first { $0.id == id }
        do {
            if form.remember {
                try store.save(P.saved(form, account: account, now: now, keeping: old), password: account.password)
            } else {
                try store.remove(id: id)
            }
        } catch {
            Self.log.error("Email account Keychain update failed: \(error.localizedDescription, privacy: .public)")
            startError = form.remember
                ? "\(form.address): Obolo signed in, but couldn’t save the password in your Keychain."
                : "\(form.address): Obolo couldn’t remove the earlier saved password from your Keychain."
        }
        reload()
        closeForm()
        address = ""
    }

    /// A scan that read these addresses ended: their "last read" moves to `date`.
    public func markRead(_ addresses: [String], at date: Date) {
        let ids = Set(addresses.map(SavedEmailAccount.id(for:)))
        for var account in accounts where ids.contains(account.id) {
            account.lastRead = date
            try? store.update(account)
        }
        reload()
    }

    /// Settings › Data's Remove…: the Keychain item, and with it everything kept about it.
    public func remove(_ account: SavedEmailAccount) {
        do {
            try store.remove(id: account.id)
        } catch {
            Self.log.error("Email account not removed: \(error.localizedDescription, privacy: .public)")
            startError = "\(account.address): Obolo couldn’t remove this password from your Keychain."
        }
        if form?.savedID == account.id { closeForm() }
        reload()
    }

    public func isSaved(_ address: String) -> Bool { accounts.contains { $0.id == SavedEmailAccount.id(for: address) } }
}
