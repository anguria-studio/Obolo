import Foundation

// The email providers Import knows by name, and how an address is recognised: by its domain
// first, then (for any other domain) by what the domain's DNS records say. General for any
// user: nothing here depends on one mailbox.
//
// Every server name, user-name rule and password page comes from the provider's own public
// help pages (see each entry). A provider whose details could not be confirmed is left out,
// and its addresses go through the lookup like any other domain.

/// One provider Import knows.
public struct EmailProvider: Sendable, Equatable, Identifiable {
    public enum ID: String, Codable, Sendable, CaseIterable {
        case gmail, googleWorkspace, icloud, fastmail, yahoo, gmxNet, gmxCom, webDe, libero, aruba
    }

    /// How the IMAP user name is made from the address.
    public enum UserName: Sendable, Equatable {
        /// The whole address.
        case address
        /// What comes before the "@".
        case localPart
    }

    /// What the user types into the password field.
    public enum Password: Sendable, Equatable {
        /// An app password, always. `sixteen`: the provider's are 16 letters or digits, shown in
        /// groups, so spaces and dashes are stripped and the length is checked. `hyphenated`:
        /// the server expects the canonical `xxxx-xxxx-xxxx-xxxx` form (iCloud Mail).
        case appPassword(sixteen: Bool, hyphenated: Bool = false)
        /// The mailbox password, or an app password when the account uses two-step sign-in.
        case mailboxPassword
    }

    /// One numbered step of the account screen. The last one holds the password field.
    public struct Step: Sendable, Equatable {
        public let title: String
        public let detail: String
        /// The button that opens the provider's page, with its link.
        public var button: String? = nil
        public var url: URL? = nil

        public init(title: String, detail: String, button: String? = nil, url: URL? = nil) {
            self.title = title
            self.detail = detail
            self.button = button
            self.url = url
        }
    }

    public let id: ID
    /// "Gmail", "iCloud Mail".
    public let name: String
    /// The tile's letter.
    public let mark: String
    public let host: String
    public var port = 993
    public let userName: UserName
    public let password: Password
    /// Who runs the server, in "straight from this Mac to Google" and "Google didn’t accept".
    public let company: String
    /// The Start screen's line under the address field.
    public let startLine: String
    /// The label over the steps: "Connect with an app password".
    public let stepsTitle: String
    public let steps: [Step]
    /// The password field's placeholder and accessibility label.
    public let fieldPlaceholder: String
    public let fieldLabel: String
    /// "You can revoke the password in your Google Account at any time."; nil where the
    /// provider's pages do not say how.
    public let revoke: String?
    /// Settings › Data: "revoke it at Google too"; nil with nothing to revoke.
    public let revokeShort: String?

    public var isSixteenLetters: Bool {
        if case .appPassword(let sixteen, _) = password { sixteen } else { false }
    }
    public var formatsHyphenated: Bool {
        if case .appPassword(_, let hyphenated) = password { hyphenated } else { false }
    }
    public var usesAppPassword: Bool { if case .appPassword = password { true } else { false } }

    public func userName(for address: String) -> String {
        switch userName {
        case .address: address
        case .localPart: String(address.prefix { $0 != "@" })
        }
    }
}

public extension EmailProvider {
    // Gmail: https://support.google.com/accounts/answer/185833 (app passwords, "16-digit
    // passcode", 2-Step Verification), https://developers.google.com/workspace/gmail/imap/imap-smtp
    // (imap.gmail.com:993), https://knowledge.workspace.google.com/admin/sync/set-up-gmail-with-a-third-party-email-client
    // (full address as user name).
    private static func google(_ id: ID, name: String) -> EmailProvider {
        EmailProvider(
            id: id, name: name, mark: "G", host: "imap.gmail.com", userName: .address, password: .appPassword(sixteen: true),
            company: "Google", startLine: "\(name) · you’ll create an app password at Google",
            stepsTitle: "Connect with an app password",
            steps: [
                Step(title: "Create an app password",
                     detail: "Call it “Obolo”. If Google says it isn’t available, turn on 2-Step Verification first.",
                     button: "Open Google", url: URL(string: "https://myaccount.google.com/apppasswords")),
                Step(title: "Paste it here", detail: "Google shows it once. Spaces are fine."),
            ],
            fieldPlaceholder: "xxxx xxxx xxxx xxxx", fieldLabel: "App password",
            revoke: "You can revoke the password in your Google Account at any time.", revokeShort: "revoke it at Google too")
    }

