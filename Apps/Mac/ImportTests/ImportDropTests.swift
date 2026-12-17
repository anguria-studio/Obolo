import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Files dropped on the main window: which are read, what the drop does on each screen, the
/// overlay's words, and telling an Obolo backup from a bank statement by its header.
@Suite struct ImportDropTests {
    typealias D = ImportDrop
    typealias P = MailFinderPresentation

    private func file(_ name: String, folder: Bool = false, backup: Bool? = nil) -> D.File {
        D.File(name: name, isDirectory: folder, isBackup: backup)
    }

    // MARK: Readable types

    @Test func pdfCSVAndImagesAreReadAndNothingElse() {
        #expect(D.kind(file("invoice.pdf")) == .pdf)
        #expect(D.kind(file("INVOICE.PDF")) == .pdf)
        #expect(D.kind(file("statement.csv")) == .csv)
        #expect(D.kind(file("Statement.CSV")) == .csv)
        #expect(D.kind(file("receipt.png")) == .image)
        #expect(D.kind(file("RECEIPT.JPG")) == .image)
        #expect(D.kind(file("photo.heic")) == .image)
        #expect(D.kind(file("scan.tiff")) == .image)
        #expect(D.kind(file("notes.txt")) == nil)
        #expect(D.kind(file("export.tsv")) == nil)
        #expect(D.kind(file("vector.svg")) == nil)
        #expect(D.kind(file("sheet.xlsx")) == nil)
        #expect(D.kind(file("README")) == nil)
        // A folder is never read, whatever its name.
        #expect(D.kind(file("Statements", folder: true)) == nil)
        #expect(D.kind(file("archive.csv", folder: true)) == nil)
    }

    // MARK: What a drop does

    @Test func nothingReadableIsRefused() {
        for screen in [D.Screen.importResults, .importStart, .elsewhere] {
            #expect(D.action([file("notes.txt"), file("Folder", folder: true)], canRead: true, screen: screen) == .refuse)
            #expect(!D.accepts([file("sheet.xlsx")], canRead: true, screen: screen))
            #expect(P.dropOverlay([file("sheet.xlsx")], canRead: true, screen: screen) == nil)
        }
        #expect(D.action([], canRead: true, screen: .elsewhere) == .refuse)
    }

    @Test func onImportFilesJoinWithoutMovingAndOnlyReadableOnesAreRead() {
        let files = [file("a.pdf"), file("notes.txt"), file("b.csv", backup: false), file("Folder", folder: true)]
        #expect(D.action(files, canRead: true, screen: .importResults) == .read([0, 2], opensImport: false))
        #expect(D.action(files, canRead: true, screen: .importStart) == .read([0, 2], opensImport: false))
    }

    @Test func elsewhereTheWindowMovesToImportFirst() {
        #expect(D.action([file("a.pdf")], canRead: true, screen: .elsewhere) == .read([0], opensImport: true))
    }

    @Test func nothingIsReadWhileFilesCannotBeRead() {
        let files = [file("a.pdf"), file("b.csv", backup: false)]
        for screen in [D.Screen.importResults, .importStart, .elsewhere] {
            #expect(D.action(files, canRead: false, screen: screen) == .refuse)
            #expect(!D.accepts(files, canRead: false, screen: screen))
            #expect(P.dropOverlay(files, canRead: false, screen: screen) == nil)
        }
    }

    @Test func theAccountScreenReadsNoFiles() {
        #expect(D.action([file("a.pdf")], canRead: true, screen: .importAccount) == .refuse)
        #expect(P.dropOverlay([file("a.pdf")], canRead: true, screen: .importAccount) == nil)
    }

