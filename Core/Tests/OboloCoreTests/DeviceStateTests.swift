import Foundation
import OboloCore
import Testing

@Suite("Device-local state")
struct DeviceStateTests {
    @Test("EventKit identifiers stay keyed to their subscription")
    func eventIdentifiers() {
        let first = UUID()
        let second = UUID()
        var state = DeviceState.initial()

        state.setCalendarEventIdentifier("event-1", for: first)
        state.setCalendarEventIdentifier("event-2", for: second)
        state.setCalendarEventIdentifier(nil, for: first)

        #expect(state.calendarEventIdentifier(for: first) == nil)
        #expect(state.calendarEventIdentifier(for: second) == "event-2")
        #expect(state.allCalendarEventIdentifiers == ["event-2"])
    }

    @Test("The device store round-trips and a missing file starts empty")
    func storeRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "OboloDeviceStateTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = DeviceStateStore(url: directory.appending(path: DeviceStateStore.fileName))
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(try await store.load() == .initial())

        let subscriptionID = UUID()
        var state = DeviceState(
            lastCalendarSyncAt: Date(timeIntervalSince1970: 1_700_000_000),
            cloudSyncEnabled: true
        )
        state.setCalendarEventSeries([
            DeviceState.originalCalendarEventKey: "event-1",
            "2026-03-21": "event-2"
        ], for: subscriptionID)
        try await store.save(state)

        #expect(try await store.load() == state)
        #expect(Set(state.allCalendarEventIdentifiers) == ["event-1", "event-2"])
        #expect(state.subscriptionsWithCalendarEvents == [subscriptionID])
    }

    @Test("A v2 settings rewrite retains all period identifiers, even outside the sweep window")
    func downgradeAndUpgrade() throws {
        struct OlderSettings: Codable {
            var version: Int
            var calendarEventIdentifiers: [String: String]
            var cloudSyncEnabled: Bool
            var fetchLogos: Bool?
        }
        let id = UUID()
        var state = DeviceState(version: 2, cloudSyncEnabled: true, fetchLogos: false)
        let periods = ["original": "a", "2011-01-01": "b", "2012-10-15": "c"]
        state.setCalendarEventSeries(periods, for: id)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var older = try decoder.decode(OlderSettings.self, from: encoder.encode(state))
        #expect(older.version == 3)
        #expect(older.calendarEventIdentifiers[id.uuidString] == "a")
        older.fetchLogos = true
        let restored = try decoder.decode(DeviceState.self, from: encoder.encode(older))
        #expect(restored.calendarEventSeries(for: id) == periods)
        #expect(restored.fetchLogos == true)
        #expect(restored.cloudSyncEnabled)
    }

    @Test("Early nested series migrate and an unknown newer format is refused")
    func nestedSeries() throws {
        let id = UUID()
        let json = """
        {"version":2,"additionalCalendarEventIdentifiers":{"\(id.uuidString)":{"2011-03-01":"older"}}}
        """
        let state = try JSONDecoder().decode(DeviceState.self, from: Data(json.utf8))
        #expect(state.calendarEventSeries(for: id) == ["2011-03-01": "older"])
        #expect(state.subscriptionsWithCalendarEvents == [id])
        #expect(try JSONDecoder().decode(DeviceState.self, from: JSONEncoder().encode(state)) == state)
        let future = Data("{\"version\":\(DeviceState.currentVersion + 1)}".utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(DeviceState.self, from: future) }
    }

    @Test("An old device file keeps cloud sync off")
    func oldDeviceStateKeepsCloudSyncOff() throws {
        let subscriptionID = UUID()
        let data = Data("""
        {
          "version": 1,
          "calendarEventIdentifiers": { "\(subscriptionID.uuidString)": "event-1" }
        }
        """.utf8)

        let state = try JSONDecoder().decode(DeviceState.self, from: data)

        #expect(state.calendarEventSeries(for: subscriptionID) == [DeviceState.originalCalendarEventKey: "event-1"])
        #expect(!state.cloudSyncEnabled)
        // Nobody has chosen Fetch logos yet: the edition's default applies.
        #expect(state.fetchLogos == nil)
    }

    @Test("Fetch logos round-trips, and an unset choice writes no key")
    func fetchLogosRoundTrip() throws {
        for choice in [true, false] {
            let data = try JSONEncoder().encode(DeviceState(fetchLogos: choice))
            #expect(try JSONDecoder().decode(DeviceState.self, from: data).fetchLogos == choice)
        }
        let unset = try JSONEncoder().encode(DeviceState.initial())
        #expect(!String(decoding: unset, as: UTF8.self).contains("fetchLogos"))
    }
}
