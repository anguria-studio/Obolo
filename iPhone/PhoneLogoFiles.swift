import Foundation
import OboloCore

/// The logo files beside the library, under the Mac's names: `<uuid>.png`, and
/// `<uuid>-dark.png` for a site's own dark icon.
struct PhoneLogoFiles: Sendable {
    let directory: URL

    static let standard = PhoneLogoFiles(
        directory: URL.applicationSupportDirectory
            .appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
            .appending(path: "Icons", directoryHint: .isDirectory)
    )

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
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        (try? data.write(to: url, options: .atomic)) != nil
    }
}
