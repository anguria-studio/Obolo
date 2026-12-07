import Foundation
import OboloCore

enum AppPathsError: Error, Equatable {
    case appGroupUnavailable(String)
}

/// File locations for Obolo.
///
/// The app composition root and the Shortcuts actions use this helper, so both read the
/// same document and icon directory from the registered App Group container, which is
/// where the store lives.
enum AppPaths {
    static let appGroupIdentifier = "group.studio.anguria.obolo"
    #if OBOLO_MAIL_PREVIEW
    static let directoryName = "Obolo Mail Preview"
    #elseif OBOLO_SYNC_VALIDATION && OBOLO_VALIDATION_5B
    // A zone of its own has a library, a token and backups of its own.
    static let directoryName = "Obolo Sync Validation 5b"
    #elseif OBOLO_SYNC_VALIDATION
    // The Mac validation build uses the registered App Group, with its own
    // library, sync token, backups and logos for the validation zone.
    static let directoryName = "Obolo Sync Validation"
    #else
    static let directoryName = "Obolo"
    #endif
    static let cloudSyncStateFileName = "cloud-sync.json"
    static let cloudSyncBackupsDirectoryName = "iCloud Backups"

    static func containerURL(fileManager: FileManager = .default) throws -> URL {
        #if OBOLO_MAIL_PREVIEW
        return fileManager.homeDirectoryForCurrentUser
        #else
        guard let url = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw AppPathsError.appGroupUnavailable(appGroupIdentifier)
        }
        return url
        #endif
    }

    static func supportDirectory(in containerURL: URL) -> URL {
        containerURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    static func storeURL(in containerURL: URL) -> URL {
        supportDirectory(in: containerURL)
            .appendingPathComponent(DocumentStore.fileName, isDirectory: false)
    }

    static func storeURL(fileManager: FileManager = .default) throws -> URL {
        storeURL(in: try containerURL(fileManager: fileManager))
    }

    static func deviceStateURL(in containerURL: URL) -> URL {
        supportDirectory(in: containerURL)
            .appendingPathComponent(DeviceStateStore.fileName, isDirectory: false)
    }

    static func deviceStateURL(fileManager: FileManager = .default) throws -> URL {
        deviceStateURL(in: try containerURL(fileManager: fileManager))
    }

    static func cloudSyncStateURL(in containerURL: URL) -> URL {
        supportDirectory(in: containerURL)
            .appendingPathComponent(cloudSyncStateFileName, isDirectory: false)
    }

    static func cloudSyncStateURL(fileManager: FileManager = .default) throws -> URL {
        cloudSyncStateURL(in: try containerURL(fileManager: fileManager))
    }

    static func cloudSyncBackupsDirectory(in containerURL: URL) -> URL {
        supportDirectory(in: containerURL)
            .appendingPathComponent(cloudSyncBackupsDirectoryName, isDirectory: true)
    }

    static func iconsDirectory(in containerURL: URL) -> URL {
        supportDirectory(in: containerURL)
            .appendingPathComponent("Icons", isDirectory: true)
    }

    static func iconsDirectory(fileManager: FileManager = .default) throws -> URL {
        iconsDirectory(in: try containerURL(fileManager: fileManager))
    }
}
