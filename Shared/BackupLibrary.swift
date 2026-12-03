import Foundation
import OboloCore

/// A backup Obolo can offer to restore: where it is, when it was written, and how many
/// subscriptions it holds.
struct BackupEntry: Identifiable, Hashable {
    let url: URL
    let date: Date
    /// `nil` when the file could not be read as a document.
    let subscriptionCount: Int?
    /// Picked with the open panel rather than one Obolo keeps: it is named by its file.
    var isChosenFile = false

    var id: URL { url }

    /// "Today, 09:12", "Yesterday, 18:40", "22 Nov 2026".
    func when(now: Date, calendar: Calendar) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(time)"
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// The confirmation's question: "Restore the backup from yesterday at 18:40?", or
    /// "Restore “Obolo 2026-11-20.json”?" for a file picked by hand.
    func question(now: Date, calendar: Calendar) -> String {
        if isChosenFile { return "Restore “\(url.lastPathComponent)”?" }
        let phrase = when(now: now, calendar: calendar)
            .replacingOccurrences(of: "Today, ", with: "today at ")
            .replacingOccurrences(of: "Yesterday, ", with: "yesterday at ")
        return "Restore the backup from \(phrase)?"
    }

    var countText: String? {
        subscriptionCount.map { "\($0) subscription\($0 == 1 ? "" : "s")" }
    }
}

/// Local backups taken before iCloud changes or a restore.
enum BackupLibrary {
    private static let restoreBackupsDirectoryName = "Restore Backups"

    /// Newest first.
    static func entries(besideStoreAt storeURL: URL, iCloudOnly: Bool = false, fileManager: FileManager = .default) -> [BackupEntry] {
        let cloud = storeURL.deletingLastPathComponent()
            .appending(path: AppPaths.cloudSyncBackupsDirectoryName, directoryHint: .isDirectory)
        let directories = iCloudOnly ? [cloud] : [cloud, restoreDirectory(besideStoreAt: storeURL)]
        let files = directories.flatMap { directory in
            (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        }
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { entry(for: $0) }
            .sorted { $0.date > $1.date }
    }

    static func beforeRestore(besideStoreAt storeURL: URL, date: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let name = "Obolo before restore \(formatter.string(from: date)) \(UUID().uuidString.prefix(8)).json"
        return restoreDirectory(besideStoreAt: storeURL).appending(path: name, directoryHint: .notDirectory)
    }

    private static func restoreDirectory(besideStoreAt storeURL: URL) -> URL {
        storeURL.deletingLastPathComponent().appending(path: restoreBackupsDirectoryName, directoryHint: .isDirectory)
    }

    /// One file, read for its date and its count.
    static func entry(for url: URL, isChosenFile: Bool = false) -> BackupEntry {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let count = (try? Data(contentsOf: url))
            .flatMap { try? DocumentStore.makeDecoder().decode(StoreDocument.self, from: $0) }?
            .subscriptions.count
        return BackupEntry(url: url, date: date, subscriptionCount: count, isChosenFile: isChosenFile)
    }
}
