import Foundation

struct MailScanWindow {
    /// General billing mail: 13 months, one renewal of a yearly plan plus a month.
    let start: Date
    let end: Date
    /// Full 13-month general billing window for Gmail queries (avoids 14x monthly query overhead).
    let recentHistory: DateInterval
    let months: [DateInterval]
    /// Enrolment documents: 4 years. Gyms, insurance and utilities paid by direct debit
    /// may have written only once, at sign-up.
    let extendedHistory: DateInterval
    /// Google Play, the App Store, payment processors and PayPal: 26 months, two renewals
    /// of a yearly plan.
    let playHistory: DateInterval

    init(now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        start = calendar.date(byAdding: .month, value: -13, to: today)!
        end = now
        // Mail's scripting dates have second precision. Use half-open ranges so a
        // message on a month boundary is included exactly once.
        var upper = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 1)
        recentHistory = DateInterval(start: start, end: upper)
        extendedHistory = DateInterval(start: calendar.date(byAdding: .year, value: -4, to: today)!, end: upper)
        playHistory = DateInterval(start: calendar.date(byAdding: .month, value: -26, to: today)!, end: upper)
        var intervals = [DateInterval]()
        while upper > start {
            let monthStart = calendar.dateInterval(of: .month, for: upper.addingTimeInterval(-1))!.start
            let lower = max(start, monthStart)
            intervals.append(DateInterval(start: lower, end: upper))
            upper = lower
        }
        months = intervals
    }

    /// Every Gmail search of a scan, in order. Scopes overlap; dedupe message ids across them.
    var gmailScopes: [(DateInterval, GmailReader.SearchScope)] {
        [(playHistory, .googlePlay), (playHistory, .merchantOfRecord), (playHistory, .payPal)] +
            GmailReader.SearchScope.enrolment.map { (extendedHistory, $0) } +
            GmailReader.SearchScope.recentBilling.map { (recentHistory, $0) }
    }

    var label: String {
        [start, end].map { $0.formatted(date: .abbreviated, time: .omitted) }.joined(separator: " – ")
    }
}

struct MailboxCatalog: Decodable, Sendable {
    let folders: [ScanMailbox]
    let unavailable: Int
}

struct ScanMailbox: Decodable, Hashable, Sendable {
    let path: [String]
    let handle: Int
    var label: String { path.last ?? "" }

    // Mail can expose "[Gmail]/All Mail" as a single name or as two levels.
    private var displayComponents: [String] {
        path.flatMap { $0.split(separator: "/").map { $0.lowercased() } }
    }

    static func select(from boxes: [Self]) -> [Self] {
        let allMailNames: Set<String> = ["all mail", "tutti i messaggi", "tous les messages", "alle nachrichten",
            "todos", "todos los correos", "todos os e-mails", "todas as mensagens", "alle e-mail", "すべてのメール", "所有邮件", "所有郵件"]
        let googleRoots: Set<String> = ["[gmail]", "[google mail]", "[googlemail]"]
        let excluded: Set<String> = ["sent", "sent mail", "sent items", "drafts", "outbox", "spam", "junk", "junk email",
            "trash", "bin", "deleted items", "posta inviata", "bozze", "cestino", "posta indesiderata", "messages envoyés",
            "éléments envoyés", "brouillons", "corbeille", "indésirables", "gesendet", "entwürfe", "papierkorb"]
        let allMail = boxes.filter { box in
            let components = box.displayComponents
            guard let leaf = components.last else { return false }
            return allMailNames.contains(leaf) && (components.count == 1 || components.dropLast().contains(where: googleRoots.contains))
        }
        if let archive = allMail.max(by: { $0.path.count < $1.path.count }) { return [archive] }
        return boxes.filter { box in
            !googleRoots.contains(box.label.lowercased()) && !box.displayComponents.contains(where: excluded.contains)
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
    }

    /// Billing subjects and mail from payment intermediaries. The scan id is the RFC
    /// Message-ID when Mail exposes one, so a message filed under several Gmail labels is
    /// one message; otherwise it is local to its folder.
    static func entries(_ rows: [MailHeader], mailbox: ScanMailbox, fetched: Date) -> [Entry] {
        rows.compactMap { row in
            let sender = row.sender ?? ""
            guard row.isBilling || MerchantResolver.channel(forSender: sender) != .direct else { return nil }
            return makeEntry(row, mailbox: mailbox, fetched: fetched)
        }
    }

    /// Every header returned by a sender-filtered older-mail dive (no billing-subject gate;
    /// `MailScan.dive` keeps only messages that cluster with the known subscription series).
    static func diveEntries(_ rows: [MailHeader], mailbox: ScanMailbox, fetched: Date) -> [Entry] {
        rows.map { makeEntry($0, mailbox: mailbox, fetched: fetched) }
    }

    private static func makeEntry(_ row: MailHeader, mailbox: ScanMailbox, fetched: Date) -> Entry {
        let sender = row.sender ?? ""
        let identity = row.identity.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = identity.isEmpty ? "local-\(mailbox.handle)-\(row.id)" : identity
        let header = MailTriage.Header(id: id, sender: sender, subject: row.subject,
                                       date: fetched.addingTimeInterval(-row.age), snippet: "")
        return Entry(header: header, localID: row.id, mailbox: mailbox)
    }
}
