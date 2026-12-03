#if OBOLO_SYNC_VALIDATION && os(macOS)
import Foundation

/// Keeps the Mac's test build away from a library that is someone's own.
///
/// It is the app itself under another compile flag: the same bundle identifier, the same App
/// Group. So before anything is opened, it looks at what the group's folder holds, and goes
/// no further if there is a library that a test build of this zone did not make.
enum SyncTestGuard {
    /// In the test library's folder, written before the library is.
    static let markName = "obolo-sync-test"

    static let refusal = "This is a sync test build, and this macOS account already has an Obolo library. Nothing was opened or changed. Open it only in the test account."

    /// Why this build may not open here, or `nil`. `support` is the group's
    /// `Library/Application Support`; `ownName` the folder this build uses in it.
    ///
    /// A folder that cannot be read may hold a library: that is a refusal too.
    static func reason(support: URL, ownName: String, fileManager: FileManager = .default) -> String? {
        guard fileManager.fileExists(atPath: support.path(percentEncoded: false)) else { return nil }
        guard let folders = try? fileManager.contentsOfDirectory(at: support, includingPropertiesForKeys: nil) else { return refusal }
        for folder in folders {
            let isOwn = folder.lastPathComponent == ownName
            if isOwn, fileManager.fileExists(atPath: folder.appending(path: markName).path(percentEncoded: false)) { continue }
            guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else {
                // A plain file is no library.
                var isFolder: ObjCBool = false
                _ = fileManager.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isFolder)
                if isFolder.boolValue { return refusal }
                continue
            }
            // Its own folder without the mark was made by something else, whatever is in it.
            if isOwn ? names.contains(where: { !$0.hasPrefix(".") }) : names.contains(where: isLibrary) { return refusal }
        }
        return nil
    }

    private static func isLibrary(_ name: String) -> Bool {
        ["obolo.json", "device.json", "cloud-sync.json", "Icons", "iCloud Backups"].contains(name)
            || name.hasPrefix("obolo.json.") || name.hasPrefix("cloud-sync")
    }

    /// Makes the test library's folder this build's own.
    static func mark(support: URL, ownName: String) throws {
        let folder = support.appending(path: ownName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mark = folder.appending(path: markName)
        guard !FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)) else { return }
        try Data("Made by an Obolo sync test build.\n".utf8).write(to: mark, options: .withoutOverwriting)
    }
}
#endif
