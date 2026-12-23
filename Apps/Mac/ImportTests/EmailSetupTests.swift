import Foundation
import Testing
@testable import OboloImport

/// The email setup: provider recognition, the DNS lookup's reading, the Start and account
/// screens' words and decisions, the saved accounts, and the scan's wiring through
/// `MailFinder`. Invented addresses only; no real DNS, Keychain or mail server.
@Suite struct EmailSetupTests {
    typealias P = EmailSetupPresentation
    static let locale = Locale(identifier: "en_GB")
    /// 3 Dec 2026, midday GMT.
    static let now = Date(timeIntervalSince1970: 1_796_299_200)

    // MARK: Recognition

    @Test func addressesAreRecognisedByTheirDomain() {
        func id(_ address: String) -> EmailProvider.ID? {
            if case .provider(let provider) = EmailProviders.recognise(address) { return provider.id }
            return nil
        }
        #expect(id("you@gmail.com") == .gmail && id("you@googlemail.com") == .gmail && id("You@GMail.com") == .gmail)
        #expect(id("you@icloud.com") == .icloud && id("you@me.com") == .icloud && id("you@mac.com") == .icloud)
        #expect(id("you@fastmail.com") == .fastmail)
        #expect(id("you@yahoo.com") == .yahoo && id("you@yahoo.co.uk") == .yahoo && id("you@myyahoo.com") == .yahoo)
        #expect(id("you@gmx.net") == .gmxNet && id("you@gmx.de") == .gmxNet && id("you@gmx.com") == .gmxCom)
        #expect(id("you@web.de") == .webDe)
        #expect(id("you@libero.it") == .libero && id("you@inwind.it") == .libero)
        #expect(id("you@aruba.it") == .aruba)
        for address in ["you@outlook.com", "you@hotmail.it", "you@live.co.uk", "you@msn.com", "you@outlook.com.br"] {
            #expect(EmailProviders.recognise(address) == .microsoftPersonal, "\(address)")
        }
        // A domain that only starts like one is looked up like any other.
        #expect(EmailProviders.recognise("pat@live.example.com") == .lookUp(domain: "live.example.com"))
        #expect(EmailProviders.recognise("pat@gmail.com.example") == .lookUp(domain: "gmail.com.example"))
        #expect(EmailProviders.recognise("pat@Studio-North.example") == .lookUp(domain: "studio-north.example"))
        for incomplete in ["", "pat", "pat@", "pat@example", "pat@example.c", "@example.com", "pat @example.com", "pat@exa mple.com"] {
            #expect(EmailProviders.recognise(incomplete) == .incomplete, "\(incomplete)")
        }
        #expect(EmailProviders.recognise("  pat@example.com ") == .lookUp(domain: "example.com"))
    }

    @Test func theTableHoldsWhatEachProviderNeeds() {
        #expect(EmailProvider.gmail.host == "imap.gmail.com" && EmailProvider.gmail.isSixteenLetters)
        #expect(EmailProvider.icloud.host == "imap.mail.me.com" && EmailProvider.icloud.userName(for: "you@icloud.com") == "you")
        #expect(EmailProvider.yahoo.host == "imap.mail.yahoo.com" && EmailProvider.yahoo.isSixteenLetters)
        #expect(EmailProvider.fastmail.isSixteenLetters)
        for provider in [EmailProvider.gmxNet, .gmxCom, .webDe, .libero, .aruba] {
            #expect(!provider.usesAppPassword && !provider.isSixteenLetters)
            #expect(provider.userName(for: "you@example.com") == "you@example.com")
        }
        for provider in EmailProvider.all {
            #expect(provider.port == 993)
            #expect(provider.steps.count == 2)
            #expect(provider.steps[0].url?.scheme == "https")
            #expect(provider.steps[1].url == nil)
        }
    }

    // MARK: Start

    @Test func theLineUnderTheFieldFollowsTheAddress() {
        let empty = P.startLine(address: "", lookup: .none)
        #expect(empty.text == "Gmail, iCloud, Fastmail, Yahoo and most others. Read-only, over IMAP.")
        #expect(!empty.setUpEnabled && !empty.isAlert)
        #expect(P.startLine(address: "you@gmai", lookup: .none).text == empty.text)

        let gmail = P.startLine(address: "you@gmail.com", lookup: .none)
        #expect(gmail.text == "Gmail · you’ll create an app password at Google" && gmail.setUpEnabled && !gmail.isAlert)
        #expect(P.startLine(address: "you@icloud.com", lookup: .none).text == "iCloud Mail · you’ll create an app-specific password at Apple")
        #expect(P.startLine(address: "you@fastmail.com", lookup: .none).text == "Fastmail · you’ll create an app password at Fastmail")
        #expect(P.startLine(address: "you@web.de", lookup: .none).text == "WEB.DE · you’ll turn on IMAP in WEB.DE’s settings first")

        let outlook = P.startLine(address: "you@hotmail.com", lookup: .none)
        #expect(outlook.text == "Outlook, Hotmail and Live can’t be read yet: Microsoft turned off app passwords for personal accounts. Import your invoices as PDF below instead.")
        #expect(outlook.isAlert && !outlook.setUpEnabled && outlook.tone == .warning)

        let address = "pat@studio-north.example"
        #expect(P.startLine(address: address, lookup: .none).text == "Obolo will look up the mail server for studio-north.example")
        let checking = P.startLine(address: address, lookup: .checking(domain: "studio-north.example"))
        #expect(checking.text == "Checking studio-north.example…" && checking.tone == .muted)
        let microsoft = P.startLine(address: address, lookup: .done(domain: "studio-north.example", .microsoft365))
        #expect(microsoft.text == "studio-north.example’s email is on Microsoft 365, which can’t be read with a password yet. Import your invoices as PDF below instead.")
        #expect(microsoft.isAlert && !microsoft.setUpEnabled)
        let workspace = P.startLine(address: address, lookup: .done(domain: "studio-north.example", .provider(.googleWorkspace)))
        #expect(workspace.text == "Google Workspace · you’ll create an app password at Google" && workspace.setUpEnabled)
        let other = P.startLine(address: address, lookup: .done(domain: "studio-north.example", .server(host: "mail.studio-north.example", port: 993)))
        #expect(other.text == "Mail server found: mail.studio-north.example")
        let manual = P.startLine(address: address, lookup: .done(domain: "studio-north.example", .notFound))
        #expect(manual.text == "Enter mail server details for studio-north.example")
        // A lookup of another domain says nothing about this one.
        #expect(P.startLine(address: address, lookup: .done(domain: "elsewhere.example", .microsoft365)).setUpEnabled)

        #expect(P.domainToLookUp(address) == "studio-north.example")
        #expect(P.domainToLookUp("you@gmail.com") == nil && P.domainToLookUp("you@live.com") == nil && P.domainToLookUp("you@") == nil)
    }

    @Test func savedAccountsOnStart() {
        let gmail = Self.saved("you@gmail.com", .gmail, read: Self.now.addingTimeInterval(-3_600))
        let other = Self.saved("pat@example.com", nil, host: "imap.example.com")
        #expect(P.savedLabel(gmail, now: Self.now, locale: Self.locale, timeZone: .gmt) == "Gmail · password in Keychain · last read 3 Dec")
        #expect(P.savedLabel(other, now: Self.now, locale: Self.locale, timeZone: .gmt) == "imap.example.com · password in Keychain")
        #expect(P.mark(gmail.provider) == "G" && P.mark(nil) == "@" && P.mark(.icloud) == "i")
        #expect(P.scanAllLabel([gmail, other], now: Self.now, locale: Self.locale, timeZone: .gmt) == "2 accounts · last read 3 Dec")
        #expect(P.scanAllLabel([other, other], now: Self.now, locale: Self.locale, timeZone: .gmt) == "2 accounts")
        #expect(!P.showsScanAll(accountCount: 1) && P.showsScanAll(accountCount: 2))
        #expect(P.addressPlaceholder(hasAccounts: false) == "you@example.com")
        #expect(P.addressPlaceholder(hasAccounts: true) == "Add another address")
        #expect(P.setUpIsPrimary(hasAccounts: false) && !P.setUpIsPrimary(hasAccounts: true))
    }

