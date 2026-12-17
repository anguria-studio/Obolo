import Foundation
import Observation
import OboloCore

/// The form's logo: when one may be looked up, and what was found, held until it is saved.
/// Nothing is written before then, so that Cancel leaves nothing behind.
@MainActor
@Observable
final class FormLogo {
    struct Found: Equatable, Sendable {
        let domain: String
        let logo: Data
        let dark: Data?
        var syncedVersion: UUID? = nil
    }

    enum State: Equatable {
        case idle
        case fetching(String)
        case notFound(String)
    }

    private(set) var state = State.idle
    private(set) var found: Found?
    /// The last domain that was looked up, or the one the stored logo came from: the same
    /// one is not asked again by itself.
    @ObservationIgnored private var asked: String?
    @ObservationIgnored private let fetcher: any LogoFetching
    private let syncedVersion: UUID?
    @ObservationIgnored private(set) var lookup: Task<Void, Never>?

    init(fetcher: any LogoFetching, original: Subscription?, prefill: SubscriptionFormPrefill? = nil, syncedVersion: UUID? = nil) {
        self.fetcher = fetcher
        self.syncedVersion = syncedVersion
        if original == nil || original?.icon == .initial,
           let data = prefill?.logoData,
           let domain = Subscription.normalizedDomain(prefill?.website ?? original?.website),
           PhoneLogoPixels.png(data) != nil {
            found = Found(domain: domain, logo: data, dark: prefill?.darkLogoData)
            asked = domain
        } else {
            asked = Subscription.normalizedDomain(original?.website)
        }
    }

    /// Seeds a logo already cached in memory (for example from `ServiceLogos`) without
    /// hitting the network, unless the user already chose a custom icon.
    func seed(_ data: Data, dark: Data?, for domain: String, draft: SubscriptionDraft) {
        guard Self.takesLogo(draft.icon), PhoneLogoPixels.png(data) != nil else { return }
        lookup?.cancel()
        asked = domain
        found = Found(domain: domain, logo: data, dark: dark)
        state = .idle
    }

    /// The website as typed, as a host, and nothing else: an account page is not asked.
    static func domain(_ draft: SubscriptionDraft) -> String? { Subscription.normalizedDomain(draft.websiteText) }

    /// A letter, an emoji or a symbol was chosen by hand, and is never replaced.
    static func takesLogo(_ icon: Icon) -> Bool { icon == .initial || icon.imageFilename != nil }

    /// The website field was left, or the form is being saved.
    func websiteSettled(_ draft: SubscriptionDraft) {
        guard Self.takesLogo(draft.icon), let domain = Self.domain(draft), domain != asked else { return }
        fetch(domain)
    }

    /// Fetch, in the panel: always asks.
    func fetch(_ domain: String) {
        guard state != .fetching(domain) else { return }
        asked = domain
        state = .fetching(domain)
        lookup?.cancel()
        lookup = Task { [fetcher] in
            // Never through Google on the phone.
            let answer = await fetcher.fetchWithDarkVariant(domain: domain, allowGoogleFallback: false)
            guard !Task.isCancelled else { return }
            if let logo = answer.logo, PhoneLogoPixels.png(logo) != nil {
                found = Found(domain: domain, logo: logo, dark: answer.dark)
                state = .idle
            } else {
                state = .notFound(domain)
            }
        }
    }

    /// What to save with `draft`: a logo for the website it still names, unless it has an
    /// icon chosen by hand.
    func logo(for draft: SubscriptionDraft) -> Found? {
        guard var found, Self.takesLogo(draft.icon), found.domain == Self.domain(draft) else { return nil }
        found.syncedVersion = syncedVersion
        return found
    }

    func isFetching(_ draft: SubscriptionDraft) -> Bool {
        Self.domain(draft).map { state == .fetching($0) } ?? false
    }

    /// The lookup still under way for `draft` as it is saved: after "Fetch again" too, while
    /// the earlier logo is the one that goes in with the save.
    func lookupUnderWay(for draft: SubscriptionDraft) -> Task<Void, Never>? {
        isFetching(draft) ? lookup : nil
    }

    /// What that lookup brought, once it ended, unless it is what went in with the save.
    func foundLater(for draft: SubscriptionDraft, saved: Found?) -> Found? {
        guard let found = logo(for: draft), found != saved else { return nil }
        return found
    }

    /// The panel's button.
    func title(_ domain: String) -> String {
        switch state {
        case .fetching(domain): "Fetching"
        case .notFound(domain): "Try again"
        default: found?.domain == domain ? "Fetch again" : "Fetch"
        }
    }

    /// The panel's line, and whether it is a failure.
    func note(_ domain: String?) -> (text: String, isProblem: Bool) {
        guard let domain else { return ("Add a website to fetch its logo", false) }
        return state == .notFound(domain) ? ("Nothing found on this site", true) : ("Without a logo, the letter is used.", false)
    }

    func cancel() { lookup?.cancel() }
}
