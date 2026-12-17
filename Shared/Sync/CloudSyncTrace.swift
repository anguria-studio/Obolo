import CloudKit
import Foundation

/// What the sync engine does, line by line, in test builds only.
///
/// Event kinds, zones, counts and error codes. A record is its kind and the first four
/// characters of its id: no names, no amounts, no account. The file stays on the device until
/// its owner exports it.
final class CloudSyncTrace: @unchecked Sendable {
    #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
    static let shared = CloudSyncTrace()
    static let fileName = "sync-trace.txt"
    /// Past it, the older half goes.
    static let limit = 512 * 1_024

    private let lock = NSLock()
    private var file: URL?

    var url: URL? { lock.withLock { file } }

    /// Beside the sync state.
    func use(_ url: URL) { lock.withLock { file = url } }

    func log(_ line: String, at date: Date = Date()) {
        lock.withLock {
            guard let file else { return }
            let text = "\(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))) \(line)\n"
            var data = (try? Data(contentsOf: file)) ?? Data()
            data.append(Data(text.utf8))
            if data.count > Self.limit {
                let half = data.suffix(Self.limit / 2)
                data = Data(half[(half.firstIndex(of: 0x0A).map { $0 + 1 } ?? half.startIndex)...])
            }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// A copy in a folder of its own, to hand over.
    func copyForExport() throws -> URL {
        try lock.withLock {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appending(path: "Obolo \(Self.fileName)", directoryHint: .notDirectory)
            let data = file.flatMap { try? Data(contentsOf: $0) } ?? Data("Nothing yet.\n".utf8)
            try data.write(to: copy, options: .atomic)
            return copy
        }
    }

    #endif

    // MARK: Words

    /// "subscription:1a2b". A rate's id is its currency, and is left out.
    static func id(_ name: String) -> String {
        let parts = name.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return name == "preferences" ? name : "other" }
        return switch parts[0] {
        case "subscription", "category": "\(parts[0]):\(parts[1].prefix(4))"
        case "manual-rate": "manual-rate"
        default: "other"
        }
    }

    static func ids(_ names: [String]) -> String {
        let shown = names.prefix(20).map(id).joined(separator: ",")
        return names.count > 20 ? "\(names.count)[\(shown),…]" : "\(names.count)[\(shown)]"
    }

    static func zone(_ zoneID: CKRecordZone.ID) -> String {
        zoneID == CloudKitRecordCodec.zoneID ? zoneID.zoneName : "other-zone"
    }

    /// A code, and never an error's own words: they can name a record or an account.
    static func error(_ error: (any Error)?) -> String {
        guard let error else { return "none" }
        if let cloud = error as? CKError { return "CK\(cloud.code.rawValue)" }
        let plain = error as NSError
        return "\(plain.domain.prefix(40))#\(plain.code)"
    }

    static func scope(_ scope: CKSyncEngine.FetchChangesOptions.Scope) -> String {
        switch scope {
        case .all: "all"
        case .allExcluding(let zones): "all-but-\(zones.count)"
        case .zoneIDs(let zones): "zones\(zones.map(zone))"
        @unknown default: "unknown"
        }
    }
}
