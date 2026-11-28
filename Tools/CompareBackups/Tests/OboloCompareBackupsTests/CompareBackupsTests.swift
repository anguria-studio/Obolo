#if os(macOS)
import Foundation
import OboloCore
import Testing

@Suite("Backup comparison command")
struct CompareBackupsTests {
    private final class BundleMarker {}

    @Test("Compares portable records and rejects unrecognized or unreadable backups")
    func comparesBackups() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("obolo-compare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("empty backup.json")
        let second = directory.appendingPathComponent("second backup.json")
        let empty = StoreDocument.initial()
        let original = try DocumentStore.encode(empty)
        try original.write(to: first)

        var equivalent = empty
        equivalent.categories.reverse()
        equivalent.settings.hasCompletedFirstRun = true
        equivalent.rates.applyAutomatic(["USD": 2], asOf: Date(timeIntervalSince1970: 0))
        try DocumentStore.encode(equivalent).write(to: second)
        let match = try run(first, second)
        #expect(match.status == 0)
        #expect(match.output.contains("Synced records match"))

        try Data(#"{"subscriptions":[]}"#.utf8).write(to: second)
        #expect(try run(first, second).status == 0)

        equivalent.categories[0].name = "Private fixture name"
        equivalent.rates.setRate(9876, for: "USD", updatedAt: Date(timeIntervalSince1970: 0))
        let edited = try DocumentStore.encode(equivalent)
        try edited.write(to: second)
        let difference = try run(first, second)
        #expect(difference.status == 1)
        #expect(difference.output.contains("Categories: 0 only in backup 1, 0 only in backup 2, 1 changed."))
        #expect(difference.output.contains("Manual exchange rates: 0 only in backup 1, 1 only in backup 2, 0 changed."))
        #expect(!difference.output.contains("Private fixture name"))
        #expect(!difference.output.contains("9876"))
        #expect(try Data(contentsOf: first) == original)
        #expect(try Data(contentsOf: second) == edited)

        for invalid in ["{}", #"{"unrelated":[]}"#, #"{"subscriptions":null}"#, "{broken"] {
            try Data(invalid.utf8).write(to: second)
            let rejection = try run(first, second)
            #expect(rejection.status == 2)
            #expect(rejection.output.contains("not a decodable Obolo backup"))
        }

        let rowID = UUID().uuidString
        for incomplete in [
            #"{"subscriptions":[{}]}"#,
            #"{"subscriptions":[{"id":"\#(rowID)"}]}"#,
            #"{"subscriptions":[{"createdAt":"2025-01-01T00:00:00Z"}]}"#,
            #"{"subscriptions":[],"categories":[{"name":"Example"}]}"#
        ] {
            try Data(incomplete.utf8).write(to: second)
            let rejection = try run(second, second)
            #expect(rejection.status == 2)
            #expect(rejection.output.contains("not a decodable Obolo backup"))
        }

        try Data("""
        {"subscriptions":[],"rates":{"base":"EUR","rates":{
            "USD":{"value":1,"updatedAt":"2025-01-01T00:00:00Z"},
            "usd":{"value":2,"updatedAt":"2025-01-01T00:00:00Z"}
        }}}
        """.utf8).write(to: second)
        let duplicate = try run(first, second)
        #expect(duplicate.status == 2)
        #expect(duplicate.output.contains("duplicate synced record identities"))

        let nextVersion = StoreDocument.currentVersion + 1
        try Data(#"{"version":\#(nextVersion),"subscriptions":[]}"#.utf8).write(to: second)
        let newer = try run(first, second)
        #expect(newer.status == 2)
        #expect(newer.output.contains("A newer version of Obolo wrote this file"))

        let missing = try run(first, directory.appendingPathComponent("private path.json"))
        #expect(missing.status == 2)
        #expect(missing.output.contains("Cannot read the backup file"))
        #expect(!missing.output.contains("private path"))
    }

    @Test("Subscription order is ignored while edits and deletions are counted")
    func comparesSubscriptions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("obolo-compare-subscriptions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("Mac A.json")
        let second = directory.appendingPathComponent("Mac B.json")
        let createdAt = Date(timeIntervalSince1970: 1_735_689_600)
        let alpha = Subscription(
            name: "QA Alpha", categoryID: Category.fallbackID, price: 10, currency: "EUR",
            cycle: .monthly, notes: "Alpha fixture note", createdAt: createdAt
        )
        let beta = Subscription(
            name: "QA Beta", categoryID: Category.fallbackID, price: 20, currency: "EUR",
            cycle: .monthly, notes: "Beta fixture note", createdAt: createdAt
        )
        let baseline = StoreDocument(subscriptions: [alpha, beta])
        try DocumentStore.encode(baseline).write(to: first)

        var peer = baseline
        peer.subscriptions.reverse()
        try DocumentStore.encode(peer).write(to: second)
        let match = try run(first, second)
        #expect(match.status == 0)
        #expect(match.output.contains("Synced records match"))

        peer.subscriptions.removeFirst()
        peer.subscriptions[0].price = 15
        try DocumentStore.encode(peer).write(to: second)
        let difference = try run(first, second)
        #expect(difference.status == 1)
        #expect(difference.output.contains("Subscriptions: 1 only in backup 1, 0 only in backup 2, 1 changed."))

        for output in [match.output, difference.output] {
            for subscription in [alpha, beta] {
                #expect(!output.contains(subscription.name))
                #expect(!output.contains(subscription.notes))
            }
        }
    }

    private func run(_ first: URL, _ second: URL) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("obolo-compare-backups")
        process.arguments = [first.path, second.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
#endif
