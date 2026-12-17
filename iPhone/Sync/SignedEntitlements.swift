import Foundation
import OboloCore

/// The entitlements an executable was signed with, read from its own signature. iOS has no
/// call for them, and the profile beside it lists what it may have, not what it has.
enum SignedEntitlements {
    /// A thin 64-bit Mach-O file's; `nil` without a signature, or with one that has none.
    static func read(_ data: Data) -> [String: Any]? {
        let data = Data(data)
        guard little(data, 0) == 0xFEED_FACF, let commands = little(data, 16), commands < 10_000 else { return nil }
        var offset = 32
        for _ in 0..<commands {
            guard let command = little(data, offset), let size = little(data, offset + 4), size >= 8 else { return nil }
            if command == 0x1D, let start = little(data, offset + 8) { return signature(data, at: Int(start)) }
            offset += Int(size)
        }
        return nil
    }

    /// The running app's.
    static func current() -> [String: Any]? {
        Bundle.main.executableURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.flatMap(read)
    }

    private static func signature(_ data: Data, at start: Int) -> [String: Any]? {
        guard big(data, start) == 0xFADE_0CC0, let count = big(data, start + 8), count < 1_000 else { return nil }
        for index in 0..<Int(count) {
            // The entitlements' slot.
            guard big(data, start + 12 + index * 8) == 5, let blob = big(data, start + 16 + index * 8) else { continue }
            let at = start + Int(blob)
            guard big(data, at) == 0xFADE_7171, let length = big(data, at + 4), length >= 8, at + Int(length) <= data.count else { return nil }
            let plist = data.subdata(in: (at + 8)..<(at + Int(length)))
            return try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        }
        return nil
    }

    private static func little(_ data: Data, _ offset: Int) -> UInt32? { big(data, offset)?.byteSwapped }

    private static func big(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data[offset..<(offset + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Only a matching signature and zone may start sync. Development never uses the Mac zone.
struct CloudEnvironment: Equatable, Sendable {
    let name: String
    let zone: String

    /// The running app's.
    static let current = CloudEnvironment(entitlements: SignedEntitlements.current())

    init?(entitlements: [String: Any]?, zone: String = CloudKitRecordCodec.zoneName) {
        let containers = entitlements?["com.apple.developer.icloud-container-identifiers"] as? [String]
        let services = entitlements?["com.apple.developer.icloud-services"] as? [String]
        guard let name = entitlements?["com.apple.developer.icloud-container-environment"] as? String,
              containers?.contains(CloudKitSyncService.containerIdentifier) == true, services?.contains("CloudKit") == true,
              (name == "Development" && zone == "OboloPhoneDev") || (name == "Production" && zone == "OboloData")
        else { return nil }
        self.name = name
        self.zone = zone
    }

    /// Of this environment and this zone: another build can't go on from it.
    var stateFileName: String { "cloud-sync-\(name)-\(zone).json" }

    /// An existing Debug opt-in must never start a production sync on upgrade.
    var deviceFileName: String { name == "Development" ? DeviceStateStore.fileName : "device-Production.json" }
}
