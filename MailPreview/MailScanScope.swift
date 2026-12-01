import Foundation

struct MailScanWindow {
    let start: Date
    let end: Date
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

struct ScanMailbox: Hashable {
    let path: [String]
    var label: String { path.last ?? "" }

    static func select(from paths: [[String]]) -> [Self] {
        let allMailNames: Set<String> = ["all mail", "tutti i messaggi", "tous les messages", "alle nachrichten",
            "todos", "todos los correos", "todos os e-mails", "todas as mensagens", "alle e-mail", "すべてのメール", "所有邮件", "所有郵件"]
        let googleRoots: Set<String> = ["[gmail]", "[google mail]", "[googlemail]"]
        let excluded: Set<String> = ["sent", "sent mail", "sent items", "drafts", "outbox", "spam", "junk", "junk email",
            "trash", "bin", "deleted items", "posta inviata", "bozze", "cestino", "posta indesiderata", "messages envoyés",
            "éléments envoyés", "brouillons", "corbeille", "indésirables", "gesendet", "entwürfe", "papierkorb"]
        let boxes = paths.filter { !$0.isEmpty }.map(Self.init(path:))
        let allMail = boxes.filter { box in
            allMailNames.contains(box.label.lowercased()) &&
            (box.path.count == 1 || box.path.dropLast().contains { googleRoots.contains($0.lowercased()) })
        }
        if let archive = allMail.max(by: { $0.path.count < $1.path.count }) { return [archive] }
        return boxes.filter { box in
            !googleRoots.contains(box.label.lowercased()) && !box.path.contains { excluded.contains($0.lowercased()) }
        }
    }
}

struct BillingCandidate {
    let header: MailHeader
    let mailbox: ScanMailbox
    let date: Date

    private enum Key: Hashable {
        case internet(String)
        case local(ScanMailbox, String)
    }

    // Gmail labels may expose multiple copies of the same received email.
    struct Selector {
        private var seen = Set<Key>()
        mutating func select(_ candidates: [BillingCandidate]) -> [BillingCandidate] {
            candidates.sorted { $0.date > $1.date }.filter { candidate in
                guard candidate.header.isBilling else { return false }
                let identity = candidate.header.identity.trimmingCharacters(in: .whitespacesAndNewlines)
                let key: Key = identity.isEmpty ? .local(candidate.mailbox, candidate.header.id) : .internet(identity)
                return seen.insert(key).inserted
            }
        }
    }
}