    static let gmail = google(.gmail, name: "Gmail")
    /// A custom domain whose mail Google hosts, recognised by its MX records.
    static let googleWorkspace = google(.googleWorkspace, name: "Google Workspace")

    // https://support.apple.com/en-us/102525 (imap.mail.me.com:993, app-specific password, the
    // part before the @ as user name), https://support.apple.com/en-us/102654 (Sign-In and
    // Security, two-factor authentication), https://support.apple.com/en-us/118230 (domains).
    static let icloud = EmailProvider(
        id: .icloud, name: "iCloud Mail", mark: "i", host: "imap.mail.me.com", userName: .localPart,
        password: .appPassword(sixteen: true, hyphenated: true), company: "Apple",
        startLine: "iCloud Mail · you’ll create an app-specific password at Apple",
        stepsTitle: "Connect with an app-specific password",
        steps: [
            Step(title: "Create an app-specific password", detail: "Apple Account › Sign-In and Security. Call it “Obolo”.",
                 button: "Open Apple Account", url: URL(string: "https://account.apple.com/account/manage")),
            Step(title: "Paste it here", detail: "Spaces and dashes are fine."),
        ],
        fieldPlaceholder: "xxxx-xxxx-xxxx-xxxx", fieldLabel: "App-specific password",
        revoke: "You can revoke the password in your Apple Account at any time.", revokeShort: "revoke it at Apple too")

    // https://www.fastmail.help/hc/en-us/articles/1500000278342-Server-names-and-ports
    // (imap.fastmail.com:993, full address, app password required),
    // https://www.fastmail.help/hc/en-us/articles/360058752854-App-passwords (16 letters or
    // digits; case and spaces don't matter; created in Settings › security).
    static let fastmail = EmailProvider(
        id: .fastmail, name: "Fastmail", mark: "F", host: "imap.fastmail.com", userName: .address,
        password: .appPassword(sixteen: true), company: "Fastmail",
        startLine: "Fastmail · you’ll create an app password at Fastmail",
        stepsTitle: "Connect with an app password",
        steps: [
            Step(title: "Create an app password", detail: "In Fastmail’s security settings, choose New app password. Call it “Obolo”.",
                 button: "Open Fastmail", url: URL(string: "https://app.fastmail.com/settings/security")),
            Step(title: "Paste it here", detail: "Spaces are fine."),
        ],
        fieldPlaceholder: "xxxx xxxx xxxx xxxx", fieldLabel: "App password",
        revoke: "You can revoke the password in your Fastmail settings at any time.", revokeShort: "revoke it at Fastmail too")

    // https://help.yahoo.com/kb/SLN4075.html (imap.mail.yahoo.com:993, full address),
    // https://help.yahoo.com/kb/SLN15241.html (Account Security › External connections ›
    // Create app password, at login.yahoo.com/account/security).
    static let yahoo = EmailProvider(
        id: .yahoo, name: "Yahoo Mail", mark: "Y", host: "imap.mail.yahoo.com", userName: .address,
        password: .appPassword(sixteen: true), company: "Yahoo",
        startLine: "Yahoo Mail · you’ll create an app password at Yahoo",
        stepsTitle: "Connect with an app password",
        steps: [
            Step(title: "Create an app password", detail: "Account Security › External connections › Create app password. Call it “Obolo”.",
                 button: "Open Yahoo", url: URL(string: "https://login.yahoo.com/account/security")),
            Step(title: "Paste it here", detail: "Spaces are fine."),
        ],
        fieldPlaceholder: "xxxx xxxx xxxx xxxx", fieldLabel: "App password",
        revoke: "You can revoke the password in your Yahoo Account Security settings at any time.",
        revokeShort: "revoke it at Yahoo too")

