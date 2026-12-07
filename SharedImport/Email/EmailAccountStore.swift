import Foundation
import OSLog
import Security

/// Outcome of reading a saved account's password from the store.
enum EmailPasswordLookup: Equatable, Sendable {
    case found(String)
    case notFound
    case failed(OSStatus)
}

/// Where Import keeps the email accounts the user chose to remember: one Keychain item per
/// account. The password is the item's secret; the rest (`SavedEmailAccount`: provider, server,
/// port, user name, last read) is the item's generic attribute, so removing the item leaves
/// nothing behind. Tests and the demo use `InMemoryEmailAccountStore`.
@MainActor
protocol EmailAccountStore: AnyObject {
    func accounts() -> [SavedEmailAccount]
    /// The password, read only to start a scan; nil when the item is gone or could not be read.
    func password(for id: String) -> String?
    /// Reads the password, distinguishing a missing item from a Keychain access error.
    func passwordLookup(for id: String) -> EmailPasswordLookup
    /// Adds the account, or replaces it with this password.
    func save(_ account: SavedEmailAccount, password: String) throws
    /// Updates what is kept about the account, the password untouched.
    func update(_ account: SavedEmailAccount) throws
    func remove(id: String) throws
}

extension EmailAccountStore {
    func passwordLookup(for id: String) -> EmailPasswordLookup {
        guard let password = password(for: id) else { return .notFound }
        return .found(password)
    }
}

/// For tests and the demo: never touches the Keychain.
@MainActor
final class InMemoryEmailAccountStore: EmailAccountStore {
    private var items: [String: (account: SavedEmailAccount, password: String)] = [:]

    init(_ accounts: [(SavedEmailAccount, String)] = []) {
        for (account, password) in accounts { items[account.id] = (account, password) }
    }

    func accounts() -> [SavedEmailAccount] {
        items.values.map(\.account).sorted { ($0.added, $0.id) < ($1.added, $1.id) }
    }

    func password(for id: String) -> String? { items[id]?.password }

    func save(_ account: SavedEmailAccount, password: String) throws { items[account.id] = (account, password) }

    func update(_ account: SavedEmailAccount) throws {
        guard let item = items[account.id] else { return }
        items[account.id] = (account, item.password)
    }

    func remove(id: String) throws { items[id] = nil }
}

/// The real store: generic-password Keychain items scoped to this app and device.
///
/// On macOS, items live in the file-based login keychain (the data-protection keychain requires a
/// keychain access group entitlement granted only with a provisioning profile, and preview builds
/// sign with a development certificate alone). File-based items stay on this Mac.
///
/// On iOS, items use the app's default Data Protection keychain with
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` so credentials never leave this device in
/// backups or iCloud Keychain.
@MainActor
final class KeychainEmailAccountStore: EmailAccountStore {
    /// One service per app bundle, so the store finds exactly its own.
    static let service = (Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview") + ".email"
    private static let appLabel = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Obolo Mail Preview"
    nonisolated private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview",
                                                category: "EmailAccounts")

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service]
    }

    func accounts() -> [SavedEmailAccount] {
        var query = base
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            if status != errSecItemNotFound { Self.log.error("Email accounts not read. Status: \(status, privacy: .public).") }
            return []
        }
        let decoder = JSONDecoder()
        return items.compactMap { item in
            guard let data = item[kSecAttrGeneric as String] as? Data else { return nil }
            do {
                return try decoder.decode(SavedEmailAccount.self, from: data)
            } catch {
                Self.log.error("Saved email account could not be decoded.")
                return nil
            }
        }
        .sorted { ($0.added, $0.id) < ($1.added, $1.id) }
    }

    func password(for id: String) -> String? {
        if case .found(let secret) = passwordLookup(for: id) { return secret }
        return nil
    }

    func passwordLookup(for id: String) -> EmailPasswordLookup {
        var query = base
        query[kSecAttrAccount as String] = id
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
            Self.log.error("Email password not read. Status: \(status, privacy: .public).")
            return .failed(status)
        }
        return .found(secret)
    }

    func save(_ account: SavedEmailAccount, password: String) throws {
        let attributes = try attributes(account)
        var query = base
        query[kSecAttrAccount as String] = account.id
        var update = attributes
        update[kSecValueData as String] = Data(password.utf8)
        update[kSecAttrLabel as String] = "\(Self.appLabel) · \(account.address)"
        #if os(iOS)
        update[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let add = query.merging(update) { $1 }
            try check(SecItemAdd(add as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func update(_ account: SavedEmailAccount) throws {
        var query = base
        query[kSecAttrAccount as String] = account.id
        let status = SecItemUpdate(query as CFDictionary, try attributes(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    func remove(id: String) throws {
        var query = base
        query[kSecAttrAccount as String] = id
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func attributes(_ account: SavedEmailAccount) throws -> [String: Any] {
        [kSecAttrGeneric as String: try JSONEncoder().encode(account)]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            Self.log.error("Keychain write failed. Status: \(status, privacy: .public).")
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
