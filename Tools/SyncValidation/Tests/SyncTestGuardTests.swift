#if os(macOS)
import Foundation
import Testing

@Suite("A test build keeps away from a real library")
struct SyncTestGuardTests {
    private static let own = "Obolo Sync Validation 5b"

    private func withSupport(_ work: (URL) throws -> Void) throws {
        let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try work(support)
    }

    private func put(_ name: String, in folder: String, of support: URL) throws {
        let folder = support.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: name))
    }

    private func reason(_ support: URL) -> String? { SyncTestGuard.reason(support: support, ownName: Self.own) }

    @Test("An account with nothing of Obolo's is the test account")
    func empty() throws {
        try withSupport { support in
            #expect(reason(support) == nil)
            #expect(reason(support.appending(path: "not there")) == nil)
            try put("settings.plist", in: "Something else", of: support)
            try Data().write(to: support.appending(path: "a file"))
            #expect(reason(support) == nil)
        }
    }

    @Test("A real library, or what is left of one, is refused",
          arguments: ["obolo.json", "device.json", "cloud-sync.json", "Icons", "iCloud Backups", "obolo.json.corrupt-20261201-100000"])
    func real(_ name: String) throws {
        try withSupport { support in
            try put(name, in: "Obolo", of: support)
            #expect(reason(support) == SyncTestGuard.refusal)
            // The mark on its own folder changes nothing about that one.
            try SyncTestGuard.mark(support: support, ownName: Self.own)
            #expect(reason(support) == SyncTestGuard.refusal)
        }
    }

    @Test("Another test zone's library is refused too")
    func otherZone() throws {
        try withSupport { support in
            try put("obolo.json", in: "Obolo Sync Validation", of: support)
            #expect(reason(support) != nil)
        }
    }

    @Test("Its own library opens again; one in its place that it did not make does not")
    func own() throws {
        try withSupport { support in
            try put("obolo.json", in: Self.own, of: support)
            #expect(reason(support) != nil)
        }
        try withSupport { support in
            try SyncTestGuard.mark(support: support, ownName: Self.own)
            #expect(reason(support) == nil)
            try put("obolo.json", in: Self.own, of: support)
            #expect(reason(support) == nil)
            // Marking again keeps it.
            try SyncTestGuard.mark(support: support, ownName: Self.own)
            #expect(reason(support) == nil)
        }
    }

    @Test("A folder that can't be read is refused, and nothing is written by looking")
    func unreadable() throws {
        try withSupport { support in
            try put("obolo.json", in: "Obolo", of: support)
            let folder = support.appending(path: "Obolo").path(percentEncoded: false)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
            #expect(reason(support) == SyncTestGuard.refusal)
            #expect(try FileManager.default.contentsOfDirectory(atPath: support.path(percentEncoded: false)) == ["Obolo"])
        }
    }
}
#endif
