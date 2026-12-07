import Foundation
import OboloCore
import UniformTypeIdentifiers

// Files dropped on the main window. Two things arrive this way: files for Import to read
// (PDF invoices and receipts, CSV bank and card statements) and an Obolo backup, which goes
// to the Import CSV sheet as it always has. Everything here decides from names and header
// cells, so it is tested without AppKit; `ImportDropTarget` only reads the drag and draws.

public enum ImportDrop {
    /// One dragged item, as much as is known of it.
    public struct File: Equatable, Sendable {
        public var name: String
        public var isDirectory = false
        /// For a CSV: whether its header is an Obolo backup's. Nil while unknown (not sniffed,
        /// or it could not be opened).
        public var isBackup: Bool? = nil

        public init(name: String, isDirectory: Bool = false, isBackup: Bool? = nil) {
            self.name = name
            self.isDirectory = isDirectory
            self.isBackup = isBackup
        }
    }

    public enum Kind: Equatable, Sendable { case pdf, csv, image }

    /// Raster image UTTypes accepted for on-device OCR (excludes vector SVGs and raw camera files).
    public static let imageContentTypes: [UTType] = [.png, .jpeg, .heic, .heif, .tiff, .webP, .bmp, .gif]

    /// What Import reads: PDF, CSV, and raster images (PNG, JPEG, HEIC, TIFF, WebP, etc.), told
    /// by the name's type. `.txt`, `.tsv`, folders and everything else are refused.
    public static func kind(_ file: File) -> Kind? {
        guard !file.isDirectory else { return nil }
        let ext = (file.name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .commaSeparatedText) { return .csv }
        if imageContentTypes.contains(where: { type.conforms(to: $0) }) { return .image }
        return nil
    }

    /// Where the drop lands.
    public enum Screen: Equatable, Sendable {
        /// Import, over results (also while they are read).
        case importResults
        /// Import's Start screen: nothing to join yet.
        case importStart
        /// Import's email account screen: it has no file controls, so files are not read there.
        case importAccount
        /// Home, Calendar, All or a subscription.
        case elsewhere
    }

    public enum Action: Equatable, Sendable {
        /// Nothing to do: the item goes back where it came from.
        case refuse
        /// The Import CSV sheet for the backup at this index, through `ImportCoordinator`.
        case openBackup(Int)
        /// Import reads the files at these indices; `opensImport` moves the window to Import first.
        case read([Int], opensImport: Bool)
    }

    /// Readable files that are not known to be backups: what Import would read.
    public static func scanFiles(_ files: [File]) -> [Int] {
        files.indices.filter { kind(files[$0]) != nil && files[$0].isBackup != true }
    }

    /// What a drop does. `canRead`: Add files… would work now (no read under way, the library
    /// loaded, no recovery screen, no sheet open). Backups go to the Import CSV sheet when
    /// nothing else is to be read, whenever, as the drop always did; in a drop with files to
    /// read they are left out. A CSV still unknown counts as a file to read.
    public static func action(_ files: [File], canRead: Bool, screen: Screen) -> Action {
        let scan = scanFiles(files)
        if scan.isEmpty {
            guard let backup = files.indices.first(where: { kind(files[$0]) == .csv && files[$0].isBackup == true })
            else { return .refuse }
            return .openBackup(backup)
        }
        guard canRead, screen != .importAccount else { return .refuse }
        return .read(scan, opensImport: screen == .elsewhere)
    }

    /// Whether to take the drag while it hovers, before CSVs can be told apart for sure: a
    /// lone CSV still unknown may be a backup, which is taken even while files cannot be read.
    public static func accepts(_ files: [File], canRead: Bool, screen: Screen) -> Bool {
        if action(files, canRead: canRead, screen: screen) != .refuse { return true }
        let readable = files.filter { kind($0) != nil }
        return readable.count == 1 && kind(readable[0]) == .csv && readable[0].isBackup == nil
    }

    // MARK: Backup or statement

    public enum CSVKind: Equatable, Sendable { case backup, statement }

    /// Billing-cycle headers the statement reader refuses outright (`StatementCSVParser`):
    /// a file with one is never read as a statement, so it can only be a subscription list.
    private static let cycleHeaders: Set<String> = ["billing cycle", "cycle", "billing period"]

