import Foundation
import OboloCore

private enum BackupError: LocalizedError {
    case unreadable
    case invalid
    case duplicateRecords

    var errorDescription: String? {
        switch self {
        case .unreadable: "Cannot read the backup file."
        case .invalid: "The file is not a decodable Obolo backup."
        case .duplicateRecords: "The backup contains duplicate synced record identities."
        }
    }
}

private enum RecordKind: String, CaseIterable {
    case subscription = "Subscriptions"
    case category = "Categories"
    case preferences = "Preferences"
    case manualRate = "Manual exchange rates"

    init(_ id: SyncRecordID) {
        switch id {
        case .subscription: self = .subscription
        case .category: self = .category
        case .preferences: self = .preferences
        case .manualRate: self = .manualRate
        }
    }
}

private func records(in path: String) throws -> [SyncRecordID: SyncRecord] {
    let data: Data
    do {
        data = try Data(contentsOf: URL(fileURLWithPath: path))
    } catch {
        throw BackupError.unreadable
    }

    let document: StoreDocument
    do {
        document = try DocumentStore.decode(data)
    } catch let error as StoreDocument.NewerVersion {
        throw error
    } catch {
        throw BackupError.invalid
    }

    // Back up always writes a subscriptions array and stable identities. The store
    // decoder fills missing IDs and creation timestamps with fresh values.
    guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let subscriptions = envelope["subscriptions"] as? [[String: Any]],
          subscriptions.allSatisfy({ $0["id"] is String && $0["createdAt"] is String }) else {
        throw BackupError.invalid
    }
    let categories = envelope["categories"] as? [[String: Any]] ?? []
    guard categories.allSatisfy({ $0["id"] is String }) else {
        throw BackupError.invalid
    }

    // Reject ambiguous identities before projecting. In particular, two manual rate
    // keys that normalize to the same currency would trap in SyncedDocument.init.
    let baseCurrency = Subscription.normalizedCurrency(document.settings.baseCurrency)
    let manualCurrencies = document.rates.rates.compactMap { currency, rate -> String? in
        let code = Subscription.normalizedCurrency(currency)
        return rate.source == .manual && code != baseCurrency ? code : nil
    }
    guard Set(manualCurrencies).count == manualCurrencies.count,
          Set(document.subscriptions.map(\.id)).count == document.subscriptions.count,
          Set(document.categories.map(\.id)).count == document.categories.count else {
        throw BackupError.duplicateRecords
    }
    return SyncedDocument(document: document).recordMap
}

private func compare(_ arguments: [String]) -> Int32 {
    guard arguments.count == 2 else {
        FileHandle.standardError.write(Data("Usage: obolo-compare-backups first-backup.json second-backup.json\n".utf8))
        return 2
    }

    var backups: [[SyncRecordID: SyncRecord]] = []
    for (index, path) in arguments.enumerated() {
        do {
            backups.append(try records(in: path))
        } catch {
            // Report the argument position without exposing file paths or decoder details.
            FileHandle.standardError.write(Data("Backup \(index + 1): \(error.localizedDescription)\n".utf8))
            return 2
        }
    }

    let first = backups[0]
    let second = backups[1]
    let differences = Set(first.keys).union(second.keys).filter { first[$0] != second[$0] }
    guard !differences.isEmpty else {
        print("Synced records match (\(first.count) records).")
        return 0
    }

    print("Synced records differ.")
    let byKind = Dictionary(grouping: differences, by: RecordKind.init)
    for kind in RecordKind.allCases {
        guard let ids = byKind[kind] else { continue }
        let firstOnly = ids.filter { second[$0] == nil }.count
        let secondOnly = ids.filter { first[$0] == nil }.count
        let changed = ids.count - firstOnly - secondOnly
        print("\(kind.rawValue): \(firstOnly) only in backup 1, \(secondOnly) only in backup 2, \(changed) changed.")
    }
    return 1
}

exit(compare(Array(CommandLine.arguments.dropFirst())))