    // GMX and WEB.DE: IMAP is off until switched on in the mailbox's settings, and the mailbox
    // password works unless two-factor authentication is on, when an app password is needed.
    // https://hilfe.gmx.net/pop-imap/imap/imap-serverdaten.html, https://hilfe.gmx.net/imap/einschalten.html,
    // https://hilfe.gmx.net/account/logindaten/app-passwort.html; https://support.gmx.com/pop-imap/imap/outlook.html,
    // https://support.gmx.com/pop-imap/toggle.html; https://hilfe.web.de/pop-imap/imap/imap-serverdaten.html,
    // https://hilfe.web.de/email/einstellungen/pop3-imap-einschalten.html.
    private static func imapSwitch(_ id: ID, name: String, mark: String, host: String, help: String) -> EmailProvider {
        EmailProvider(
            id: id, name: name, mark: mark, host: host, userName: .address, password: .mailboxPassword, company: name,
            startLine: "\(name) · you’ll turn on IMAP in \(name)’s settings first",
            stepsTitle: "Connect with your \(name) password",
            steps: [
                Step(title: "Turn on IMAP", detail: "\(name) settings › POP3/IMAP. It stays off until you switch it on.",
                     button: "\(name) help", url: URL(string: help)),
                Step(title: "Enter your password",
                     detail: "Your \(name) password, or an app password if you use two-factor authentication."),
            ],
            fieldPlaceholder: "Password", fieldLabel: "Password", revoke: nil, revokeShort: nil)
    }

    static let gmxNet = imapSwitch(.gmxNet, name: "GMX", mark: "G", host: "imap.gmx.net",
                                   help: "https://hilfe.gmx.net/imap/einschalten.html")
    static let gmxCom = imapSwitch(.gmxCom, name: "GMX", mark: "G", host: "imap.gmx.com",
                                   help: "https://support.gmx.com/pop-imap/toggle.html")
    static let webDe = imapSwitch(.webDe, name: "WEB.DE", mark: "W", host: "imap.web.de",
                                  help: "https://hilfe.web.de/email/einstellungen/pop3-imap-einschalten.html")

    // https://aiuto.libero.it/articolo/mail/configurare-libero-mail-con-client-di-posta-imap-e-smtp/
    // (imapmail.libero.it:993, full address), https://aiuto.libero.it/articolo/tutorial/password-specifica-per-app/
    // (with Password Sicura on, mail apps need a Password Specifica per App).
    static let libero = EmailProvider(
        id: .libero, name: "Libero Mail", mark: "L", host: "imapmail.libero.it", userName: .address,
        password: .mailboxPassword, company: "Libero",
        startLine: "Libero Mail · you’ll use your Libero password",
        stepsTitle: "Connect with your Libero password",
        steps: [
            Step(title: "Check Password Sicura",
                 detail: "If Password Sicura is on, create a Password Specifica per App at Libero and use that.",
                 button: "Libero help", url: URL(string: "https://aiuto.libero.it/articolo/tutorial/password-specifica-per-app/")),
            Step(title: "Enter your password", detail: "Your Libero password, or the app password."),
        ],
        fieldPlaceholder: "Password", fieldLabel: "Password", revoke: nil, revokeShort: nil)

    // https://guide.aruba.it/hosting-e-domini/email/configurazione-posta/parametri-configurazione-posta
    // (imap.aruba.it:993 for @aruba.it and @technet.it mailboxes, full address, webmail
    // password), .../gestione-password/password-programmi-posta/generare-password (a password
    // for mail apps, needed with two-step verification).
    static let aruba = EmailProvider(
        id: .aruba, name: "Aruba Mail", mark: "A", host: "imap.aruba.it", userName: .address,
        password: .mailboxPassword, company: "Aruba",
        startLine: "Aruba Mail · you’ll use your webmail password",
        stepsTitle: "Connect with your Aruba password",
        steps: [
            Step(title: "Check two-step verification",
                 detail: "If it’s on, generate a password for mail apps in Aruba Webmail’s settings and use that.",
                 button: "Aruba help",
                 url: URL(string: "https://guide.aruba.it/hosting-e-domini/email/gestione-password/password-programmi-posta/generare-password")),
            Step(title: "Enter your password", detail: "Your webmail password, or the generated one."),
        ],
        fieldPlaceholder: "Password", fieldLabel: "Password", revoke: nil, revokeShort: nil)

    static let all: [EmailProvider] = [gmail, googleWorkspace, icloud, fastmail, yahoo, gmxNet, gmxCom, webDe, libero, aruba]

    static func with(_ id: ID) -> EmailProvider {
        switch id {
        case .gmail: gmail
        case .googleWorkspace: googleWorkspace
        case .icloud: icloud
        case .fastmail: fastmail
        case .yahoo: yahoo
        case .gmxNet: gmxNet
        case .gmxCom: gmxCom
        case .webDe: webDe
        case .libero: libero
        case .aruba: aruba
        }
    }
}

// MARK: - Recognition

