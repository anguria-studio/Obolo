import Foundation
import ImageIO

/// Stores received PNG logos in the validation app's own sandbox.
@MainActor
struct LogoStore: SyncedLogoStore {
    let directory: URL

    nonisolated static func filename(for subscriptionID: UUID) -> String {
        "\(subscriptionID.uuidString).png"
    }

    enum StoreError: LocalizedError {
        case invalidPNG

        var errorDescription: String? { "Obolo cannot read the synced logo." }
    }

    @discardableResult
    func storeArrived(imageData: Data, for subscriptionID: UUID) throws -> Bool {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, (24...256).contains(max(width, height)),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw StoreError.invalidPNG
        }
        let url = directory.appending(path: Self.filename(for: subscriptionID), directoryHint: .notDirectory)
        if (try? Data(contentsOf: url)) == imageData { return false }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try imageData.write(to: url, options: .atomic)
        return true
    }

    func containsArrivedImage(_ imageData: Data, for subscriptionID: UUID) throws -> Bool {
        let url = directory.appending(path: Self.filename(for: subscriptionID), directoryHint: .notDirectory)
        return (try? Data(contentsOf: url)) == imageData
    }

    func delete(filename: String) {
        try? FileManager.default.removeItem(
            at: directory.appending(path: filename, directoryHint: .notDirectory)
        )
    }
}
