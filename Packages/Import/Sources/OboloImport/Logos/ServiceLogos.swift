import Foundation
import Observation
import OboloCore

/// The logos of the services in Obolo's list, kept on this Mac so the Name field's
/// suggestions, Import's rows and the New subscription sheet show them without asking the
/// network: one PNG per website ("netflix.com.png", and "netflix.com.dark.png" when the site
/// has a dark one) plus a small index of when each was fetched or failed, in Import's own
/// folder. Only websites of the list are written or read. Nothing is bundled. The folder is
/// a parameter, so tests use a temporary one.
public struct ServiceLogoStore: Sendable {
    public let directory: URL
    /// The websites of the list: the only names this store writes or reads.
    public let domains: Set<String>

    public init(directory: URL, domains: Set<String>) {
        self.directory = directory
        self.domains = domains
    }

    /// `Application Support/Import/ServiceLogos` inside the app's own container. Only
    /// resolved: `save` creates the folders when a logo is first kept.
    public static func defaultDirectory() throws -> URL {
        try ImportResultsStore.defaultDirectory().appendingPathComponent("ServiceLogos", isDirectory: true)
    }

    public enum StoreError: Error { case unknownDomain }

    /// The last fetch of one website.
    public struct Entry: Codable, Equatable, Sendable {
        public var date: Date
        /// A logo was found then. A failed refresh keeps an older logo's files.
        public var found: Bool

        public init(date: Date, found: Bool) {
            self.date = date
            self.found = found
        }
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json", isDirectory: false) }

    /// The index: website → its last fetch. Entries for websites no longer in the list are dropped.
    public func index() -> [String: Entry] {
        guard let data = try? Data(contentsOf: indexURL),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries.filter { domains.contains($0.key) }
    }

    public func writeIndex(_ entries: [String: Entry]) throws {
        try prepareDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(entries.filter { domains.contains($0.key) }).write(to: indexURL, options: [.atomic])
    }

    public func load(_ domain: String) -> MailFinderLogoData? {
        guard let urls = urls(domain), var logo = try? Data(contentsOf: urls.logo) else { return nil }
        var dark = try? Data(contentsOf: urls.dark)
        if let split = AdaptiveSVG.split(logo) {
            logo = split.light
            if dark == nil { dark = split.dark }
        }
        return MailFinderLogoData(logo: logo, dark: dark)
    }

    public func save(_ data: MailFinderLogoData, for domain: String) throws {
        guard let urls = urls(domain) else { throw StoreError.unknownDomain }
        try prepareDirectory()
        try data.logo.write(to: urls.logo, options: [.atomic])
        if let dark = data.dark {
            try dark.write(to: urls.dark, options: [.atomic])
        } else {
            try? FileManager.default.removeItem(at: urls.dark)
        }
    }

    /// The folder, private to the user and left out of backups: every file in it can be
    /// fetched again.
    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    /// The files of a website in the list; nil for any other, so no other name is ever
    /// written or read.
    private func urls(_ domain: String) -> (logo: URL, dark: URL)? {
        guard domains.contains(domain) else { return nil }
        return (directory.appendingPathComponent("\(domain).png", isDirectory: false),
                directory.appendingPathComponent("\(domain).dark.png", isDirectory: false))
    }
}

/// Which websites the prefetch asks for next: the ones never fetched, in list order, then
/// logos older than 30 days, then failures older than 7 days.
public enum ServiceLogoPlan {
    public static let refreshAfter: TimeInterval = 30 * 24 * 60 * 60
    public static let retryAfter: TimeInterval = 7 * 24 * 60 * 60

    public static func due(domains: [String], index: [String: ServiceLogoStore.Entry], now: Date) -> [String] {
        var seen = Set<String>()
        let ordered = domains.filter { seen.insert($0).inserted }
        let never = ordered.filter { index[$0] == nil }
        let stale = ordered.filter { domain in
            guard let entry = index[domain], entry.found else { return false }
            return now.timeIntervalSince(entry.date) >= refreshAfter
        }
        let retry = ordered.filter { domain in
            guard let entry = index[domain], !entry.found else { return false }
            return now.timeIntervalSince(entry.date) >= retryAfter
        }
        return never + stale + retry
    }
}

/// The service logos in memory, and the prefetch that fills the store. Import's model owns
/// it. The prefetch starts the first time Import is shown or a New subscription sheet opens
/// (once per launch; the next launch carries on from the index), never from typing. Two
/// fetches at a time, at utility priority, through the app's own fetcher, so the user's
/// favicon setting applies as everywhere and no new host is asked. While `paused` says so
/// (a mail scan or a file read under way) no new fetch starts; `resume` carries on.
@MainActor @Observable
public final class ServiceLogos {
    public private(set) var logos: [String: MailFinderLogos.Logo] = [:]
    @ObservationIgnored public private(set) var store: ServiceLogoStore?
    @ObservationIgnored private var index: [String: ServiceLogoStore.Entry] = [:]
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var fetch: (@MainActor (String) async -> MailFinderLogoData?)?
    @ObservationIgnored private var paused: @MainActor () -> Bool = { false }
    @ObservationIgnored private var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored private var domains: [String] = []
    /// The prefetch has started in this launch.
    @ObservationIgnored public private(set) var started = false
    /// The disk has been read: only then does the index say what is due.
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var planned = false
    /// Failures before the first logo of this launch arrives. With no network every fetch
    /// fails, which says nothing about the websites: they are recorded once one fetch
    /// succeeds, and if none does nothing is recorded, so the next launch asks again.
    @ObservationIgnored private var unconfirmed: [String: Date] = [:]
    @ObservationIgnored private var hasSucceeded = false
    public static let concurrency = 2

