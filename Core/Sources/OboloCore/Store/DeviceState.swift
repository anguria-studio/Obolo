import Foundation

/// State that belongs to one Mac and must never enter CloudKit records.
///
/// The main document remains portable. This value contains references to local
/// system objects, such as EventKit events, that have no meaning on another Mac.
public struct DeviceState: Codable, Hashable, Sendable {
    public var version: Int
    private var calendarEventIdentifiers: [String: String]
    // Index additional periods by subscription in memory. See encode(to:) for the disk format.
    private var additionalCalendarEventIdentifiers: [String: [String: String]] = [:]
    public var lastCalendarSyncAt: Date?
    /// Whether this Mac may connect the portable document to the private iCloud
    /// database. The value is local because each Mac must opt in separately.
    public var cloudSyncEnabled: Bool
    /// Whether this Mac may ask websites for subscription logos ("Fetch logos"), or
    /// `nil` while nobody has chosen.
    ///
    /// Local because it is consent for network requests from this Mac: it never enters
    /// iCloud, and a backup restored from another Mac cannot turn it on. `nil` reads as
    /// the edition's own default, which the app decides (off in the Mac App Store
    /// edition, on in the direct download); a file written before this setting existed
    /// reads as `nil` too.
    public var fetchLogos: Bool?

    public init(
        version: Int = DeviceState.currentVersion,
        calendarEventIdentifiers: [String: String] = [:],
        lastCalendarSyncAt: Date? = nil,
        cloudSyncEnabled: Bool = false,
        fetchLogos: Bool? = nil
    ) {
        self.version = version
        self.calendarEventIdentifiers = calendarEventIdentifiers
        self.lastCalendarSyncAt = lastCalendarSyncAt
        self.cloudSyncEnabled = cloudSyncEnabled
        self.fetchLogos = fetchLogos
    }

    public static let currentVersion = 3

    public static func initial() -> DeviceState {
        DeviceState()
    }

    public func calendarEventIdentifier(for subscriptionID: UUID) -> String? {
        calendarEventIdentifiers[subscriptionID.uuidString]
    }

    public static let originalCalendarEventKey = "original"

    public func calendarEventSeries(for subscriptionID: UUID) -> [String: String] {
        var series = additionalCalendarEventIdentifiers[subscriptionID.uuidString] ?? [:]
        series[Self.originalCalendarEventKey] = calendarEventIdentifier(for: subscriptionID)
        return series
    }

    public var allCalendarEventIdentifiers: [String] {
        Array(calendarEventIdentifiers.values) + additionalCalendarEventIdentifiers.values.flatMap(\.values)
    }

    public var subscriptionsWithCalendarEvents: Set<UUID> {
        Set(calendarEventIdentifiers.keys.compactMap(UUID.init(uuidString:)))
            .union(additionalCalendarEventIdentifiers.keys.compactMap(UUID.init(uuidString:)))
    }

    public mutating func setCalendarEventIdentifier(_ identifier: String?, for subscriptionID: UUID) {
        let key = subscriptionID.uuidString
        if let identifier {
            calendarEventIdentifiers[key] = identifier
        } else {
            calendarEventIdentifiers.removeValue(forKey: key)
        }
    }

    public mutating func setCalendarEventSeries(_ series: [String: String], for subscriptionID: UUID) {
        var additional = series
        setCalendarEventIdentifier(additional.removeValue(forKey: Self.originalCalendarEventKey), for: subscriptionID)
        if !additional.isEmpty { version = Self.currentVersion }
        additionalCalendarEventIdentifiers[subscriptionID.uuidString] = additional.isEmpty ? nil : additional
    }

    public mutating func removeAllCalendarEventIdentifiers() {
        calendarEventIdentifiers.removeAll()
        additionalCalendarEventIdentifiers.removeAll()
    }

    private enum CodingKeys: String, CodingKey {
        case version, calendarEventIdentifiers, additionalCalendarEventIdentifiers
        case lastCalendarSyncAt, cloudSyncEnabled, fetchLogos
    }

    // The v2 reader ignores the version and drops unfamiliar fields on save.
    // It preserves every entry of the flat dictionary, including UUID:period
    // keys. The bare UUID still identifies the original series.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var identifiers = calendarEventIdentifiers
        for (id, periods) in additionalCalendarEventIdentifiers {
            for (period, identifier) in periods {
                identifiers["\(id):\(period)"] = identifier
            }
        }
        try container.encode(version, forKey: .version)
        try container.encode(identifiers, forKey: .calendarEventIdentifiers)
        try container.encodeIfPresent(lastCalendarSyncAt, forKey: .lastCalendarSyncAt)
        try container.encode(cloudSyncEnabled, forKey: .cloudSyncEnabled)
        try container.encodeIfPresent(fetchLogos, forKey: .fetchLogos)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? DeviceState.currentVersion
        guard version <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container, debugDescription: "A newer Obolo wrote the settings for this Mac."
            )
        }
        let identifiers = try container.decodeIfPresent(
            [String: String].self,
            forKey: .calendarEventIdentifiers
        ) ?? [:]
        // Also accept the nested dictionary written by early multi-series builds.
        additionalCalendarEventIdentifiers = try container.decodeIfPresent(
            [String: [String: String]].self,
            forKey: .additionalCalendarEventIdentifiers
        ) ?? [:]
        calendarEventIdentifiers = [:]
        for (key, identifier) in identifiers {
            if let separator = key.firstIndex(of: ":"), let id = UUID(uuidString: String(key[..<separator])) {
                let period = String(key[key.index(after: separator)...])
                additionalCalendarEventIdentifiers[id.uuidString, default: [:]][period] = identifier
            } else {
                calendarEventIdentifiers[key] = identifier
            }
        }
        if !additionalCalendarEventIdentifiers.isEmpty { version = Self.currentVersion }
        lastCalendarSyncAt = try container.decodeIfPresent(Date.self, forKey: .lastCalendarSyncAt)
        cloudSyncEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .cloudSyncEnabled
        ) ?? false
        fetchLogos = try container.decodeIfPresent(Bool.self, forKey: .fetchLogos)
    }
}
