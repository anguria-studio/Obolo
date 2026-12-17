import Foundation
import Observation

/// The provider logos of the saved email accounts, kept on this Mac: one PNG per provider
/// domain ("gmail.com.png", and "gmail.com.dark.png" when the site has a dark one) in
/// Import's own folder, beside the kept results. Never in the Keychain item. Only domains of
/// the known provider table are written or read. The folder is a parameter, so tests use a
/// temporary one.
public struct AccountLogoStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/Import/AccountLogos` inside the app's own container. Only
    /// resolved: `save` creates the folders when a logo is first kept.
    public static func defaultDirectory() throws -> URL {
        try ImportResultsStore.defaultDirectory().appendingPathComponent("AccountLogos", isDirectory: true)
    }

    public enum StoreError: Error { case unknownDomain }

    /// The domains with a logo on disk.
    public func domains() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.compactMap { name in
            guard name.hasSuffix(".png"), !name.hasSuffix(".dark.png") else { return nil }
            let domain = String(name.dropLast(4))
            return MailFinderPresentation.providerLogoDomains.contains(domain) ? domain : nil
        })
    }

    public func load(_ domain: String) -> MailFinderLogoData? {
        guard let urls = urls(domain), let logo = try? Data(contentsOf: urls.logo) else { return nil }
        return MailFinderLogoData(logo: logo, dark: try? Data(contentsOf: urls.dark))
    }

    public func save(_ data: MailFinderLogoData, for domain: String) throws {
        guard let urls = urls(domain) else { throw StoreError.unknownDomain }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try data.logo.write(to: urls.logo, options: [.atomic])
        if let dark = data.dark {
            try dark.write(to: urls.dark, options: [.atomic])
        } else {
            try? manager.removeItem(at: urls.dark)
        }
    }

    public func remove(_ domain: String) {
        guard let urls = urls(domain) else { return }
        try? FileManager.default.removeItem(at: urls.logo)
        try? FileManager.default.removeItem(at: urls.dark)
    }

    /// The files of a domain in the known table; nil for any other, so no other name is
    /// ever written or read.
    private func urls(_ domain: String) -> (logo: URL, dark: URL)? {
        guard MailFinderPresentation.providerLogoDomains.contains(domain) else { return nil }
        return (directory.appendingPathComponent("\(domain).png", isDirectory: false),
                directory.appendingPathComponent("\(domain).dark.png", isDirectory: false))
    }
}

/// The provider logos Import shows for email accounts: read from `AccountLogoStore` at
/// launch, and fetched once for a provider whose logo is not there yet, with the same
/// fetcher as the suggestions' logos. A failed fetch is not asked for again until the next
/// launch. Which domains to ask for and keep is `MailFinderPresentation`'s.
@MainActor @Observable
public final class AccountLogos {
    public private(set) var logos: [String: MailFinderLogos.Logo] = [:]
    @ObservationIgnored public private(set) var store: AccountLogoStore?
    /// Domains asked for since launch, found or not.
    @ObservationIgnored private var tried = Set<String>()
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]

    public init() {}

    /// Domains with a logo in memory.
    public var held: Set<String> { Set(logos.keys) }
    /// Domains held or already asked for: not asked for again.
    public var done: Set<String> { held.union(tried) }

    /// At launch: the logos kept on disk. Nil in a demo and in tests that keep nothing.
    public func load(_ store: AccountLogoStore?) {
        self.store = store
        var loaded: [String: MailFinderLogos.Logo] = [:]
        for domain in store?.domains() ?? [] {
            if let data = store?.load(domain), let logo = Self.logo(data) { loaded[domain] = logo }
        }
        logos = loaded
    }

    /// The images for `SubscriptionIcon`'s `unsavedLogo`.
    public func images(for domain: String?) -> (logo: ImportLogoImage, dark: ImportLogoImage?)? {
        domain.flatMap { logos[$0] }.map { ($0.image, $0.dark) }
    }

    /// Fetches each domain not done yet. A logo found is kept on disk when `keep` (asked as
    /// it arrives) still contains its domain: a saved account uses that provider.
    public func request(_ domains: [String], keep: @escaping @MainActor () -> Set<String>,
                        using fetch: @escaping @MainActor (String) async -> MailFinderLogoData?) {
        for domain in domains where !done.contains(domain) {
            tried.insert(domain)
            running[domain] = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let found = await fetch(domain)
                guard let self, !Task.isCancelled else { return }
                running[domain] = nil
                guard let found, let logo = Self.logo(found) else { return }
                logos[domain] = logo
                if keep().contains(domain) { try? store?.save(found, for: domain) }
            }
        }
    }

    /// Only interrupted lookups may be retried on the next opt-in.
    public func cancel() {
        for task in running.values { task.cancel() }
        tried.subtract(running.keys)
        running.removeAll()
    }

    /// Makes the disk hold exactly the logos of `keeping`: writes those in memory that are
    /// missing (fetched before their account was saved) and deletes those no saved account
    /// uses any more. Memory keeps them until quit.
    public func sync(keeping: Set<String>) {
        guard let store else { return }
        let onDisk = store.domains()
        for domain in onDisk.subtracting(keeping) { store.remove(domain) }
        for domain in keeping.subtracting(onDisk) {
            if let logo = logos[domain] { try? store.save(logo.data, for: domain) }
        }
    }

    private static func logo(_ data: MailFinderLogoData) -> MailFinderLogos.Logo? {
        guard let image = ImportLogoImage.fromImportLogoData(data.logo) else { return nil }
        return MailFinderLogos.Logo(
            data: data,
            image: image,
            dark: data.dark.flatMap(ImportLogoImage.fromImportLogoData)
        )
    }
}
