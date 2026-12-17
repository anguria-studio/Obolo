import Foundation

struct MailScanWindow {
    /// General billing mail: 13 months, one renewal of a yearly plan plus a month.
    let start: Date
    let end: Date
    /// The searches' months, newest first. Each Mail search covers one month of one folder.
    let months: [DateInterval]

    init(now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        start = calendar.date(byAdding: .month, value: -13, to: today)!
        end = now
        // Mail's scripting dates have second precision. Use half-open ranges so a
        // message on a month boundary is included exactly once.
        var upper = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 1)
        var intervals = [DateInterval]()
        while upper > start {
            let monthStart = calendar.dateInterval(of: .month, for: upper.addingTimeInterval(-1))!.start
            let lower = max(start, monthStart)
            intervals.append(DateInterval(start: lower, end: upper))
            upper = lower
        }
        months = intervals
    }

    var label: String {
        [start, end].map { $0.formatted(date: .abbreviated, time: .omitted) }.joined(separator: " – ")
    }
}

/// One Mail account a scan reads: the account and the folders its catalog chose.
public struct MailScanAccount: Sendable, Equatable {
    public let account: MailAccount
    public let mailboxes: [ScanMailbox]

    public init(account: MailAccount, mailboxes: [ScanMailbox]) {
        self.account = account
        self.mailboxes = mailboxes
    }
}

/// One Apple Mail search of a scan: a month of one folder of one account.
struct AppleMailSearch: Sendable, Equatable {
    let period: DateInterval
    let accountID: String
    let mailbox: ScanMailbox

    /// Every search of a multi-account scan, newest month first and, within a month, the
    /// accounts and their folders in Mail's order, so the newest mail of every account is
    /// read before older mail of any. Accounts without a folder add nothing.
    static func plan(months: [DateInterval], accounts: [MailScanAccount]) -> [AppleMailSearch] {
        months.flatMap { month in
            accounts.flatMap { entry in
                entry.mailboxes.map { AppleMailSearch(period: month, accountID: entry.account.id, mailbox: $0) }
            }
        }
    }

    /// The folders a sender-filtered dive into older mail walks through, one per page token,
    /// in the same account order.
    static func diveFolders(_ accounts: [MailScanAccount]) -> [(accountID: String, mailbox: ScanMailbox)] {
        accounts.flatMap { entry in entry.mailboxes.map { (entry.account.id, $0) } }
    }
}

struct MailboxCatalog: Decodable, Sendable {
    let folders: [ScanMailbox]
    let unavailable: Int
}

public struct ScanMailbox: Decodable, Hashable, Sendable {
    public let path: [String]
    public let handle: Int
    public var label: String { path.last ?? "" }

    public init(path: [String], handle: Int) {
        self.path = path
        self.handle = handle
    }

    // Mail can expose "[Gmail]/All Mail" as a single name or as two levels.
    private var displayComponents: [String] {
        path.flatMap { $0.split(separator: "/").map { $0.lowercased() } }
    }

    /// Folder names never read: sent mail, drafts, outboxes, junk and trash. The IMAP reader
    /// (`IMAPFolder.select`) applies the same names besides the special-use flags.
    /// Sent, drafts, outbox, junk and trash folders by name, lowercased, for servers and accounts
    /// that do not flag them: English, Italian, French, German, Spanish, Dutch and Portuguese.
    static let excludedNames: Set<String> = [
        // English
        "sent", "sent mail", "sent items", "sent messages", "draft", "drafts", "outbox", "spam", "junk", "junk email",
        "junk e-mail", "bulk mail", "trash", "bin", "deleted", "deleted items", "deleted messages",
        // Italian
        "posta inviata", "inviata", "inviati", "elementi inviati", "bozza", "bozze", "posta in uscita", "posta indesiderata",
        "cestino", "posta eliminata", "elementi eliminati",
        // French
        "envoyés", "messages envoyés", "éléments envoyés", "brouillon", "brouillons", "boîte d'envoi", "indésirables",
        "courrier indésirable", "pourriel", "pourriels", "corbeille", "éléments supprimés", "messages supprimés",
        // German
        "gesendet", "gesendete elemente", "gesendete objekte", "gesendete nachrichten", "entwurf", "entwürfe",
        "postausgang", "junk-e-mail", "papierkorb", "gelöscht", "gelöschte elemente", "gelöschte objekte",
        // Spanish
        "enviados", "elementos enviados", "mensajes enviados", "borrador", "borradores", "bandeja de salida",
        "correo no deseado", "no deseado", "papelera", "elementos eliminados", "eliminados",
        // Dutch
        "verzonden", "verzonden items", "verzonden berichten", "concepten", "postvak uit", "ongewenst",
        "ongewenste e-mail", "ongewenste mail", "prullenbak", "verwijderd", "verwijderde items",
        // Portuguese
        "itens enviados", "mensagens enviadas", "rascunho", "rascunhos", "caixa de saída", "lixo eletrônico",
        "lixo eletrónico", "lixo electrónico", "lixeira", "reciclagem", "itens excluídos", "itens eliminados", "excluídos",
    ]