    public init() {}

    /// Websites with a logo in memory.
    public var held: Set<String> { Set(logos.keys) }

    public func logo(for domain: String?) -> MailFinderLogos.Logo? {
        domain.flatMap { logos[$0] }
    }

    /// The images for `SubscriptionIcon`'s `unsavedLogo` and the suggestion tiles.
    public func images(for domain: String?) -> (logo: ImportLogoImage, dark: ImportLogoImage?)? {
        logo(for: domain).map { ($0.image, $0.dark) }
    }

    /// At launch: the logos already on disk and the index, read off the main thread. Nil in
    /// a demo and in tests that keep nothing.
    public func load(_ store: ServiceLogoStore?) async {
        self.store = store
        loaded = false
        guard let store else { return }
        let read = await Task.detached(priority: .utility) {
            let index = store.index()
            var found: [String: MailFinderLogoData] = [:]
            for domain in store.domains { if let data = store.load(domain) { found[domain] = data } }
            return (index, found)
        }.value
        // A fetch that landed meanwhile is newer than the disk.
        index = read.0.merging(index) { _, newer in newer }
        for (domain, data) in read.1 where logos[domain] == nil {
            if let logo = Self.logo(data) { logos[domain] = logo }
        }
        loaded = true
        plan()
    }

    /// Starts the prefetch once per launch: `domains` in list order, those due by the index.
    public func start(domains: [String], now: @escaping @MainActor () -> Date = { Date() },
                      paused: @escaping @MainActor () -> Bool,
                      using fetch: @escaping @MainActor (String) async -> MailFinderLogoData?) {
        // Waits for `load` when the disk is still being read; with no store it never plans.
        guard !started else { return }
        started = true
        self.domains = domains
        self.fetch = fetch
        self.paused = paused
        self.now = now
        plan()
    }

    /// Once started and read from disk: the queue, then the first fetches.
    private func plan() {
        guard started, loaded, !planned else { return }
        planned = true
        queue = ServiceLogoPlan.due(domains: domains, index: index, now: now())
        pump()
    }

    /// Revoking permission leaves interrupted sites due, without recording a failed lookup.
    public func pause() {
        for task in running.values { task.cancel() }
        queue.insert(contentsOf: running.keys, at: 0)
        running.removeAll()
    }

    /// The prefetch carries on where it stopped once requests are allowed again.
    public func resume() { pump() }

    /// Websites waiting or in flight.
    public var remaining: Int { queue.count + running.count }

    private func pump() {
        guard let fetch else { return }
        while running.count < Self.concurrency, !queue.isEmpty, !paused() {
            let domain = queue.removeFirst()
            running[domain] = Task(priority: .utility) { [weak self] in
                guard !Task.isCancelled else { return }
                let found = await fetch(domain)
                guard !Task.isCancelled else { return }
                self?.landed(domain, found)
            }
        }
    }

    /// One fetch came back: written at once, so a quit loses nothing already fetched.
    private func landed(_ domain: String, _ found: MailFinderLogoData?) {
        running[domain] = nil
        let logo = found.flatMap(Self.logo)
        if let found, let logo {
            logos[domain] = logo
            try? store?.save(found, for: domain)
            index[domain] = ServiceLogoStore.Entry(date: now(), found: true)
            hasSucceeded = true
            for (failed, date) in unconfirmed { index[failed] = ServiceLogoStore.Entry(date: date, found: false) }
            unconfirmed = [:]
        } else if hasSucceeded {
            index[domain] = ServiceLogoStore.Entry(date: now(), found: false)
        } else {
            unconfirmed[domain] = now()
            pump()
            return
        }
        try? store?.writeIndex(index)
        pump()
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