    @Test func whatImportShows() {
        #expect(P.page(screen: .start, showsStart: false, phase: .connect, formOpen: false) == .start)
        #expect(P.page(screen: .start, showsStart: false, phase: .connecting, formOpen: true) == .account)
        #expect(P.page(screen: .results, showsStart: false, phase: .finished, formOpen: false) == .results)
        // New scan, or an account to fix, over results in memory.
        #expect(P.page(screen: .results, showsStart: true, phase: .connect, formOpen: false) == .start)
        #expect(P.page(screen: .results, showsStart: true, phase: .finished, formOpen: true) == .account)
        // Never over a scan that reads.
        #expect(P.page(screen: .results, showsStart: true, phase: .scanning, formOpen: true) == .results)
    }

    @Test func backFromStartReturnsToKeptResults() {
        // Start opened with New scan over results: ‹ Results.
        #expect(P.startCoversResults(screen: .results, page: .start))
        #expect(P.backToResults == "Results")
        // Start with nothing kept, the results themselves and the account screen: not.
        #expect(!P.startCoversResults(screen: .start, page: .start))
        #expect(!P.startCoversResults(screen: .results, page: .results))
        #expect(!P.startCoversResults(screen: .results, page: .account))
    }

    // MARK: Lookup

    @Test func mxRecognisesWhoHostsTheMail() {
        #expect(EmailLookup.provider(forMX: ["studio-north-example.mail.protection.outlook.com."]) == .microsoft365)
        #expect(EmailLookup.provider(forMX: ["studio-north-example.o-v1.mx.microsoft"]) == .microsoft365)
        #expect(EmailLookup.provider(forMX: ["smtp.google.com."]) == .provider(.googleWorkspace))
        #expect(EmailLookup.provider(forMX: ["ASPMX.L.GOOGLE.COM", "alt1.aspmx.l.google.com"]) == .provider(.googleWorkspace))
        #expect(EmailLookup.provider(forMX: ["mx01.mail.icloud.com", "mx02.mail.icloud.com"]) == .provider(.icloud))
        #expect(EmailLookup.provider(forMX: ["in1-smtp.messagingengine.com"]) == .provider(.fastmail))
        #expect(EmailLookup.provider(forMX: ["mx.studio-north.example", "google.com.studio-north.example"]) == nil)
        #expect(EmailLookup.provider(forMX: []) == nil)
    }