    /// Header words only a bank or card export uses.
    private static let statementWords = ["balance", "saldo", "debit", "credit", "iban", "transaction", "booking",
                                         "valuta", "value date", "posted", "posting"]

    /// Whether a dropped CSV is an Obolo backup (or a subscription list the Import CSV sheet
    /// reads) or a statement for Import, from its first row as the backup importer reads it
    /// (`CSVImporter`: comma-separated, the header first). `isStatement`: the statement reader
    /// recognises a transaction table in the file (`StatementCSVParser.recognizesLayout`).
    ///
    /// A backup needs a name column and a price or billing-cycle column, as the importer does.
    /// A billing-cycle column (Obolo's own "Billing cycle") settles it. Without one, the file
    /// is a backup only when no transaction table is recognised and no header uses a bank's
    /// words, so a real bank export never reaches the backup sheet.
    public static func csvKind(header: [String], isStatement: Bool) -> CSVKind {
        let cells = header.map(CSVField.normalize)
        let fields = Set(header.compactMap(CSVField.matching(header:)))
        guard fields.contains(.name), fields.contains(.price) || fields.contains(.cycle) else { return .statement }
        if cells.contains(where: cycleHeaders.contains) { return .backup }
        if isStatement { return .statement }
        if cells.contains(where: { cell in statementWords.contains { cell.contains($0) } }) { return .statement }
        return .backup
    }

    /// `csvKind` over the start of a file's text.
    public static func csvKind(text: String) -> CSVKind {
        let header = CSVParser.parse(text).first ?? []
        return csvKind(header: header, isStatement: StatementCSVParser.recognizesLayout(text))
    }

    /// Bytes read to tell a CSV apart: headers and the rows the statement reader looks at.
    public static let sniffBytes = 64 * 1024

    /// `csvKind` over the start of `data`; nil when it is not text. A cut in the middle of a
    /// line is trimmed back to the last whole line, so a cut character is never misread.
    public static func csvKind(data: Data) -> CSVKind? {
        var data = data
        let utf16 = data.count >= 2 && ((data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE)
            || (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF))
        if data.count >= sniffBytes, !utf16, let newline = data.lastIndex(of: 0x0A) {
            data = data[..<newline]
        }
        guard let text = StatementCSVParser.decodeText(data) else { return nil }
        return csvKind(text: text)
    }

    // MARK: Reading the drag

    /// What is known of the file at `url`: its name, whether it is a folder, and for a CSV
    /// whether it is a backup (`sniff`). A file outside the sandbox container is opened inside
    /// the access the drop grants; one that cannot be opened stays unknown.
    public static func file(at url: URL, sniff: Bool) -> File {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let isDirectory = url.hasDirectoryPath
            || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        var file = File(name: url.lastPathComponent, isDirectory: isDirectory)
        guard sniff, kind(file) == .csv,
              let handle = try? FileHandle(forReadingFrom: url) else { return file }
        defer { try? handle.close() }
        if let data = try? handle.read(upToCount: sniffBytes), let csv = csvKind(data: data) {
            file.isBackup = csv == .backup
        }
        return file
    }
}

// MARK: - Words

public extension MailFinderPresentation {
    /// The drop overlay's title and the label under it.
    struct DropOverlay: Equatable, Sendable {
        public let title: String
        public let label: String

        public init(title: String, label: String) {
            self.title = title
            self.label = label
        }
    }

    /// The overlay while files hover over the window, or nil when there is none: nothing Import
    /// would read, or files cannot be read now. "Drop to read 3 files" on Import, counting only
    /// the files it would read; "Drop to import" anywhere else, where the drop opens Import.
    static func dropOverlay(_ files: [ImportDrop.File], canRead: Bool, screen: ImportDrop.Screen) -> DropOverlay? {
        guard case .read(let indices, _) = ImportDrop.action(files, canRead: canRead, screen: screen) else { return nil }
        switch screen {
        case .importResults:
            return DropOverlay(title: "Drop to read " + self.files(indices.count), label: "They join these results")
        case .importStart, .importAccount:
            return DropOverlay(title: "Drop to read " + self.files(indices.count), label: "Read on \(ImportDevice.thisDevice)")
        case .elsewhere:
            return DropOverlay(title: "Drop to import", label: "Opens Import here")
        }
    }
}
