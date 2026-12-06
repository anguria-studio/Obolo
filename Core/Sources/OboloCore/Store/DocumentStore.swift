import Foundation

/// Reading and writing the one file this app owns.
///
/// An `actor` because the app saves on a 250 ms debounce, on `willTerminate`, and from
/// the import coordinator — three call sites that must not interleave a half-written
/// file. Every write is atomic (`Data.write(options: .atomic)` stages a temporary file
/// and renames it), so a crash mid-save leaves the previous document intact rather than
/// a truncated one.
///
/// JSON, pretty-printed with sorted keys and ISO-8601 dates: the store is a file the
/// user can open, read, diff and put in a backup, which is worth more than the bytes a
/// binary format would save.
public actor DocumentStore {

    /// Exposed outside the actor so the Data pane can print the path without awaiting.
    public nonisolated let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static let directoryName = "Obolo"
    public static let fileName = "obolo.json"

    // MARK: - Load and save

    /// A missing file is a new user: `StoreDocument.initial()`, not an error.
    ///
    /// A *corrupt* file is a different matter and does throw — silently replacing
    /// someone's subscription list with an empty one because a byte flipped would be the
    /// worst failure this app could have. The Data pane's Restore is the recovery path.
    public func load() throws -> StoreDocument {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return StoreDocument.initial()
        }
        return try DocumentStore.decode(try Data(contentsOf: url))
    }

    public func save(_ document: StoreDocument, cloudConflictChoice: CloudConflictChoiceReceipt? = nil) throws {
        try DocumentStore.write(
            document, to: url, cloudConflictChoice: cloudConflictChoice, preservingCloudConflictChoice: true
        )
    }

    /// Proof and merge effects from the same atomic write that saved the chosen version.
    public func loadCloudConflictChoice(
        _ id: UUID
    ) throws -> (document: StoreDocument, receipt: CloudConflictChoiceReceipt)? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        let data = try Data(contentsOf: url)
        let metadata = try Self.makeDecoder().decode(Metadata.self, from: data)
        guard let receipt = metadata.cloudConflictChoice, receipt.id == id else { return nil }
        return (try Self.decode(data), receipt)
    }

    /// Once the sync journal commits, its receipt is no longer needed.
    public func removeCloudConflictChoice(_ id: UUID? = nil) throws {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        let data = try Data(contentsOf: url)
        let metadata = try Self.makeDecoder().decode(Metadata.self, from: data)
        guard let receipt = metadata.cloudConflictChoice, id == nil || receipt.id == id else { return }
        try Self.encode(Self.decode(data)).write(to: url, options: .atomic)
    }

    /// Copies the current document to `url` — used by "Back up", which writes wherever
    /// the save panel points, outside the container.
    public func backup(to destination: URL) throws {
        try DocumentStore.write(try load(), to: destination, replacingUnreadableFile: true)
    }

    /// Validates a backup before replacing the live document. If requested, saves a
    /// recovery copy of the previous document in the same actor operation. An unreadable
    /// previous file is copied byte for byte.
    @discardableResult
    public func restore(from source: URL, backingUpTo destination: URL? = nil) throws -> StoreDocument {
        try restore(Data(contentsOf: source), backingUpTo: destination)
    }

    @discardableResult
    public func restore(_ data: Data, backingUpTo destination: URL? = nil) throws -> StoreDocument {
        let document = try Self.decodeBackup(data)
        try Self.write(document, to: url, replacingUnreadableFile: true, backingUpTo: destination)
        return document
    }

    // MARK: - Coding

    /// Timestamps use ISO 8601. BillingDay encodes its own Gregorian calendar date.
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// A date as this store keeps it. The ISO-8601 format above has no fraction of a
    /// second, so a write drops it, rounding down. Sync compares records at this
    /// precision (`SyncedDocument(document:)`, `SyncMerge`): a value read back from the
    /// file after a relaunch is then the value that was sent, not a new edit.
    public static func storedDate(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
    }

    public static func encode(_ document: StoreDocument) throws -> Data {
        try makeEncoder().encode(document)
    }

    public static func decode(_ data: Data) throws -> StoreDocument {
        try makeDecoder().decode(StoreDocument.self, from: data)
    }

    /// A file offered as a backup. Decoding alone fills in whatever is missing, so any JSON
    /// object would pass and an unrelated file would restore as an empty library. One is a
    /// backup when it is an object with a list of subscriptions and at least one other part
    /// every Obolo library has always written.
    public static func decodeBackup(_ data: Data) throws -> StoreDocument {
        let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        // A newer Obolo's library says so, whatever its shape.
        if let version = fields?["version"] as? Int, version > StoreDocument.currentVersion { return try decode(data) }
        guard let fields,
              fields["subscriptions"] is [Any],
              fields["version"] is NSNumber || fields["settings"] is [String: Any]
                || fields["categories"] is [Any] || fields["rates"] is [String: Any]
        else { throw NotABackup() }
        return try decode(data)
    }

    /// The file is not an Obolo library.
    public struct NotABackup: LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? { "This file isn't an Obolo backup." }
    }

    private struct Metadata: Codable {
        var cloudConflictChoice: CloudConflictChoiceReceipt?
    }

    private struct LiveFile: Encodable {
        let document: StoreDocument
        let metadata: Metadata

        func encode(to encoder: any Encoder) throws {
            try document.encode(to: encoder)
            try metadata.encode(to: encoder)
        }
    }

    private static func write(
        _ document: StoreDocument, to url: URL, replacingUnreadableFile: Bool = false, backingUpTo destination: URL? = nil,
        cloudConflictChoice: CloudConflictChoiceReceipt? = nil, preservingCloudConflictChoice: Bool = false
    ) throws {
        var receipt = cloudConflictChoice
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            // The destination may have been replaced since launch, including by another app version.
            let existing = try Data(contentsOf: url, options: .mappedIfSafe)
            do {
                _ = try makeDecoder().decode(StoreDocument.Header.self, from: existing)
            } catch is DecodingError where replacingUnreadableFile {
                // An explicit backup or restore may replace a damaged file.
            }
            if (preservingCloudConflictChoice && receipt == nil) || destination != nil {
                let metadata = try? makeDecoder().decode(Metadata.self, from: existing)
                if preservingCloudConflictChoice { receipt = receipt ?? metadata?.cloudConflictChoice }
                if let destination {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    // Retain unreadable files byte for byte. A readable safety copy omits live sync metadata.
                    let backup = if metadata?.cloudConflictChoice != nil, let previous = try? decode(existing) {
                        try encode(previous)
                    } else {
                        existing
                    }
                    try backup.write(to: destination, options: .atomic)
                }
            }
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(LiveFile(document: document, metadata: Metadata(cloudConflictChoice: receipt)))
        try data.write(to: url, options: .atomic)
    }
}

/// Device-local effects that a conflict choice saved with the library.
public struct CloudConflictChoiceReceipt: Codable, Equatable, Sendable {
    public let id: UUID
    public let chosenRecord: SyncRecord?
    public let conflicts: [SyncConflict]
    public let changesForRemoteStore: SyncChangeSet

    public init(id: UUID, recordID: SyncRecordID, merge: SyncMergeResult) {
        self.id = id
        chosenRecord = merge.document.recordMap[recordID]
        conflicts = merge.conflicts
        changesForRemoteStore = merge.changesForRemoteStore
    }
}
