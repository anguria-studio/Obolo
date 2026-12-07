import Foundation
import Observation
import OboloCore

/// Logos for the suggestions on screen, fetched with the app's own fetcher before anything
/// is added. Four at a time, as `AppModel.fetchMissingLogos` does; each domain once per
/// window, a failure included (it keeps the letter tile and is not retried). Which domains
/// to ask for, and in which order, is `MailFinderPresentation.logoRequests`.
@MainActor @Observable
public final class MailFinderLogos {
    public struct Logo {
        public let data: MailFinderLogoData
        public let image: ImportLogoImage
        public let dark: ImportLogoImage?

        public init(data: MailFinderLogoData, image: ImportLogoImage, dark: ImportLogoImage?) {
            self.data = data
            self.image = image
            self.dark = dark
        }
    }

    public private(set) var logos: [String: Logo] = [:]
    @ObservationIgnored private var failed = Set<String>()
    /// Waiting: the suggestions' domains, then the dismissed merchants'.
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var pendingLater: [String] = []
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]
    private static let concurrency = 4

    public init() {}

    /// Domains fetched, failed or in flight. Queued ones can still move up the queue.
    public var done: Set<String> {
        Set(logos.keys).union(failed).union(running.keys)
    }

    /// True when this window already asked for `domain` and found no logo.
    public func didFail(_ domain: String) -> Bool { failed.contains(domain) }

    public func logo(for domain: String?) -> Logo? {
        domain.flatMap { logos[$0] }
    }

    /// The images for `SubscriptionIcon`'s `unsavedLogo`.
    public func images(for domain: String?) -> (logo: ImportLogoImage, dark: ImportLogoImage?)? {
        logo(for: domain).map { ($0.image, $0.dark) }
    }

    /// Queues the requests, suggestions ahead of dismissed merchants, and starts as many as
    /// the limit allows. A queued dismissed domain that became a suggestion moves up.
    public func request(_ requests: MailFinderPresentation.LogoRequests,
                        using fetch: @escaping @MainActor (String) async -> MailFinderLogoData?) {
        for domain in requests.first where !pending.contains(domain) {
            pendingLater.removeAll { $0 == domain }
            pending.append(domain)
        }
        for domain in requests.later where !pending.contains(domain) && !pendingLater.contains(domain) {
            pendingLater.append(domain)
        }
        pump(fetch)
    }

    /// Stops the fetches in flight and drops the queue. Those domains can be asked for again;
    /// finished results stay for the rest of the window.
    public func cancel() {
        running.values.forEach { $0.cancel() }
        running = [:]
        pending = []
        pendingLater = []
    }

    private func pump(_ fetch: @escaping @MainActor (String) async -> MailFinderLogoData?) {
        while running.count < Self.concurrency, !pending.isEmpty || !pendingLater.isEmpty {
            let domain = pending.isEmpty ? pendingLater.removeFirst() : pending.removeFirst()
            running[domain] = Task { [weak self] in
                let found = await fetch(domain)
                guard let self, !Task.isCancelled, self.running[domain] != nil else { return }
                self.running[domain] = nil
                if let found {
                    let normalized: MailFinderLogoData
                    if let split = AdaptiveSVG.split(found.logo) {
                        normalized = MailFinderLogoData(logo: split.light, dark: found.dark ?? split.dark)
                    } else {
                        normalized = found
                    }
                    if let image = ImportLogoImage.fromImportLogoData(normalized.logo) {
                        self.logos[domain] = Logo(
                            data: normalized,
                            image: image,
                            dark: normalized.dark.flatMap(ImportLogoImage.fromImportLogoData)
                        )
                    } else {
                        self.failed.insert(domain)
                    }
                } else {
                    self.failed.insert(domain)
                }
                self.pump(fetch)
            }
        }
    }
}
