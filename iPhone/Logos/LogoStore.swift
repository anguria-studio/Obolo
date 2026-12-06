import Foundation

/// What the sync engine asks of the logos, over the phone's own files.
@MainActor
struct LogoStore: SyncedLogoStore {
    enum StoreError: LocalizedError {
        case notAnImage

        var errorDescription: String? { "Obolo cannot read the synced logo." }
    }

    static let shared = LogoStore(directory: PhoneLogoFiles.standard.directory)

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    private var files: PhoneLogoFiles { PhoneLogoFiles(directory: directory) }

    nonisolated static func filename(for id: UUID) -> String { PhoneLogoFiles.filename(for: id) }

    func delete(filename: String) { files.delete(filename) }

    /// The Mac's rule: iCloud carries a logo again with every change of its row, so the one
    /// on disk stays, with its dark version. Another replaces both, and its dark version is
    /// asked for here. Answers whether it was written.
    @discardableResult
    func storeArrived(imageData: Data, for id: UUID) throws -> Bool {
        guard let png = PhoneLogoPixels.png(imageData) else { throw StoreError.notAnImage }
        let name = Self.filename(for: id)
        guard let url = files.url(name), let dark = files.darkURL(besideLogo: name) else { return false }
        if matchesImage(imageData, encoded: png, at: url) { return false }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: url, options: .atomic)
        try? FileManager.default.removeItem(at: dark)
        NotificationCenter.default.post(name: PhoneLogoFiles.changed, object: nil)
        NotificationCenter.default.post(name: PhoneLogoFiles.arrived, object: nil, userInfo: ["id": id, "directory": directory])
        return true
    }

    func containsArrivedImage(_ imageData: Data, for id: UUID) throws -> Bool {
        guard let png = PhoneLogoPixels.png(imageData) else { throw StoreError.notAnImage }
        guard let url = files.url(Self.filename(for: id)) else { return false }
        return matchesImage(imageData, encoded: png, at: url)
    }

    private func matchesImage(_ imageData: Data, encoded png: Data, at url: URL) -> Bool {
        guard let current = try? Data(contentsOf: url) else { return false }
        return current == png || current == imageData
    }
}
