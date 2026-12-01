import Foundation
import PDFKit

struct MailAccount: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let address: String
}

struct MailHeader: Decodable, Identifiable {
    let id: String
    let subject: String
    let age: Double

    var isBilling: Bool {
        let terms = #"(?i)\b(subscription|renew|receipt|invoice|billing|membership|trial|payment|abbonament|rinnov|ricevut|fattur|pagament|abonnement|renouvel|factur|reçu|prélèvement|zahlung|rechnung|abo\b)\w*"#
        return subject.range(of: terms, options: .regularExpression) != nil
    }
}

struct BillingMessage: Decodable, Sendable {
    let subject: String
    let sender: String
    let body: String
    let source: String
}

enum MailReader {
    private struct Failure: Decodable { let failure: Int }

    static func fetch<T: Decodable & Sendable>(_ args: [String], as: T.Type) async throws -> T {
        guard let script = Bundle.main.url(forResource: "MailAccess", withExtension: "scpt") else {
            throw FinderError("The Mail reader is missing from this build.")
        }
        let result = try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [script.path] + args
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw FinderError("Mail could not be opened. Open Apple Mail, finish account setup, then try again.")
            }
            if let error = try? JSONDecoder().decode(Failure.self, from: data) {
                switch error.failure {
                case -1743, -10004:
                    throw FinderError("Mail access was denied. In System Settings → Privacy & Security → Automation, allow Obolo Mail Preview to access Mail, then try again.")
                case -1712:
                    throw FinderError("Mail took too long to respond. Finish any setup in Apple Mail, then try again.")
                case -1728:
                    throw FinderError("The account, inbox, or message is unavailable. Check that the account is enabled in Apple Mail.")
                default:
                    throw FinderError("Apple Mail returned error \(error.failure). Open Mail and try again.")
                }
            }
            return try JSONDecoder().decode(T.self, from: data)
        }.value
        try Task.checkCancellation()
        return result
    }

    /// Gmail billing PDFs usually arrive as base64 MIME parts. Read text from the first
    /// three pages of matching documents entirely in memory. Scanned PDFs have no text layer.
    static func invoiceText(in raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        let mime = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var texts = [String]()
        let pieces = mime.components(separatedBy: "\n--")
        for piece in pieces where texts.count < 3 {
            guard let gap = piece.range(of: "\n\n") else { continue }
            let headers = String(piece[..<gap.lowerBound]).lowercased()
            guard headers.contains("application/pdf"),
                  headers.contains("base64"),
                  headers.range(of: "invoice|receipt|fattur|ricevut|factur|reçu|bill|rechnung", options: .regularExpression) != nil,
                  let bytes = Data(base64Encoded: String(piece[gap.upperBound...]), options: .ignoreUnknownCharacters),
                  let pdf = PDFDocument(data: bytes), !pdf.isLocked else { continue }
            let text = (0..<min(3, pdf.pageCount)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
            if !text.isEmpty { texts.append(String(text.prefix(12_000))) }
        }
        return texts
    }
}

struct FinderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
