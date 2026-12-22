import CloudKit
import CryptoKit
import Foundation
import OboloCore

enum CloudKitRecordCodec {
    struct DecodedRecord: Sendable {
        let record: SyncRecord
        let iconData: Data?
    }

    enum CodecError: LocalizedError {
        case invalidRecordName
        case recordTypeMismatch
        case missingPayload
        case recordIdentityMismatch
        case invalidSystemFields
        case newerSchema

        var errorDescription: String? {
            if case .newerSchema = self { return CloudSyncStateFile.unreadMessage }
            return "Obolo cannot read a record from iCloud."
        }
    }

    #if OBOLO_SYNC_VALIDATION && OBOLO_VALIDATION_5B
    static let zoneName = "OboloValidation5b"
    #elseif OBOLO_SYNC_VALIDATION
    static let zoneName = "OboloValidation38"
    #elseif OBOLO_PHONE_DEV
    static let zoneName = "OboloPhoneDev"
    #else
    static let zoneName = "OboloData"
    #endif
    static let payloadKey = "payload"
    static let iconAssetKey = "iconAsset"
    static let maximumIconBytes = 8 * 1_024 * 1_024
    static let zoneID = CKRecordZone.ID(zoneName: zoneName)

    static func recordID(for id: SyncRecordID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.sortKey, zoneID: zoneID)
    }

    static func syncRecordID(for recordID: CKRecord.ID) -> SyncRecordID? {
        guard recordID.zoneID == zoneID else { return nil }
        let name = recordID.recordName
        if name == "preferences" { return .preferences }
        if name.hasPrefix("subscription:"),
           let id = UUID(uuidString: String(name.dropFirst("subscription:".count))) {
            return .subscription(id)
        }
        if name.hasPrefix("category:"),
           let id = UUID(uuidString: String(name.dropFirst("category:".count))) {
            return .category(id)
        }
        if name.hasPrefix("manual-rate:") {
            let currency = Subscription.normalizedCurrency(
                String(name.dropFirst("manual-rate:".count))
            )
            guard currency.count == 3, currency.allSatisfy({ $0.isLetter }) else { return nil }
            return .manualRate(currency)
        }
        return nil
    }

    // Older builds discard future entries inside priceChanges and upload the
    // shortened row. An unfamiliar payload makes them retain the server record
    // and exclude its ID from uploads, even if preferences arrive on a later page.
    private struct PlannedSubscription: Codable {
        let subscriptionV3: SyncedSubscription
    }

    // 1.0.1 ignores the quote currency in a plain manualRate. If the record
    // arrives before preferences, it can price it in the wrong currency or
    // delete a pin for its still-current base. Make that decoder skip the pin.
    private struct QuotedRate: Codable {
        let currency: String
        let rate: SyncedManualRate
    }

    static func makeRecord(
        for value: SyncRecord,
        systemFields: Data?,
        iconsDirectory: URL,
        now: Date = Date()
    ) throws -> CKRecord {
        let id = recordID(for: value.id)
        let cloudRecord: CKRecord
        if let systemFields {
            let decoded = try record(fromSystemFields: systemFields)
            guard decoded.recordID == id else { throw CodecError.invalidSystemFields }
            cloudRecord = decoded
        } else {
            cloudRecord = CKRecord(recordType: recordType(for: value.id), recordID: id)
        }
        guard cloudRecord.recordType == recordType(for: value.id) else {
            throw CodecError.recordTypeMismatch
        }

        let encoder = CloudSyncCoding.makeEncoder()
        if case .subscription(let subscription) = value,
           let last = subscription.priceChanges.map(\.effectiveFrom).max(),
           last > BillingDay.latestWorldwide(at: now) {
            cloudRecord[payloadKey] = try encoder.encode(PlannedSubscription(subscriptionV3: subscription))
        } else if case .manualRate(let currency, let rate) = value, rate.base != nil {
            cloudRecord[payloadKey] = try encoder.encode(QuotedRate(currency: currency, rate: rate))
        } else {
            cloudRecord[payloadKey] = try encoder.encode(value)
        }
        cloudRecord[iconAssetKey] = nil
        if case .subscription(let subscription) = value,
           let url = iconAssetURL(for: subscription, in: iconsDirectory) {
            cloudRecord[iconAssetKey] = CKAsset(fileURL: url)
        }
        return cloudRecord
    }

    static func decode(_ record: CKRecord) throws -> DecodedRecord {
        guard let id = syncRecordID(for: record.recordID) else {
            throw CodecError.invalidRecordName
        }
        guard record.recordType == recordType(for: id) else {
            throw CodecError.recordTypeMismatch
        }
        guard let data = record[payloadKey] as? Data else {
            throw CodecError.missingPayload
        }
        if id == .preferences, hasNewerSchema(record, payload: data) { throw CodecError.newerSchema }
        let decoder = CloudSyncCoding.makeDecoder()
        let value: SyncRecord
        do {
            value = try decoder.decode(SyncRecord.self, from: data)
        } catch {
            // The billing-date prototype wrapped only subscription records this way.
            struct LegacyPayload: Decodable { let subscriptionV2: SyncedSubscription }
            switch id {
            case .manualRate:
                let pin = try decoder.decode(QuotedRate.self, from: data)
                guard pin.rate.base != nil else { throw error }
                value = .manualRate(currency: pin.currency, rate: pin.rate)
            case .subscription:
                if let plan = try? decoder.decode(PlannedSubscription.self, from: data) {
                    value = .subscription(plan.subscriptionV3)
                } else if let legacy = try? decoder.decode(LegacyPayload.self, from: data) {
                    value = .subscription(legacy.subscriptionV2)
                } else {
                    throw error
                }
            default:
                throw error
            }
        }
        guard value.id == id else { throw CodecError.recordIdentityMismatch }

        var iconData: Data?
        if case .subscription(let subscription) = value, safeImageFilename(for: subscription) != nil {
            iconData = Self.iconData(of: record)
        }
        return DecodedRecord(record: value, iconData: iconData)
    }

    /// Reads the existing preferences schema marker without decoding the rest of the payload.
    static func hasNewerSchema(_ record: CKRecord, payload: Data?) -> Bool {
        struct VersionProbe: Decodable {
            struct Preferences: Decodable {
                struct Value: Decodable { let schemaVersion: Int }
                let _0: Value
            }
            let preferences: Preferences
        }
        guard record.recordType == recordType(for: .preferences), let payload,
              let version = try? CloudSyncCoding.makeDecoder().decode(VersionProbe.self, from: payload) else {
            return false
        }
        return version.preferences._0.schemaVersion > SyncedDocument.currentSchemaVersion
    }

    /// The record's logo file. One that cannot be read is no reason to lose the record.
    static func iconData(of record: CKRecord) -> Data? {
        guard let asset = record[iconAssetKey] as? CKAsset, let fileURL = asset.fileURL, isSafeAssetFile(fileURL),
              let data = try? Data(contentsOf: fileURL), data.starts(with: pngSignature) else { return nil }
        return data
    }

    static func systemFields(for record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func containedIconURL(filename: String, in directory: URL) -> URL? {
        guard Icon.isValidImageFilename(filename) else { return nil }
        let candidate = directory
            .appending(path: filename, directoryHint: .notDirectory)
            .standardizedFileURL
        var folder = directory.standardizedFileURL.path(percentEncoded: false)
        if !folder.hasSuffix("/") { folder += "/" }
        guard candidate.path(percentEncoded: false).hasPrefix(folder) else { return nil }
        return candidate
    }

    static func iconAssetURL(
        for subscription: SyncedSubscription,
        in directory: URL
    ) -> URL? {
        guard let filename = safeImageFilename(for: subscription),
              let url = containedIconURL(filename: filename, in: directory),
              isSafeAssetFile(url) else { return nil }
        return url
    }

    static func iconFingerprint(
        for subscription: SyncedSubscription,
        in directory: URL
    ) -> String? {
        guard subscription.icon.imageFilename != nil else { return nil }
        guard let filename = safeImageFilename(for: subscription) else { return "missing" }
        return iconFingerprint(filename: filename, in: directory)
    }

    static func iconFingerprint(filename: String, in directory: URL) -> String {
        guard let url = containedIconURL(filename: filename, in: directory),
              isSafeAssetFile(url),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return "missing"
        }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private static let pngSignature = Data([137, 80, 78, 71, 13, 10, 26, 10])

    private static func isSafeAssetFile(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path(percentEncoded: false)
        ),
        attributes[.type] as? FileAttributeType == .typeRegular,
        let size = attributes[.size] as? NSNumber else { return false }
        return size.intValue <= maximumIconBytes
    }

    private static func safeImageFilename(for subscription: SyncedSubscription) -> String? {
        guard let filename = subscription.icon.imageFilename,
              Icon.isValidImageFilename(filename),
              let fileID = UUID(uuidString: String(filename.dropLast(4))),
              fileID == subscription.id else { return nil }
        return filename
    }

    private static func recordType(for id: SyncRecordID) -> CKRecord.RecordType {
        switch id {
        case .subscription: "OBSubscription"
        case .category: "OBCategory"
        case .preferences: "OBPreferences"
        case .manualRate: "OBManualRate"
        }
    }

    static func record(fromSystemFields data: Data) throws -> CKRecord {
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        guard let record = CKRecord(coder: unarchiver) else {
            throw CodecError.invalidSystemFields
        }
        return record
    }
}