/// What an address says about its provider before any lookup.
enum EmailRecognition: Sendable, Equatable {
    /// Not a complete address yet.
    case incomplete
    /// A provider in the table, by its domain.
    case provider(EmailProvider)
    /// Outlook, Hotmail, Live or MSN: personal Microsoft accounts can't be read with a password.
    case microsoftPersonal
    /// A provider that offers no public IMAP server (e.g. Proton Mail, Tuta).
    case noPublicIMAP(provider: String)
    /// Any other domain: the lookup decides.
    case lookUp(domain: String)
}

enum EmailProviders {
    /// "you@example.com": printable local part before the @, and a domain of dotted labels ending
    /// in at least two letters or a Punycode IDN TLD (`xn--...`).
    static func isValidAddress(_ text: String) -> Bool {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return address.regexRange(#"\A[^\s@\x00-\x1F\x7F]+@([A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,}|xn--[A-Za-z0-9\-]{2,})\z"#) != nil
    }

    /// The address's domain, lowercased; nil when it is not a complete address.
    static func domain(of text: String) -> String? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidAddress(address), let at = address.lastIndex(of: "@") else { return nil }
        return address[address.index(after: at)...].lowercased()
    }

    /// Country endings a consumer brand's domain is seen with: "com", "it", "co.uk", "com.br".
    private static let countryEnding = #"([a-z]{2,3}|co\.[a-z]{2}|com\.[a-z]{2})"#

    static func recognise(_ text: String) -> EmailRecognition {
        guard let domain = domain(of: text) else { return .incomplete }
        if domain == "windowslive.com" || domain.regexRange(#"\A(outlook|hotmail|live|msn)\."# + countryEnding + #"\z"#) != nil {
            return .microsoftPersonal
        }
        switch domain {
        case "proton.me", "protonmail.com", "protonmail.ch", "pm.me":
            return .noPublicIMAP(provider: "Proton Mail")
        case "tuta.com", "tuta.io", "tutanota.com", "tutanota.de":
            return .noPublicIMAP(provider: "Tuta")
        default: break
        }
        if let provider = provider(forDomain: domain) { return .provider(provider) }
        return .lookUp(domain: domain)
    }

    static func provider(forDomain domain: String) -> EmailProvider? {
        switch domain {
        case "gmail.com", "googlemail.com": return .gmail
        case "icloud.com", "me.com", "mac.com": return .icloud
        case "fastmail.com": return .fastmail
        case "myyahoo.com", "ymail.com", "rocketmail.com": return .yahoo
        // Yahoo! JAPAN is an independent service (imap.mail.yahoo.co.jp), not global Yahoo Mail.
        case "yahoo.co.jp": return nil
        case "gmx.net", "gmx.de", "gmx.at", "gmx.ch": return .gmxNet
        case "gmx.com", "gmx.co.uk", "gmx.fr", "gmx.es", "gmx.us": return .gmxCom
        case "web.de": return .webDe
        case "libero.it", "iol.it", "blu.it", "inwind.it": return .libero
        case "aruba.it", "technet.it": return .aruba
        default:
            if domain.regexRange(#"\Ayahoo\."# + countryEnding + #"\z"#) != nil { return .yahoo }
            return nil
        }
    }
}

// MARK: - Lookup

/// What the DNS lookup of a domain found, read by `EmailLookup.interpret`.
public enum EmailLookupResult: Sendable, Equatable {
    /// The domain's mail is hosted by a provider in the table (Google Workspace, iCloud, Fastmail).
    case provider(EmailProvider)
    /// Microsoft 365: can't be read with a password yet.
    case microsoft365
    /// A custom domain hosted by a provider without public IMAP (e.g. Proton Mail, Tuta).
    case noPublicIMAP(provider: String)
    /// An IMAP server Obolo filled in: from the domain's `_imaps._tcp` record, or `imap.<domain>`.
    case server(host: String, port: Int)
    /// Nothing found: the user types the server.
    case notFound
}

/// One `_imaps._tcp` SRV record (RFC 6186).
public struct EmailSRVRecord: Sendable, Equatable {
    public var priority: Int
    public var weight: Int
    public var port: Int
    public var target: String

    public init(priority: Int, weight: Int, port: Int, target: String) {
        self.priority = priority
        self.weight = weight
        self.port = port
        self.target = target
    }
}

enum EmailLookup {
    /// Outcome of parsing `_imaps._tcp` SRV records (RFC 6186 §3.4).
    enum SRVOutcome: Sendable, Equatable {
        case server(host: String, port: Int)
        /// Target "." explicitly declares the domain offers no IMAP over TLS.
        case unavailable
        /// No usable SRV records present.
        case none
    }