    /// Folded (lowercased + diacritic-insensitive) excluded names so unaccented folders like
    /// "Envoyes", "Entwurfe", or "Excluidos" are excluded when special-use flags are absent.
    private static let foldedExcludedNames: Set<String> = Set(excludedNames.map(foldFolderName))

    private static func foldFolderName(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func isExcludedName(_ name: String) -> Bool {
        foldedExcludedNames.contains(foldFolderName(name))
    }

    static func select(from boxes: [Self]) -> [Self] {
        let allMailNames: Set<String> = ["all mail", "tutti i messaggi", "tous les messages", "alle nachrichten",
            "todos", "todos los correos", "todos os e-mails", "todas as mensagens", "alle e-mail", "すべてのメール", "所有邮件", "所有郵件"]
        let googleRoots: Set<String> = ["[gmail]", "[google mail]", "[googlemail]"]
        let allMail = boxes.filter { box in
            let components = box.displayComponents
            guard let leaf = components.last else { return false }
            return allMailNames.contains(leaf) && (components.count == 1 || components.dropLast().contains(where: googleRoots.contains))
        }
        if let archive = allMail.max(by: { $0.path.count < $1.path.count }) { return [archive] }
        return boxes.filter { box in
            !googleRoots.contains(box.label.lowercased()) && !box.displayComponents.contains(where: isExcludedName)
        }
    }
}

/// Apple Mail messages from one header fetch, in the form triage reads.
enum AppleMailListing {
    struct Entry: Sendable {
        let header: MailTriage.Header
        /// Mail's own message id inside `mailbox`.
        let localID: String
        let mailbox: ScanMailbox
        /// The Mail account the folder belongs to. Nil for a single-account listing.
        var accountID: String? = nil
    }

    /// Billing subjects and mail from payment intermediaries. The scan id is the RFC
    /// Message-ID when Mail exposes one, so a message filed under several Gmail labels is
    /// one message; otherwise it is local to its folder.
    static func entries(_ rows: [MailHeader], mailbox: ScanMailbox, account: String? = nil, fetched: Date) -> [Entry] {
        rows.compactMap { row in
            let sender = row.sender ?? ""
            guard row.isBilling || MerchantResolver.channel(forSender: sender) != .direct else { return nil }
            return makeEntry(row, mailbox: mailbox, account: account, fetched: fetched)
        }
    }

    /// Every header returned by a sender-filtered older-mail dive (no billing-subject gate;
    /// `MailScan.dive` keeps only messages that cluster with the known subscription series).
    static func diveEntries(_ rows: [MailHeader], mailbox: ScanMailbox, account: String? = nil, fetched: Date) -> [Entry] {
        rows.map { makeEntry($0, mailbox: mailbox, account: account, fetched: fetched) }
    }

    /// A message with no Message-ID is local to its folder, and folder handles are numbered
    /// per account, so the account is part of its id.
    private static func makeEntry(_ row: MailHeader, mailbox: ScanMailbox, account: String?, fetched: Date) -> Entry {
        let sender = row.sender ?? ""
        let identity = row.identity.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = account.map { "local-\($0)-\(mailbox.handle)-\(row.id)" } ?? "local-\(mailbox.handle)-\(row.id)"
        let id = identity.isEmpty ? local : identity
        let header = MailTriage.Header(id: id, sender: sender, subject: row.subject,
                                       date: fetched.addingTimeInterval(-row.age), snippet: "")
        return Entry(header: header, localID: row.id, mailbox: mailbox, accountID: account)
    }
}