    @Test func srvAndTheGuessNameTheServer() {
        let records = [EmailSRVRecord(priority: 20, weight: 0, port: 993, target: "backup.mail.example."),
                       EmailSRVRecord(priority: 10, weight: 5, port: 993, target: "imap2.mail.example."),
                       EmailSRVRecord(priority: 10, weight: 50, port: 9993, target: "IMAP.mail.example.")]
        #expect(EmailLookup.server(fromSRV: records)! == ("imap.mail.example", 9993))
        // "." says the domain offers no IMAP over TLS.
        #expect(EmailLookup.server(fromSRV: [EmailSRVRecord(priority: 0, weight: 0, port: 0, target: ".")]) == nil)
        #expect(EmailLookup.interpret(domain: "example.com", mx: ["mx.example.com"], srv: records, guessResolves: true)
                == .server(host: "imap.mail.example", port: 9993))
        #expect(EmailLookup.interpret(domain: "example.com", mx: [], srv: [], guessResolves: true)
                == .server(host: "imap.example.com", port: 993))
        #expect(EmailLookup.interpret(domain: "example.com", mx: ["mx.example.com"], srv: [], guessResolves: false) == .notFound)
        // MX wins: it recognises the provider, whose own server is used.
        #expect(EmailLookup.interpret(domain: "example.com", mx: ["smtp.google.com"], srv: records, guessResolves: true)
                == .provider(.googleWorkspace))
    }

    struct FakeResolver: EmailDNSResolver {
        var mx: [String: [String]] = [:]
        var srv: [String: [EmailSRVRecord]] = [:]
        var hosts: Set<String> = []
        var delay: Duration = .zero
        let asked = Asked()

        final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var names: [String] = []
            func add(_ name: String) { lock.withLock { names.append(name) } }
            var all: [String] { lock.withLock { names } }
        }

        func mx(_ domain: String) async -> [String] {
            asked.add("MX " + domain)
            if delay > .zero { try? await Task.sleep(for: delay) }
            return mx[domain] ?? []
        }
        func srv(_ name: String) async -> [EmailSRVRecord] { asked.add("SRV " + name); return srv[name] ?? [] }
        func resolves(_ host: String) async -> Bool { asked.add("A " + host); return hosts.contains(host) }
    }

    @Test func theLookupAsksOnlyWhatItNeeds() async {
        let google = FakeResolver(mx: ["studio-north.example": ["smtp.google.com."]])
        #expect(await EmailDiscovery.lookUp("studio-north.example", resolver: google) == .provider(.googleWorkspace))
        #expect(google.asked.all == ["MX studio-north.example"])

        let srv = FakeResolver(srv: ["_imaps._tcp.studio-north.example": [EmailSRVRecord(priority: 0, weight: 0, port: 993,
                                                                                          target: "mail.hosting.example.")]])
        #expect(await EmailDiscovery.lookUp("studio-north.example", resolver: srv) == .server(host: "mail.hosting.example", port: 993))
        #expect(srv.asked.all == ["MX studio-north.example", "SRV _imaps._tcp.studio-north.example"])

        let guess = FakeResolver(hosts: ["imap.studio-north.example"])
        #expect(await EmailDiscovery.lookUp("studio-north.example", resolver: guess) == .server(host: "imap.studio-north.example", port: 993))
        #expect(await EmailDiscovery.lookUp("studio-north.example", resolver: FakeResolver()) == .notFound)

        // A slow answer is no answer: the user types the server.
        let slow = FakeResolver(mx: ["studio-north.example": ["smtp.google.com"]], delay: .seconds(5))
        let started = ContinuousClock.now
        #expect(await EmailDiscovery.lookUp("studio-north.example", resolver: slow, deadline: .milliseconds(50)) == .notFound)
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func recordDataIsRead() {
        var domain = Data([7])
        domain.append(contentsOf: "example".utf8)
        domain.append(3)
        domain.append(contentsOf: "com".utf8)
        domain.append(0)
        let mx = Data([0, 10, 3]) + Data("mx1".utf8) + domain
        #expect(DNSWire.name(in: mx, from: 2) == "mx1.example.com")
        let srv = Data([0, 10, 0, 5, 0x03, 0xE1, 4]) + Data("imap".utf8) + domain
        #expect(DNSWire.srv(srv) == EmailSRVRecord(priority: 10, weight: 5, port: 993, target: "imap.example.com"))
        // Truncated, or a compression pointer: not trusted.
        #expect(DNSWire.name(in: Data([0, 10, 5, 0x6D]), from: 2) == nil)
        #expect(DNSWire.name(in: Data([0, 10, 0xC0, 0x0C]), from: 2) == nil)
        #expect(DNSWire.srv(Data([0, 1])) == nil)
    }

    // MARK: Account screen

    @Test func theFormStartsFromWhatStartFound() {
        let gmail = EmailAccountForm(address: " you@gmail.com ", provider: .gmail)
        #expect(gmail.address == "you@gmail.com" && gmail.host == "imap.gmail.com" && gmail.userName == "you@gmail.com")
        #expect(gmail.remember && gmail.password.isEmpty && !gmail.guessed)
        #expect(EmailAccountForm(address: "you@icloud.com", provider: .icloud).userName == "you")
        // A custom domain at iCloud requires the user's primary iCloud account as userName.
        let custom = EmailAccountForm(address: "pat@studio-north.example", provider: nil, lookup: .provider(.icloud))
        #expect(custom.provider == .icloud && custom.needsEditableUserName && custom.userName.isEmpty)
        let guessed = EmailAccountForm(address: "pat@studio-north.example", provider: nil,
                                       lookup: .server(host: "imap.studio-north.example", port: 993))
        #expect(guessed.provider == nil && guessed.host == "imap.studio-north.example" && guessed.guessed && guessed.port == "993")
        let none = EmailAccountForm(address: "pat@studio-north.example", provider: nil, lookup: .notFound)
        #expect(none.host.isEmpty && !none.guessed && none.userName == "pat@studio-north.example")
        #expect(P.otherFields(guessed: true) == ("imap.example.com", "Guessed"))
        #expect(P.otherFields(guessed: false).serverHint == nil)
    }

    @Test func theAccountScreensWords() {
        let gmail = EmailAccountForm(address: "you@gmail.com", provider: .gmail)
        #expect(P.serverLabel(gmail) == "Gmail · imap.gmail.com · 993")
        #expect(P.serverLabel(EmailAccountForm(address: "pat@studio-north.example", provider: nil, lookup: .provider(.googleWorkspace)))
                == "Google Workspace · imap.gmail.com · 993")
        #expect(P.serverLabel(EmailAccountForm(address: "pat@studio-north.example", provider: nil)) == "Provider not recognised")
        #expect(EmailProvider.gmail.stepsTitle == "Connect with an app password")
        #expect(EmailProvider.icloud.stepsTitle == "Connect with an app-specific password")
        #expect(EmailProvider.gmail.steps[0].url?.absoluteString == "https://myaccount.google.com/apppasswords")
        #expect(EmailProvider.icloud.steps[0].url?.absoluteString == "https://account.apple.com/account/manage")
        #expect(EmailProvider.gmail.fieldPlaceholder == "xxxx xxxx xxxx xxxx" && EmailProvider.gmail.fieldLabel == "App password")
        #expect(P.rememberDetail(true) == "So you can scan again without making a new password. Remove it any time in Settings › Data.")
        #expect(P.rememberDetail(false) == "Off: Obolo forgets the password when this scan ends, and asks again next time.")
        #expect(P.lockNote(.gmail) == "Obolo opens your mailboxes read-only, straight from this Mac to Google. It can’t send, delete, move or mark anything as read. You can revoke the password in your Google Account at any time.")
        #expect(P.lockNote(.icloud).hasSuffix("to Apple. It can’t send, delete, move or mark anything as read. You can revoke the password in your Apple Account at any time."))
        #expect(P.lockNote(nil) == "Obolo opens your mailboxes read-only, straight from this Mac to your mail server. It can’t send, delete, move or mark anything as read.")
        #expect(P.lockNote(.webDe).hasSuffix("to WEB.DE. It can’t send, delete, move or mark anything as read."))
        #expect(P.otherNote(domain: "example.com", guessed: true) == "Obolo guessed this server from example.com’s settings. Your password is only sent to the server shown here. If your provider offers app passwords, use one instead of your main password.")
        #expect(P.otherNote(domain: "example.com", guessed: false) == "Obolo couldn’t find example.com’s mail server. Ask your provider for its IMAP server name. Your password is only sent to the server shown here.")
        #expect(P.footer == "All received mail · the last 2 years")
        #expect(P.scanButton(signingIn: true) == "Signing in…" && P.scanButton(signingIn: false) == "Scan")
    }

    @Test func passwordsAreOnlyTidiedForSixteenLetterProviders() {
        #expect(P.normalisedPassword("abcd efgh ijkl mnop", provider: .gmail) == "abcdefghijklmnop")
        // iCloud Mail requires the canonical xxxx-xxxx-xxxx-xxxx hyphenated form.
        #expect(P.normalisedPassword("abcd-efgh-ijkl-mnop", provider: .icloud) == "abcd-efgh-ijkl-mnop")
        #expect(P.normalisedPassword("abcd efgh ijkl mnop", provider: .icloud) == "abcd-efgh-ijkl-mnop")
        #expect(P.normalisedPassword("abcdefghijklmnop", provider: .icloud) == "abcd-efgh-ijkl-mnop")
        #expect(P.normalisedPassword(" ab-cd\tef ", provider: .yahoo) == "abcdef")
        // Any other password is sent exactly as typed.
        #expect(P.normalisedPassword(" pass-word with spaces ", provider: .libero) == " pass-word with spaces ")
        #expect(P.normalisedPassword(" pass-word ", provider: nil) == " pass-word ")
    }

    @Test func scanIsReadyOnceTheFormCanSignIn() throws {
        var gmail = EmailAccountForm(address: "you@gmail.com", provider: .gmail)
        #expect(!P.canScan(gmail))
        gmail.password = "abcd efgh ijkl mno"
        #expect(!P.canScan(gmail))
        gmail.password = "abcd efgh ijkl mnop"
        #expect(P.canScan(gmail))
        gmail.password = "abcd efgh ijkl mnopq"
        #expect(!P.canScan(gmail))
        gmail.password = "abcd-efgh-ijkl-mnop"
        let account = try #require(P.account(gmail))
        #expect(account.password == "abcdefghijklmnop" && account.host == "imap.gmail.com" && account.port == 993)
        #expect(account.username == "you@gmail.com" && account.address == "you@gmail.com")

        var gmx = EmailAccountForm(address: "you@gmx.net", provider: .gmxNet)
        gmx.password = "x"
        #expect(P.canScan(gmx) && P.account(gmx)?.password == "x")
        gmx.password = ""
        #expect(!P.canScan(gmx))

        var other = EmailAccountForm(address: "pat@studio-north.example", provider: nil)
        other.password = "secret with spaces"
        #expect(!P.canScan(other))
        other.host = " Mail.Studio-North.example. "
        #expect(P.canScan(other))
        #expect(P.account(other)?.host == "mail.studio-north.example" && P.account(other)?.password == "secret with spaces")
        other.port = "99999"
        #expect(!P.canScan(other))
        other.port = "1993"
        #expect(P.account(other)?.port == 1993)
        other.userName = " "
        #expect(!P.canScan(other))
    }

    @Test func signInErrorsInWords() {
        func line(_ error: EmailError, _ provider: EmailProvider? = nil, port: Int = 993) -> String {
            P.errorLine(error, provider: provider, port: port)
        }
        #expect(line(.signInRefused(serverText: "nope"), .gmail) == "Google didn’t accept this password. Check you copied all 16 letters, or make a new one.")
        #expect(line(.signInRefused(serverText: nil), .icloud) == "Apple didn’t accept this password. Check you copied all 16 letters, or make a new one.")
        #expect(line(.signInRefused(serverText: nil), .yahoo).hasPrefix("Yahoo didn’t accept this password."))
        #expect(line(.signInRefused(serverText: nil), .fastmail) == "Fastmail didn’t accept this password. Check you copied all 16 characters, or make a new one.")
        #expect(line(.signInRefused(serverText: nil), .webDe) == "The server didn’t accept this user name or password.")
        #expect(line(.signInRefused(serverText: nil)) == "The server didn’t accept this user name or password.")
        #expect(line(.passwordSignInNotAllowed(serverText: nil), .googleWorkspace) == "Your organisation doesn’t allow app passwords on this account. Ask your admin, or import your invoices as PDF instead.")
        #expect(line(.appPasswordRequired(serverText: nil)) == "This provider needs an app password, not your main password.")
        #expect(line(.serverNotFound) == "Obolo couldn’t find this server. Check the server name.")
        #expect(line(.couldNotConnect) == "Obolo couldn’t reach the server. Check your connection and the server name.")
        #expect(line(.timedOut) == line(.couldNotConnect))
        #expect(line(.certificateNotTrusted) == "The server’s security certificate isn’t trusted, so Obolo didn’t send your password.")
        #expect(line(.unexpectedServer, port: 1993) == "This server didn’t answer as a mail server on port 1993.")
        #expect(line(.serverUnavailable(serverText: "down")) == "The mail server is unavailable right now. Try again later.")
        #expect(P.errorLine(CancellationError(), provider: nil, port: 993) == P.unreachable)
        // What the server said is never shown: it can echo what was typed.
        #expect(!line(.signInRefused(serverText: "bad password hunter2"), .gmail).contains("hunter2"))

        #expect(P.needsAccountScreen(EmailError.signInRefused(serverText: nil)))
        #expect(P.needsAccountScreen(EmailError.appPasswordRequired(serverText: nil)))
        #expect(P.needsAccountScreen(EmailError.passwordSignInNotAllowed(serverText: nil)))
        #expect(!P.needsAccountScreen(EmailError.couldNotConnect) && !P.needsAccountScreen(EmailError.serverNotFound))
        #expect(P.startError(address: "you@gmail.com", error: EmailError.timedOut, provider: .gmail, port: 993)
                == "you@gmail.com: Obolo couldn’t reach the server. Check your connection and the server name.")
    }

    // MARK: Settings

    @Test func settingsRows() {
        let gmail = Self.saved("you@gmail.com", .gmail, read: Self.now)
        let other = Self.saved("pat@example.com", nil, host: "imap.example.com")
        let gmx = Self.saved("sam@gmx.net", .gmxNet)
        #expect(P.settingsDescription([gmail], now: Self.now, locale: Self.locale, timeZone: .gmt)
                == "you@gmail.com, read-only over IMAP. Receipts, renewals and price changes. Last read 3 Dec.")
        #expect(P.settingsDescription([other], now: Self.now, locale: Self.locale, timeZone: .gmt)
                == "pat@example.com, read-only over IMAP. Receipts, renewals and price changes.")
        #expect(P.settingsDescription([gmail, other], now: Self.now, locale: Self.locale, timeZone: .gmt)
                == "you@gmail.com and pat@example.com, read-only over IMAP. Receipts, renewals and price changes. Last read 3 Dec.")
        #expect(P.settingsDescription([gmail, other, gmx], now: Self.now, locale: Self.locale, timeZone: .gmt).hasPrefix("3 accounts, read-only"))
        #expect(P.settingsDescription([], now: Self.now) == "Gmail, iCloud, Fastmail, Yahoo and most others, read-only over IMAP. Receipts, renewals and price changes.")
        #expect(P.settingsAccountDescription(gmail) == "Gmail · app password in Keychain. Removing it deletes the password from this Mac; revoke it at Google too.")
        #expect(P.settingsAccountDescription(other) == "imap.example.com · password in Keychain. Removing it deletes the password from this Mac.")
        #expect(P.settingsAccountDescription(gmx) == "GMX · password in Keychain. Removing it deletes the password from this Mac.")
        #expect(P.removeTitle(gmail) == "Remove you@gmail.com?")
        #expect(P.removeButton == "Remove…")
        #expect(P.removeLabel(gmail) == "Remove you@gmail.com…")
        #expect(P.removeMessage(gmail) == P.removeMessage(EmailProvider.gmail))
        #expect(P.removeMessage(other) == "Obolo deletes its saved password from Keychain.")
    }

    @Test func removeMessageFollowsTheProvider() {
        let first = "Obolo deletes its saved password from Keychain."
        #expect(P.removeMessage(EmailProvider.gmail)
                == first + " To stop it working entirely, revoke the app password in your Google account.")
        #expect(P.removeMessage(EmailProvider.googleWorkspace)
                == first + " To stop it working entirely, revoke the app password in your Google account.")
        #expect(P.removeMessage(EmailProvider.icloud)
                == first + " To stop it working entirely, revoke the app-specific password in your Apple Account.")
        #expect(P.removeMessage(EmailProvider.fastmail)
                == first + " To stop it working entirely, revoke the app password in your Fastmail account.")
        #expect(P.removeMessage(EmailProvider.yahoo)
                == first + " To stop it working entirely, revoke the app password in your Yahoo account.")
        // Nothing to revoke: a mailbox password, or a server the user typed.
        #expect(P.removeMessage(EmailProvider.gmxNet) == first)
        #expect(P.removeMessage(EmailProvider.libero) == first)
        #expect(P.removeMessage(nil as EmailProvider?) == first)
    }

    @Test func keptResultsKeepAnAddressOnlyWhileItsAccountIsSaved() {
        #expect(P.storedAccountName("you@gmail.com", saved: true) == "you@gmail.com")
        #expect(P.storedAccountName("you@gmail.com", saved: false) == "Email account")
        #expect(P.storedAccountName("Home", saved: false) == "Home")
    }

    // MARK: Accounts

    static func saved(_ address: String, _ provider: EmailProvider.ID?, host: String? = nil, read: Date? = nil,
                      added: Date = now.addingTimeInterval(-86_400)) -> SavedEmailAccount {
        SavedEmailAccount(address: address, providerID: provider, host: host ?? provider.map { EmailProvider.with($0).host } ?? "",
                          port: 993, userName: address, added: added, lastRead: read)
    }

    @MainActor
    static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test @MainActor func setUpOpensTheAccountScreen() async {
        let setup = EmailSetup(store: InMemoryEmailAccountStore(), resolver: FakeResolver(hosts: ["imap.studio-north.example"]))
        setup.lookupDelay = .zero
        setup.address = "you@hotmail.com"
        setup.setUp()
        #expect(setup.form == nil)
        setup.address = "you@gmail.com"
        #expect(setup.lookup == .none)
        setup.setUp()
        #expect(setup.form?.provider == .gmail)
        setup.closeForm()

        setup.address = "pat@studio-north.example"
        await Self.waitUntil { if case .done = setup.lookup { true } else { false } }
        #expect(setup.lookup == .done(domain: "studio-north.example", .server(host: "imap.studio-north.example", port: 993)))
        setup.setUp()
        #expect(setup.form?.provider == nil && setup.form?.host == "imap.studio-north.example" && setup.form?.guessed == true)
    }

    @Test @MainActor func setUpBeforeTheLookupEndsWaitsForIt() async {
        let setup = EmailSetup(store: InMemoryEmailAccountStore(),
                               resolver: FakeResolver(mx: ["studio-north.example": ["mx01.mail.icloud.com"]]))
        setup.lookupDelay = .seconds(30)
        setup.address = "pat@studio-north.example"
        setup.setUp()
        await Self.waitUntil { setup.form != nil }
        #expect(setup.form?.provider == .icloud && setup.form?.needsEditableUserName == true && setup.form?.userName == "")
    }

    @Test @MainActor func rememberSavesAndForgets() {
        let store = InMemoryEmailAccountStore()
        let setup = EmailSetup(store: store, resolver: FakeResolver())
        var form = EmailAccountForm(address: "you@gmail.com", provider: .gmail)
        form.password = "abcd efgh ijkl mnop"
        let account = P.account(form)!
        setup.address = "you@gmail.com"
        setup.open(form)
        setup.signedIn(form, account: account, now: Self.now)
        #expect(setup.form == nil && setup.address.isEmpty)
        #expect(setup.accounts.map(\.address) == ["you@gmail.com"] && setup.accounts[0].providerID == .gmail)
        #expect(store.password(for: "you@gmail.com") == "abcdefghijklmnop")

        // The password goes into the store, never into what is kept beside it.
        let encoded = String(decoding: try! JSONEncoder().encode(setup.accounts[0]), as: UTF8.self)
        #expect(!encoded.contains("abcdefghijklmnop") && !encoded.contains("password"))

        setup.markRead(["You@Gmail.com"], at: Self.now)
        #expect(setup.accounts[0].lastRead == Self.now)
        #expect(store.password(for: "you@gmail.com") == "abcdefghijklmnop")

        // Remember off: used for the scan, then nothing is left, even an earlier save.
        form.remember = false
        setup.signedIn(form, account: account, now: Self.now)
        #expect(setup.accounts.isEmpty && store.password(for: "you@gmail.com") == nil)

        var other = EmailAccountForm(address: "pat@example.com", provider: nil)
        other.remember = false
        other.host = "imap.example.com"
        other.password = "x"
        setup.signedIn(other, account: P.account(other)!, now: Self.now)
        #expect(setup.accounts.isEmpty)
        setup.markRead(["pat@example.com"], at: Self.now)
        #expect(setup.accounts.isEmpty)
    }

    @Test @MainActor func removeAndMissingPasswords() {
        let gmail = Self.saved("you@gmail.com", .gmail, added: Self.now.addingTimeInterval(-100))
        let other = Self.saved("pat@example.com", nil, host: "imap.example.com", added: Self.now)
        let store = InMemoryEmailAccountStore([(gmail, "abcdefghijklmnop"), (other, "pw")])
        let setup = EmailSetup(store: store, resolver: FakeResolver())
        #expect(setup.accounts.map(\.address) == ["you@gmail.com", "pat@example.com"])
        let ready = setup.savedForScan()
        #expect(ready.missing == nil && ready.accounts.map(\.password) == ["abcdefghijklmnop", "pw"])
        #expect(ready.accounts.map(\.host) == ["imap.gmail.com", "imap.example.com"])

        setup.open(EmailAccountForm(saved: gmail))
        setup.remove(gmail)
        #expect(setup.accounts.map(\.address) == ["pat@example.com"] && setup.form == nil)
        #expect(store.password(for: gmail.id) == nil)

        try? store.save(other, password: "")
        #expect(setup.savedForScan().missing == other)
    }

    // MARK: The scan

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    static let quick = IMAPTimeouts(connect: .seconds(3), command: .seconds(5), perMegabyte: .seconds(2))

    @MainActor
    static func finder() -> MailFinder {
        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.emailPreparer = { accounts, _ in
            try await EmailImport.prepareNamingAccount(accounts: accounts, now: now, calendar: calendar, timeouts: quick)
        }
        return finder
    }

    @Test @MainActor func aScanSignsInReadsAndSignsOut() async throws {
        let server = try ScriptedIMAPServer(.init(folders: [TestFolder(name: "INBOX")]))
        defer { server.shutdown() }
        let finder = Self.finder()
        var ready = false
        var failed: MailFinder.SignInFailure?
        finder.startEmail([server.account()], onReady: { ready = true }, onFailure: { failed = $0 })
        #expect(finder.phase == .connecting && finder.detail == "Signing in…")
        await Self.waitUntil { finder.phase == .finished || finder.phase == .incomplete || failed != nil }
        await Self.waitUntil { server.commands.contains { $0.hasPrefix("LOGOUT") } }
        #expect(ready && failed == nil)
        #expect(finder.phase == .finished)
        #expect(finder.emailAddresses == ["ada.rowe@example.com"])
        #expect(finder.scanAccounts.map(\.account.name) == ["ada.rowe@example.com"])
        // The connection is closed once the scan ends.
        #expect(server.commands.contains { $0.hasPrefix("LOGOUT") })
    }

    @Test @MainActor func aRefusedPasswordNamesItsAccount() async throws {
        let good = try ScriptedIMAPServer(.init(folders: [TestFolder(name: "INBOX")]))
        let refusing = try ScriptedIMAPServer(.init(username: "sam.okafor@example.com", loginFailure: "NO [AUTHENTICATIONFAILED] Invalid credentials",
                                                    folders: [TestFolder(name: "INBOX")]))
        defer { good.shutdown(); refusing.shutdown() }
        let finder = Self.finder()
        var failed: MailFinder.SignInFailure?
        finder.startEmail([good.account(), refusing.account()], onFailure: { failed = $0 })
        await Self.waitUntil { failed != nil }
        let failure = try #require(failed)
        #expect(failure.account == 1)
        #expect(P.needsAccountScreen(failure.error))
        #expect(finder.phase == .connect && finder.scanAccounts.isEmpty)
        // Neither connection stays open.
        await Self.waitUntil { good.commands.contains { $0.hasPrefix("LOGOUT") } }
        #expect(good.commands.contains { $0.hasPrefix("LOGOUT") })
    }

    @Test @MainActor func stoppingASignInGoesBackToStart() async throws {
        let silent = try ScriptedIMAPServer(.init(silent: true))
        defer { silent.shutdown() }
        let finder = Self.finder()
        var called = false
        finder.startEmail([silent.account()], onReady: { called = true }, onFailure: { _ in called = true })
        #expect(finder.phase == .connecting)
        finder.cancel()
        #expect(finder.phase == .connect)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!called && finder.phase == .connect)
    }

    // MARK: A failed sign-in keeps the last results

    /// A finder showing the kept results of the last scan (`ImportBackgroundTests.sample`),
    /// unseen, with the kept state that goes with them.
    @MainActor
    static func finderWithLastResults() -> (MailFinder, ImportKeptResults, ImportResultsStore, [String: UUID]) {
        let store = ImportBackgroundTests.temporaryStore()
        try? store.save(ImportBackgroundTests.sample(unseen: true))
        let finder = MailFinder()
        finder.reportDirectory = nil
        let kept = ImportKeptResults(store: store)
        let added = kept.restore(into: finder)
        return (finder, kept, store, added)
    }

    /// What a failed or stopped sign-in must leave exactly as it was.
    @MainActor
    static func expectUntouched(_ finder: MailFinder, _ kept: ImportKeptResults, _ store: ImportResultsStore,
                                _ added: [String: UUID]) {
        let sample = ImportBackgroundTests.sample(unseen: true)
        #expect(finder.phase == .stopped)
        #expect(finder.candidates.map(\.id) == sample.candidates.map(\.id))
        #expect(finder.dismissed.map(\.id) == sample.dismissed.map(\.id))
        #expect(finder.error == nil && finder.checked == 64 && finder.remainingSeries == 7)
        #expect(finder.scanAccounts.map(\.account.name) == ["Home", "Studio"])
        #expect(finder.emailAddresses.isEmpty)
        #expect(finder.storedResults(endedAt: sample.endedAt, added: added, unseen: true)?.counts == sample.counts)
        // The chip, the footer's day and Settings' Last scan.
        #expect(kept.unseen && kept.storedEnd == sample.endedAt && kept.keptEnd == sample.endedAt)
        #expect(added == sample.added)
        let onDisk = store.load()
        #expect(onDisk?.added == sample.added && onDisk?.unseen == true && onDisk?.endedAt == sample.endedAt)
    }

    static func refusing(_ index: Int) -> @MainActor ([EmailAccount], Date) async throws -> EmailScanPlan {
        { _, _ in
            try await Task.sleep(for: .milliseconds(20))
            throw MailFinder.SignInFailure(account: index, error: EmailError.signInRefused(serverText: nil))
        }
    }

    static func account(_ address: String) -> EmailAccount {
        EmailAccount(host: "imap.example.com", username: address, password: "synthetic-password", address: address)
    }

    @Test @MainActor func aRefusedPasswordOnTheAccountScreenKeepsTheLastResults() async {
        let (finder, kept, store, added) = Self.finderWithLastResults()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        finder.emailPreparer = Self.refusing(0)
        let accounts = InMemoryEmailAccountStore()
        let setup = EmailSetup(store: accounts, resolver: FakeResolver())
        var form = EmailAccountForm(address: "you@gmail.com", provider: .gmail)
        form.password = "abcd efgh ijkl mnop"
        setup.open(form)
        var ready = false
        var failure: MailFinder.SignInFailure?
        // As `MailImport` does: the new scan takes over only in `onReady`.
        finder.startEmail([P.account(form)!], onReady: {
            kept.scanStarted()
            setup.signedIn(form, account: P.account(form)!, now: Self.now)
            ready = true
        }, onFailure: { failure = $0 })
        #expect(finder.phase == .connecting)
        // While it signs in, the last results are still there underneath.
        #expect(finder.candidates.map(\.id) == ["tinfoil"])
        await Self.waitUntil { failure != nil }
        #expect(!ready && failure?.account == 0)
        Self.expectUntouched(finder, kept, store, added)
        // The account screen stays, with the password to correct; nothing was saved.
        #expect(setup.form == form && accounts.accounts().isEmpty)
    }

    @Test @MainActor func aRefusedPasswordOnStartsScanAllKeepsTheLastResults() async {
        let (finder, kept, store, added) = Self.finderWithLastResults()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        finder.emailPreparer = Self.refusing(1)
        var ready = false
        var failure: MailFinder.SignInFailure?
        finder.startEmail([Self.account("you@gmail.com"), Self.account("pat@example.com")], onReady: {
            kept.scanStarted()
            ready = true
        }, onFailure: { failure = $0 })
        await Self.waitUntil { failure != nil }
        #expect(!ready && failure?.account == 1)
        Self.expectUntouched(finder, kept, store, added)
    }

    @Test @MainActor func stoppingASignInKeepsTheLastResults() async throws {
        let (finder, kept, store, added) = Self.finderWithLastResults()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        finder.emailPreparer = { _, _ in
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }
        var called = false
        finder.startEmail([Self.account("you@gmail.com")], onReady: { kept.scanStarted(); called = true },
                          onFailure: { _ in called = true })
        #expect(finder.phase == .connecting)
        finder.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!called)
        Self.expectUntouched(finder, kept, store, added)
    }

    @Test @MainActor func aSignInThatSucceedsReplacesTheLastResults() async {
        let (finder, kept, store, _) = Self.finderWithLastResults()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let source = MailScan.Source(list: { _, _ in MailScan.Page(ids: []) }, header: { _ in throw EmailError.messageUnavailable },
                                     message: { _, _ in throw EmailError.messageUnavailable }, extract: { _, _, _ in [] },
                                     sourceURL: { _ in nil }, isMessageLevel: { _ in true })
        finder.emailPreparer = { _, now in
            EmailScanPlan(window: EmailScanWindow(now: now, calendar: Self.calendar), searches: [], scopes: [],
                          source: source, sessions: [])
        }
        var ready = false
        finder.startEmail([Self.account("you@gmail.com")], onReady: {
            // Every account signed in: the new scan has taken over from the last results.
            #expect(finder.candidates.isEmpty)
            kept.scanStarted()
            ready = true
        })
        await Self.waitUntil { finder.phase == .finished }
        #expect(ready && finder.phase == .finished)
        #expect(finder.candidates.isEmpty && finder.emailAddresses == ["you@gmail.com"])
        #expect(finder.scanAccounts.map(\.account.name) == ["you@gmail.com"])
        #expect(!kept.unseen && kept.storedEnd == nil)
    }

    // MARK: Wording

    @Test func importNamesEmailNotTheMailApp() {
        typealias F = MailFinderPresentation
        let chips: [F.Chip] = [.reading(found: 2, percent: 61, lit: 17), .done(ending: .finished, found: 6, toCheck: 2),
                               .done(ending: .incomplete, found: 2, toCheck: 0), .done(ending: .stopped, found: 2, toCheck: 0)]
        #expect(chips.map(\.label) == ["Reading email · 2 found", "Email read · 6 found · 2 to check",
                                       "Email not finished · 2 found", "Scan stopped · 2 found"])
        #expect(F.endNotice(ending: .finished, found: 6, toCheck: 2)?.title == "Email read")
        #expect(F.endNotice(ending: .incomplete, found: 2, toCheck: 0)?.title == "Email reading stopped early")
        #expect(F.addMenu(keptEnd: nil, canChooseFiles: true, now: Self.now)[1].title == "Import from email…")
        #expect(F.source(accounts: 3, files: 0, mail: true) == (name: "Email", detail: "· 3 accounts"))
        #expect(F.nothingListedHint == "No receipts or renewals turned up in the last 2 years. If you expected some, check that the account allows IMAP, then choose New scan.")
        #expect(F.unavailableFoldersNotice == "Some folders couldn’t be read in that scan, so the mail in them isn’t included.")
        #expect(F.newScanHelp == "Back to Start. An email scan adds what it finds to these results")
        // Nothing a reachable screen says names the Mail app.
        var words = chips.flatMap { [$0.label, $0.accessibility] }
        words += [F.mailSourceDescription, F.privacyNote, F.nothingListedHint, F.unavailableFoldersNotice, F.newScanHelp,
                  F.filesUnavailable, F.filesDescription]
        words += F.addMenu(keptEnd: Self.now, canChooseFiles: false, now: Self.now).flatMap { [$0.title, $0.accessibilityLabel, $0.help ?? ""] }
        words += [P.intro, P.defaultLine, P.outlookLine, P.footer, P.settingsDescription([], now: Self.now)]
        for word in words {
            #expect(word.range(of: #"\bMail\b"#, options: .regularExpression) == nil, "\(word)")
        }
    }

    // MARK: Pass 2 hardening regressions

    @Test func providerEdgeCasesAndNonIMAPProviders() {
        // Yahoo! JAPAN must not be misrouted to global imap.mail.yahoo.com.
        #expect(EmailProviders.recognise("you@yahoo.co.jp") == .lookUp(domain: "yahoo.co.jp"))
        // Additional consumer aliases.
        if case .provider(let ymail) = EmailProviders.recognise("you@ymail.com") { #expect(ymail.id == .yahoo) } else { Issue.record("ymail") }
        if case .provider(let rocket) = EmailProviders.recognise("you@rocketmail.com") { #expect(rocket.id == .yahoo) } else { Issue.record("rocketmail") }
        if case .provider(let gmxAt) = EmailProviders.recognise("you@gmx.at") { #expect(gmxAt.id == .gmxNet) } else { Issue.record("gmx.at") }
        if case .provider(let gmxUk) = EmailProviders.recognise("you@gmx.co.uk") { #expect(gmxUk.id == .gmxCom) } else { Issue.record("gmx.co.uk") }
        #expect(EmailProviders.recognise("you@windowslive.com") == .microsoftPersonal)
        // Proton Mail and Tuta show clear non-IMAP warnings rather than misleading manual IMAP prompts.
        #expect(EmailProviders.recognise("you@proton.me") == .noPublicIMAP(provider: "Proton Mail"))
        #expect(EmailProviders.recognise("you@tuta.com") == .noPublicIMAP(provider: "Tuta"))
        #expect(EmailLookup.provider(forMX: ["mail.protonmail.ch"]) == .noPublicIMAP(provider: "Proton Mail"))
        #expect(EmailLookup.provider(forMX: ["mail.tutanota.de"]) == .noPublicIMAP(provider: "Tuta"))
        #expect(EmailLookup.provider(forMX: ["example.olc.protection.outlook.com"]) == .microsoft365)
        let protonLine = P.startLine(address: "you@proton.me", lookup: .none)
        #expect(protonLine.isAlert && !protonLine.setUpEnabled && protonLine.text.contains("Proton Mail"))
        // Punycode IDN TLDs are accepted; control chars are rejected.
        #expect(EmailProviders.isValidAddress("you@example.xn--p1ai"))
        #expect(!EmailProviders.isValidAddress("you\u{0000}@example.com"))
    }

    @Test func srvOptOutAndHostValidationBlockUnsafeTargets() async {
        // RFC 6186 SRV opt-out "." must NOT fall through to guessing imap.<domain>.
        let optOut = [EmailSRVRecord(priority: 0, weight: 0, port: 0, target: ".")]
        #expect(EmailLookup.interpret(domain: "example.com", mx: [], srv: optOut, guessResolves: true) == .notFound)
        let optOutResolver = FakeResolver(srv: ["_imaps._tcp.example.com": optOut], hosts: ["imap.example.com"])
        #expect(await EmailDiscovery.lookUp("example.com", resolver: optOutResolver) == .notFound)
        #expect(optOutResolver.asked.all == ["MX example.com", "SRV _imaps._tcp.example.com"])

        // Untrusted SRV targets: IP literals, localhost, .local, control chars, single-label hosts are rejected.
        for bad in ["127.0.0.1", "169.254.169.254", "localhost", "mail.local", "mail.internal", "singlelabel", "bad host.com", ""] {
            #expect(!EmailLookup.isValidHost(bad), "\(bad)")
            let srv = [EmailSRVRecord(priority: 0, weight: 0, port: 993, target: bad)]
            #expect(EmailLookup.server(fromSRV: srv) == nil, "\(bad)")
        }
        // DNSWire rejects negative offsets, control chars and spaces.
        #expect(DNSWire.name(in: Data([0]), from: -1) == nil)
        #expect(DNSWire.name(in: Data([3, 0x61, 0x00, 0x62, 0]), from: 0) == nil)
        #expect(DNSWire.name(in: Data([3, 0x61, 0x20, 0x62, 0]), from: 0) == nil)
    }

    @Test func formRedactsPasswordAndValidatesCustomHostsAndICloudCustomDomains() throws {
        var form = EmailAccountForm(address: "pat@example.com", provider: nil)
        form.password = "SuperSecret-99"
        var dumped = ""
        dump(form, to: &dumped)
        for text in [String(describing: form), String(reflecting: form), dumped] {
            #expect(!text.contains("SuperSecret-99"))
        }
        // Invalid hosts like "..." or URLs cannot pass canScan.
        for badHost in ["...", "https://imap.example.com", "imap.example.com:993", "foo bar", "localhost"] {
            form.host = badHost
            #expect(!P.canScan(form), "\(badHost)")
        }
        form.host = "imap.example.com\n"
        form.port = "993\n"
        form.userName = "pat@example.com\n"
        let account = try #require(P.account(form))
        #expect(account.host == "imap.example.com" && account.port == 993 && account.username == "pat@example.com")

        // iCloud+ custom domain requires editable primary iCloud username and preserves hyphens in password.
        var customICloud = EmailAccountForm(address: "pat@studio-north.example", provider: nil, lookup: .provider(.icloud))
        customICloud.password = "abcd efgh ijkl mnop"
        #expect(!P.canScan(customICloud))
        customICloud.userName = "pat.primary@icloud.com"
        #expect(P.canScan(customICloud))
        let icloudAccount = try #require(P.account(customICloud))
        #expect(icloudAccount.username == "pat.primary@icloud.com" && icloudAccount.password == "abcd-efgh-ijkl-mnop")
    }

    @Test func savedAccountDecodesUnknownProviderGracefully() throws {
        let json = """
        {"address":"pat@example.com","providerID":"futureProvider","host":"imap.example.com","port":993,"userName":"pat@example.com","added":0}
        """
        let decoded = try JSONDecoder().decode(SavedEmailAccount.self, from: Data(json.utf8))
        #expect(decoded.address == "pat@example.com" && decoded.providerID == nil)
    }

    @MainActor
    final class FailingEmailAccountStore: EmailAccountStore {
        var stored: [SavedEmailAccount] = []
        var lookupResult: EmailPasswordLookup = .failed(errSecAuthFailed)
        var failWrite = false
        var failRemove = false
        var removedIDs: [String] = []
        func accounts() -> [SavedEmailAccount] { stored }
        func password(for id: String) -> String? { nil }
        func passwordLookup(for id: String) -> EmailPasswordLookup { lookupResult }
        func save(_ account: SavedEmailAccount, password: String) throws {
            if failWrite { throw NSError(domain: "Keychain", code: -25293) }
            stored.append(account)
        }
        func update(_ account: SavedEmailAccount) throws {}
        func remove(id: String) throws {
            removedIDs.append(id)
            if failRemove { throw NSError(domain: "Keychain", code: -25293) }
            stored.removeAll { $0.id == id }
        }
    }

    @Test @MainActor func keychainErrorsSurfaceInsteadOfSilentlyDisappearing() {
        let saved = Self.saved("you@gmail.com", .gmail)
        let store = FailingEmailAccountStore()
        store.stored = [saved]
        let setup = EmailSetup(store: store, resolver: FakeResolver())

        let scan = setup.savedForScan()
        #expect(scan.missing == nil && scan.keychainError?.contains("Keychain") == true)

        store.failRemove = true
        setup.remove(saved)
        #expect(setup.startError?.contains("couldn’t remove") == true)

        // Unconditional remove when remember == false even if account wasn't in cached list.
        store.stored = []
        store.removedIDs = []
        store.failRemove = false
        var form = EmailAccountForm(address: "you@gmail.com", provider: .gmail)
        form.password = "abcd efgh ijkl mnop"
        form.remember = false
        setup.signedIn(form, account: P.account(form)!, now: Self.now)
        #expect(store.removedIDs == ["you@gmail.com"])
    }
}

/// The account screen's lead: step 1 leads on arrival, coming back ticks it, typing ticks
/// every link step, and the focus moves to the form once none is left. Invented addresses only.
@Suite struct EmailSetupLeadTests {
    typealias Step = EmailProvider.Step
    static let page = URL(string: "https://example.org/settings")!

    /// A provider-like list with two link steps before the field, as one that asks to turn on
    /// IMAP first and then to make an app password would have.
    static let twoLinks: [Step] = [
        Step(title: "Turn on IMAP", detail: "Settings › IMAP.", button: "Example help", url: page),
        Step(title: "Create an app password", detail: "Call it “Obolo”.", button: "Open Example", url: page),
        Step(title: "Paste it here", detail: "Spaces are fine."),
    ]

    @Test func onArrivalTheFirstLinkStepLeadsAndReturnOpensIt() {
        let form = EmailAccountForm(address: "ada@gmail.com", provider: .gmail)
        let lead = EmailSetupLead(form: form)
        #expect(lead.linkSteps == [0])
        #expect(lead.lead == 0)
        #expect(lead.mark(0) == .number(1) && lead.mark(1) == .number(2))
        #expect(lead.buttonLook(0) == .lead)
        #expect(lead.returnOpens(editing: false) == 0)
        #expect(lead.showsRing(0, editing: false))
        #expect(lead.focus(form) == .linkStep(0))
        // The field is plain until it has the focus.
        #expect(lead.fieldBorder(focused: false, password: "") == .lineStrong)
    }

    @Test func returnInAFieldStaysTheFields() {
        let lead = EmailSetupLead(steps: EmailProvider.gmail.steps)
        #expect(lead.returnOpens(editing: true) == nil)
        #expect(!lead.showsRing(0, editing: true))
        #expect(lead.buttonLook(0) == .lead)
    }

    @Test func comingBackAfterOpeningTicksTheStepAndMovesTheFocusToTheField() {
        let form = EmailAccountForm(address: "ada@icloud.com", provider: .icloud)
        var lead = EmailSetupLead(form: form)
        lead.opened(0)
        // Still leading until the user is back.
        #expect(lead.lead == 0 && lead.mark(0) == .number(1))
        do { let cameBack = lead.becameActive(); #expect(cameBack) }
        #expect(lead.mark(0) == .done)
        #expect(lead.mark(1) == .number(2))
        #expect(lead.buttonLook(0) == .plain)
        #expect(lead.lead == nil && lead.returnOpens(editing: false) == nil && !lead.showsRing(0, editing: false))
        #expect(lead.focus(form) == .password)
        #expect(lead.fieldBorder(focused: true, password: "") == .accent)
        #expect(lead.fieldBorder(focused: true, password: "abcd") == .lineStrong)
        #expect(lead.fieldBorder(focused: false, password: "") == .lineStrong)
    }

    @Test func becomingActiveWithoutOpeningTicksNothing() {
        var lead = EmailSetupLead(steps: EmailProvider.gmail.steps)
        do { let cameBack = lead.becameActive(); #expect(!cameBack) }
        #expect(lead.lead == 0 && lead.mark(0) == .number(1))
        // Opening a step that has no link does nothing either.
        lead.opened(1)
        do { let cameBack = lead.becameActive(); #expect(!cameBack) }
        // Each opening is ticked once: the next activation is an ordinary one.
        lead.opened(0)
        do { let cameBack = lead.becameActive(); #expect(cameBack) }
        do { let cameBack = lead.becameActive(); #expect(!cameBack) }
    }

    @Test func aSecondTryOnATickedStepKeepsItTickedAndMovesTheFocusAgain() {
        let form = EmailAccountForm(address: "ada@gmail.com", provider: .gmail)
        var lead = EmailSetupLead(form: form)
        lead.opened(0)
        lead.becameActive()
        lead.opened(0)
        #expect(lead.mark(0) == .done && lead.buttonLook(0) == .plain)
        do { let cameBack = lead.becameActive(); #expect(cameBack) }
        #expect(lead.mark(0) == .done && lead.focus(form) == .password)
    }

    @Test func typingWithoutOpeningTicksTheStep() {
        let form = EmailAccountForm(address: "ada@gmail.com", provider: .gmail)
        var lead = EmailSetupLead(form: form)
        lead.typed("")
        #expect(lead.lead == 0)
        lead.typed("abcd efgh")
        #expect(lead.mark(0) == .done && lead.lead == nil && lead.focus(form) == .password)
        #expect(lead.stepLabel(0).hasPrefix("Step 1, done: Create an app password."))
        // Emptying the field again does not bring the step back.
        lead.typed("")
        #expect(lead.mark(0) == .done)
    }

    @Test func withTwoLinkStepsEachLeadsInTurn() {
        var lead = EmailSetupLead(steps: Self.twoLinks)
        #expect(lead.linkSteps == [0, 1])
        #expect(lead.lead == 0 && lead.buttonLook(0) == .lead && lead.buttonLook(1) == .plain)
        lead.opened(0)
        lead.becameActive()
        #expect(lead.mark(0) == .done && lead.mark(1) == .number(2) && lead.mark(2) == .number(3))
        #expect(lead.lead == 1 && lead.buttonLook(0) == .plain && lead.buttonLook(1) == .lead)
        #expect(lead.returnOpens(editing: false) == 1 && lead.showsRing(1, editing: false) && !lead.showsRing(0, editing: false))
        lead.opened(1)
        lead.becameActive()
        #expect(lead.lead == nil && lead.mark(1) == .done && lead.mark(2) == .number(3))
    }

    @Test func withTwoLinkStepsOpeningTheSecondFirstStillLeavesTheFirstLeading() {
        var lead = EmailSetupLead(steps: Self.twoLinks)
        lead.opened(1)
        lead.becameActive()
        #expect(lead.mark(1) == .done && lead.lead == 0)
        lead.opened(0)
        lead.becameActive()
        #expect(lead.lead == nil)
    }

    @Test func withTwoLinkStepsTypingTicksBoth() {
        var lead = EmailSetupLead(steps: Self.twoLinks)
        lead.typed("x")
        #expect(lead.mark(0) == .done && lead.mark(1) == .done && lead.mark(2) == .number(3) && lead.lead == nil)
    }

    @Test func imapSwitchProvidersLeadWithTurnOnIMAP() {
        for provider in [EmailProvider.gmxNet, .gmxCom, .webDe] {
            let form = EmailAccountForm(address: "ada@example.org", provider: provider)
            var lead = EmailSetupLead(form: form)
            #expect(lead.lead == 0 && provider.steps[0].title == "Turn on IMAP")
            lead.opened(0)
            lead.becameActive()
            #expect(lead.focus(form) == .password)
        }
    }

    @Test func resetStartsTheStepsOverForAnotherAccount() {
        var lead = EmailSetupLead(steps: Self.twoLinks)
        lead.opened(0)
        lead.becameActive()
        lead.opened(1)
        lead.reset(steps: EmailProvider.gmail.steps)
        #expect(lead.steps == EmailProvider.gmail.steps)
        #expect(lead.ticked.isEmpty && lead.pending.isEmpty && lead.lead == 0)
        do { let cameBack = lead.becameActive(); #expect(!cameBack) }
        #expect(EmailSetupLead(form: EmailAccountForm(address: "ada@icloud.com", provider: .icloud))
                == EmailSetupLead(steps: EmailProvider.icloud.steps))
    }

    @Test func aServerTheUserTypesHasNoLead() {
        let form = EmailAccountForm(address: "ada@example.org", provider: nil)
        let lead = EmailSetupLead(form: form)
        #expect(lead.steps.isEmpty && lead.lead == nil)
        #expect(lead.returnOpens(editing: false) == nil)
        #expect(lead.focus(form) == .host)
        #expect(EmailSetupLead(form: nil).lead == nil)
    }

    @Test func theFormTakesTheFocusWhereItIsDue() {
        // An iCloud+ custom domain: the iCloud address first while it is empty.
        var custom = EmailAccountForm(address: "ada@studio-north.example", provider: .icloud)
        #expect(custom.needsEditableUserName && custom.userName.isEmpty)
        var lead = EmailSetupLead(form: custom)
        #expect(lead.focus(custom) == .linkStep(0))
        lead.opened(0)
        lead.becameActive()
        #expect(lead.focus(custom) == .userName)
        custom.userName = "ada@icloud.com"
        #expect(lead.focus(custom) == .password)
        // A saved account whose sign-in failed: still step 1 first, then the password.
        let saved = SavedEmailAccount(address: "ada@gmail.com", providerID: .gmail, host: "imap.gmail.com", port: 993,
                                      userName: "ada@gmail.com", added: Date(timeIntervalSince1970: 0), lastRead: nil)
        let fix = EmailAccountForm(saved: saved)
        #expect(EmailSetupLead(form: fix).focus(fix) == .linkStep(0))
        #expect(EmailSetupLead.formFocus(fix) == .password)
    }

    @Test func returnInTheFieldScansOnlyOnceScanIsOn() {
        var form = EmailAccountForm(address: "ada@gmail.com", provider: .gmail)
        form.password = "abcd efgh ijkl mno"
        #expect(!EmailSetupLead.returnScans(form))
        form.password = "abcd efgh ijkl mnop"
        #expect(EmailSetupLead.returnScans(form))
        form.password = "abcd-efgh-ijkl-mnop"
        #expect(EmailSetupLead.returnScans(form))
        form.password = "abcdefghijklmnopq"
        #expect(!EmailSetupLead.returnScans(form))
        // A mailbox password has no length to reach.
        var gmx = EmailAccountForm(address: "ada@gmx.net", provider: .gmxNet)
        #expect(!EmailSetupLead.returnScans(gmx))
        gmx.password = "pw"
        #expect(EmailSetupLead.returnScans(gmx))
    }

    @Test func voiceOverSaysWhichStepIsDone() {
        var lead = EmailSetupLead(steps: EmailProvider.gmail.steps)
        #expect(lead.stepLabel(0) == "Step 1: Create an app password. Call it “Obolo”. If Google says it isn’t available, turn on 2-Step Verification first.")
        #expect(lead.buttonLabel(0) == "Open Google, opens in your browser")
        lead.opened(0)
        lead.becameActive()
        #expect(lead.stepLabel(0) == "Step 1, done: Create an app password. Call it “Obolo”. If Google says it isn’t available, turn on 2-Step Verification first.")
        #expect(lead.stepLabel(1) == "Step 2: Paste it here. Google shows it once. Spaces are fine.")
    }
}