    /// Who hosts a domain's mail, from its MX hosts. MX only recognises the host; it never
    /// names the IMAP server.
    static func provider(forMX hosts: [String]) -> EmailLookupResult? {
        let names = hosts.map(normalised)
        func any(_ suffixes: [String]) -> Bool {
            names.contains { name in suffixes.contains { name == $0.dropFirst() || name.hasSuffix($0) } }
        }
        // https://learn.microsoft.com/en-us/microsoft-365/admin/dns/create-dns-records-using-windows-based-dns
        if any([".mail.protection.outlook.com", ".olc.protection.outlook.com", ".mx.microsoft"]) { return .microsoft365 }
        // https://knowledge.workspace.google.com/admin/domains/set-up-mx-records-for-google-workspace
        if any([".google.com", ".googlemail.com"]) { return .provider(.googleWorkspace) }
        // https://support.apple.com/en-us/102374
        if any([".mail.icloud.com"]) { return .provider(.icloud) }
        // https://www.fastmail.com/blog/change-of-default-mx-records-for-domains/
        if any([".messagingengine.com"]) { return .provider(.fastmail) }
        if any([".protonmail.ch"]) { return .noPublicIMAP(provider: "Proton Mail") }
        if any([".tutanota.de"]) { return .noPublicIMAP(provider: "Tuta") }
        return nil
    }

    /// Validates an RFC 1123 public DNS hostname (multi-label, no control chars, no IP literals,
    /// no localhost or local/internal suffixes).
    static func isValidHost(_ raw: String) -> Bool {
        let host = normalised(raw)
        guard !host.isEmpty, host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard (1...63).contains(label.count) else { return false }
            guard let first = label.first, let last = label.last,
                  first.isASCII && (first.isLetter || first.isNumber),
                  last.isASCII && (last.isLetter || last.isNumber) else { return false }
            guard label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
        }
        guard let tld = labels.last else { return false }
        // Reject all-numeric TLDs (catches IPv4 literals like 127.0.0.1).
        if tld.allSatisfy(\.isNumber) { return false }
        let blockedSuffixes = ["localhost", "local", "internal", "arpa", "invalid"]
        if blockedSuffixes.contains(String(tld)) { return false }
        return true
    }

    /// Parses RFC 6186 `_imaps._tcp` SRV records, distinguishing explicit opt-out (".").
    static func srvOutcome(from records: [EmailSRVRecord]) -> SRVOutcome {
        let usable = records.filter { isValidHost($0.target) && (1...65535).contains($0.port) }
        if let best = usable.min(by: { ($0.priority, -$0.weight) < ($1.priority, -$1.weight) }) {
            return .server(host: normalised(best.target), port: best.port)
        }
        // RFC 6186 §3.4: a target of "." means the domain explicitly declines IMAP over TLS.
        if records.contains(where: { $0.target.trimmingCharacters(in: .whitespacesAndNewlines) == "." || normalised($0.target).isEmpty }) {
            return .unavailable
        }
        return .none
    }

    /// The server an SRV answer names: the lowest priority, then the highest weight. A target
    /// of "." means the domain offers no IMAP over TLS.
    static func server(fromSRV records: [EmailSRVRecord]) -> (host: String, port: Int)? {
        if case .server(let host, let port) = srvOutcome(from: records) { return (host, port) }
        return nil
    }

    /// The lookup's answer from what DNS gave: the MX hosts first (a recognised provider wins),
    /// then the SRV record (stopping if "." opts out), then `imap.<domain>` only if that name resolves.
    static func interpret(domain: String, mx: [String], srv: [EmailSRVRecord], guessResolves: Bool) -> EmailLookupResult {
        if let hosted = provider(forMX: mx) { return hosted }
        switch srvOutcome(from: srv) {
        case .server(let host, let port): return .server(host: host, port: port)
        case .unavailable: return .notFound
        case .none: break
        }
        if guessResolves { return .server(host: guess(for: domain), port: 993) }
        return .notFound
    }

    static func guess(for domain: String) -> String { "imap." + domain }

    /// Lowercased, trimmed, without the trailing dot of a fully qualified name.
    static func normalised(_ host: String) -> String {
        var name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }
}