    @Test func aBackupAloneOpensTheImportSheetAnywhereAndAnytime() {
        for screen in [D.Screen.importResults, .importStart, .importAccount, .elsewhere] {
            for canRead in [true, false] {
                #expect(D.action([file("Obolo.csv", backup: true)], canRead: canRead, screen: screen) == .openBackup(0))
                // Unreadable files beside it do not change that.
                #expect(D.action([file("notes.txt"), file("Obolo.csv", backup: true)], canRead: canRead, screen: screen)
                        == .openBackup(1))
                // No overlay: it is not something Import reads.
                #expect(P.dropOverlay([file("Obolo.csv", backup: true)], canRead: canRead, screen: screen) == nil)
            }
        }
    }

    @Test func inAMixedDropBackupsAreLeftOut() {
        let files = [file("Obolo.csv", backup: true), file("a.pdf"), file("bank.csv", backup: false)]
        #expect(D.action(files, canRead: true, screen: .elsewhere) == .read([1, 2], opensImport: true))
        #expect(P.dropOverlay(files, canRead: true, screen: .importResults)?.title == "Drop to read 2 files")
    }

    @Test func anUnknownCSVCountsAsAFileToReadButMayStillBeABackup() {
        let unknown = [file("export.csv")]
        #expect(D.action(unknown, canRead: true, screen: .importResults) == .read([0], opensImport: false))
        // While files cannot be read, the drag is taken in case it is a backup; the drop decides.
        #expect(D.accepts(unknown, canRead: false, screen: .elsewhere))
        #expect(P.dropOverlay(unknown, canRead: false, screen: .elsewhere) == nil)
        // Once known to be a statement, it is not.
        #expect(!D.accepts([file("export.csv", backup: false)], canRead: false, screen: .elsewhere))
        #expect(!D.accepts([file("a.pdf"), file("export.csv")], canRead: false, screen: .elsewhere))
    }

    // MARK: Overlay words

    @Test func overlayWordsFollowTheScreen() {
        let three = [file("a.pdf"), file("b.pdf"), file("c.csv", backup: false), file("d.txt")]
        #expect(P.dropOverlay(three, canRead: true, screen: .importResults)
                == P.DropOverlay(title: "Drop to read 3 files", label: "They join these results"))
        #expect(P.dropOverlay([file("a.pdf")], canRead: true, screen: .importResults)
                == P.DropOverlay(title: "Drop to read 1 file", label: "They join these results"))
        #expect(P.dropOverlay(three, canRead: true, screen: .importStart)
                == P.DropOverlay(title: "Drop to read 3 files", label: "Read on this Mac"))
        #expect(P.dropOverlay(three, canRead: true, screen: .elsewhere)
                == P.DropOverlay(title: "Drop to import", label: "Opens Import here"))
    }

    // MARK: Backup or statement

    private static let exportHeader = CSVField.exportOrder.map(\.exportHeader)

    private static func csv(_ rows: [[String]], separator: String = ",") -> String {
        rows.map { $0.joined(separator: separator) }.joined(separator: "\n") + "\n"
    }

    @Test func oboloExportIsABackup() throws {
        var row = Array(repeating: "", count: Self.exportHeader.count)
        row[1] = "Sample Music"
        row[3] = "9.99"
        row[4] = "EUR"
        row[7] = "Monthly"
        row[8] = "2026-01-05"
        let text = Self.csv([Self.exportHeader, row])
        #expect(D.csvKind(header: Self.exportHeader, isStatement: false) == .backup)
        #expect(D.csvKind(text: text) == .backup)
        #expect(D.csvKind(data: Data(text.utf8)) == .backup)
        #expect(D.csvKind(data: Data(("\u{FEFF}" + text).utf8)) == .backup)
        // A billing-cycle column settles it even beside a date and an amount.
        #expect(D.csvKind(header: ["Name", "Amount", "Date", "Billing cycle"], isStatement: false) == .backup)
    }

    @Test func handMadeSubscriptionListsAreBackups() {
        #expect(D.csvKind(text: Self.csv([["Name", "Price"], ["Sample Cloud", "4.99"]])) == .backup)
        #expect(D.csvKind(text: Self.csv([["Service", "Cost", "Billing"], ["Sample Video", "12", "monthly"]])) == .backup)
        #expect(D.csvKind(text: Self.csv([["Subscription", "Cycle", "Notes"], ["Sample News", "yearly", ""]])) == .backup)
    }

    @Test(arguments: CSVField.cycle.aliases)
    func subscriptionCycleAliasesWinOverStatementHeaders(_ header: String) throws {
        let csv = Self.csv([["Name", "Amount", "Date", header.capitalized], ["Sample Cloud", "9.99", "2026-01-01", "monthly"]])
        let preview = try CSVImporter.preview(data: Data(csv.utf8), document: .initial())
        #expect(preview.rows.first?.isImportable == true)
        #expect(!StatementCSVParser.recognizesLayout(csv))
        #expect(D.csvKind(text: csv) == .backup)
        #expect(D.csvKind(header: ["Name", "Amount", "Date", header], isStatement: true) == .backup)
    }

    @Test func bankExportsAreStatements() {
        // A transaction table the statement reader recognises, with any delimiter.
        #expect(D.csvKind(text: Self.csv([["Date", "Name", "Amount"], ["2026-07-10", "Sample Music", "-9.99"]])) == .statement)
        #expect(D.csvKind(text: Self.csv([["Type", "Started Date", "Description", "Amount", "Currency", "Balance"],
                                          ["CARD_PAYMENT", "2026-07-10", "SAMPLE MUSIC", "-9.99", "EUR", "100.00"]]))
                == .statement)
        #expect(D.csvKind(text: Self.csv([["Data", "Descrizione", "Importo"], ["10/07/2026", "SAMPLE", "-9,99"]],
                                         separator: ";")) == .statement)
        // A name and an amount beside a bank's words, even with no table recognised.
        #expect(D.csvKind(header: ["Name", "Amount", "Balance"], isStatement: false) == .statement)
        #expect(D.csvKind(header: ["Name", "Amount", "IBAN"], isStatement: false) == .statement)
        // The statement reader's word wins over a name and a price.
        #expect(D.csvKind(header: ["Name", "Price"], isStatement: true) == .statement)
        // Without a name column the backup sheet could not read it.
        #expect(D.csvKind(text: Self.csv([["Merchant", "Price"], ["Sample", "1"]])) == .statement)
        #expect(D.csvKind(text: "") == .statement)
    }

    @Test func notTextIsNotSniffed() {
        #expect(D.csvKind(data: Data([0x00, 0x01, 0x02, 0x00])) == nil)
    }

    @Test func aLongFileIsSniffedFromItsStart() {
        let row = "Sample Cloud,4.99,monthly\n"
        let text = "Name,Price,Billing cycle\n" + String(repeating: row, count: D.sniffBytes / row.utf8.count + 10)
        let cut = Data(text.utf8).prefix(D.sniffBytes)
        #expect(D.csvKind(data: Data(cut)) == .backup)
    }

    // MARK: Reading a dropped file

    @Test func aFileOnDiskIsNamedAndSniffed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImportDropTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let backup = folder.appendingPathComponent("Obolo export.csv")
        try Data(Self.csv([Self.exportHeader]).utf8).write(to: backup)
        #expect(D.file(at: backup, sniff: true) == D.File(name: "Obolo export.csv", isBackup: true))

        let bank = folder.appendingPathComponent("bank.csv")
        try Data(Self.csv([["Date", "Description", "Amount"], ["2026-07-10", "SAMPLE", "-1.00"]]).utf8).write(to: bank)
        #expect(D.file(at: bank, sniff: true).isBackup == false)
        #expect(D.file(at: bank, sniff: false).isBackup == nil)

        let pdf = folder.appendingPathComponent("invoice.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        #expect(D.file(at: pdf, sniff: true) == D.File(name: "invoice.pdf"))

        let sub = folder.appendingPathComponent("archive.csv", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(D.file(at: URL(fileURLWithPath: sub.path), sniff: true).isDirectory)

        // Gone before the drop: known by name only.
        #expect(D.file(at: folder.appendingPathComponent("missing.csv"), sniff: true)
                == D.File(name: "missing.csv"))
    }
}
