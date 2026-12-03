import Foundation
import OboloCore

/// The logo files beside the library, under the Mac's names: `<uuid>.png`, and
/// `<uuid>-dark.png` for a site's own dark icon.
struct PhoneLogoFiles: Sendable {
    let directory: URL

    /// Posted when a logo was written or removed.
    static let changed = Notification.Name("PhoneLogoFilesChanged")

    /// Posted when one came through iCloud: its `id`, and the `directory`.
    static let arrived = Notification.Name("PhoneLogoFilesArrived")

    static let standard: PhoneLogoFiles = {
        #if DEBUG
        // A fixture's logos stay away from the library's.
        if UserDefaults.standard.string(forKey: "fixture") != nil {
            return PhoneLogoFiles(directory: FileManager.default.temporaryDirectory.appending(path: "fixture-icons", directoryHint: .isDirectory))
        }
        #endif
        return PhoneLogoFiles(
            directory: URL.applicationSupportDirectory
                .appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
                .appending(path: "Icons", directoryHint: .isDirectory)
        )
    }()

    /// Writes a logo as `<id>.png`, at most 256 pixels, with the site's dark version beside
    /// it. `nil` when the data is not an image worth keeping.
    func store(_ data: Data, dark: Data?, for id: UUID) -> String? {
        let name = Self.filename(for: id)
        guard let url = url(name), let darkURL = darkURL(besideLogo: name), let png = PhoneLogoPixels.png(data),
              write(png, to: url)
        else { return nil }
        // A new logo may have no dark version; an old one must not linger beside it.
        try? FileManager.default.removeItem(at: darkURL)
        if let darkPNG = dark.flatMap(PhoneLogoPixels.png) { _ = write(darkPNG, to: darkURL) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return name
    }

    func has(_ filename: String) -> Bool {
        url(filename).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    func hasDark(besideLogo filename: String) -> Bool {
        darkURL(besideLogo: filename).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    /// A dark version found after its logo.
    func storeDark(_ data: Data, besideLogo filename: String) {
        guard let url = darkURL(besideLogo: filename), let png = PhoneLogoPixels.png(data), write(png, to: url) else { return }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    static func filename(for id: UUID) -> String { "\(id.uuidString).png" }

    /// Only the store's own shape of a name ever reaches a path.
    func url(_ filename: String) -> URL? {
        Icon.isValidImageFilename(filename) ? directory.appending(path: filename, directoryHint: .notDirectory) : nil
    }

    func darkURL(besideLogo filename: String) -> URL? {
        guard url(filename) != nil else { return nil }
        let stem = (filename as NSString).deletingPathExtension
        return directory.appending(path: "\(stem)-dark.png", directoryHint: .notDirectory)
    }

    /// Copies a logo, and its dark version, for another subscription: each owns its file,
    /// so that deleting one leaves the other its logo. `nil` without a file to copy.
    func copy(_ filename: String, to id: UUID) -> String? {
        let name = Self.filename(for: id)
        guard let from = url(filename), let to = url(name), (try? Data(contentsOf: from)).map({ write($0, to: to) }) == true else { return nil }
        if let dark = darkURL(besideLogo: filename), let toDark = darkURL(besideLogo: name), let data = try? Data(contentsOf: dark) {
            _ = write(data, to: toDark)
        }
        return name
    }

    func delete(_ filename: String) {
        for file in [url(filename), darkURL(besideLogo: filename)].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: file)
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
