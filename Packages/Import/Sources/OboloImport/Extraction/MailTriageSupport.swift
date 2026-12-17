import Foundation

// Types `MailTriage` is spelled with, kept apart from it.

/// One message's From, Subject, date and snippet: what triage clusters on.
struct MailMessageHeader: Sendable, Identifiable, Hashable {
    let id: String
    let sender: String
    let subject: String
    let date: Date
    let snippet: String
    /// To header. Used only to recognise the mailbox owner's own name.
    var to: String = ""
}

/// Relative request costs of reading mail, used only by `MailTriage.Cost` to compare a
/// triaged read plan with reading every message: a full read, a header read and a listing.
enum MailReadCost {
    static let fullRead = 60
    static let headerRead = 20
    static let list = 5
    /// Average pacing floor in milliseconds per unit, for the cost estimate's minutes.
    static let millisecondsPerUnit = 11
}
