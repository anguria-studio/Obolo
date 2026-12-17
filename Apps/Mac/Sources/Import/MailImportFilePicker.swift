import AppKit
import UniformTypeIdentifiers
import OboloImport

extension MailImport {
    /// The macOS file picker: PDF invoices/receipts, raster images, and CSV bank statements,
    /// several at once. `beforeRead` runs after files are chosen and before reading starts
    /// (so callers can present Import first).
    @discardableResult
    func chooseFiles(beforeRead: () -> Void = {}) -> Bool {
        guard canChooseFiles else { return false }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .commaSeparatedText] + ImportDrop.imageContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        panel.prompt = "Read"
        panel.message = "Choose PDF invoices, statements, images, or CSV bank statements. Obolo reads them on \(ImportDevice.thisDevice)."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return false }
        // The read's clock starts at the picker's OK, before any file is opened.
        let chosen = Date()
        beforeRead()
        readFiles(panel.urls, startedAt: chosen)
        return true
    }
}
