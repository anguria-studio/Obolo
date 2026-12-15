import Foundation
import OboloCore

/// Raw fetched logo bytes (light + optional dark variant) passed between `MailFinderLogos`
/// and the app's library without coupling `MailImport` directly to `AppModel`.
public struct MailFinderLogoData: Equatable, Sendable {
    public let logo: Data
    public let dark: Data?

    public init(logo: Data, dark: Data?) {
        self.logo = logo
        self.dark = dark
    }
}

/// Dock progress badge sink (`ImportDockProgress` in the app; no-op in hostless tests).
@MainActor
public protocol ImportDockSink: AnyObject {
    func show(_ fraction: Double?)
    func clear()
}

/// Narrow host interface `MailImport` needs from the app (`AppModel` conforms in preview builds;
/// hostless unit tests inject a lightweight mock).
@MainActor
public protocol MailImportHost: AnyObject {
    var importLibrary: [Subscription] { get }
    var importBaseCurrency: String { get }
    /// The user's categories, which a service from Obolo's list is filed under.
    var importCategories: [OboloCore.Category] { get }
    /// Public catalog prefetch and lookups based on private results are independent.
    var allowsCatalogPrefetch: Bool { get }
    var allowsImportLogoRequests: Bool { get }
    var isImportLibraryLoaded: Bool { get }
    var isImportFormPresented: Bool { get }
    var activeImportSheetID: UUID? { get }
    var isShowingImport: Bool { get }
    var hasImportStoreRecovery: Bool { get }
    func presentImportAdd(prefill: SubscriptionFormPrefill)
    func presentImportEdit(_ id: Subscription.ID)
    func presentImportEdit(_ id: Subscription.ID, prefill: SubscriptionFormPrefill?)
    func importSubscription(_ id: Subscription.ID) -> Subscription?
    @discardableResult
    func applyImportLogo(_ data: Data, dark: Data?, to id: Subscription.ID) -> Bool
    func fetchImportLogo(for domain: String) async -> MailFinderLogoData?
}

public extension MailImportHost {
    var allowsCatalogPrefetch: Bool { true }
    var allowsImportLogoRequests: Bool { true }
    var importBaseCurrency: String { "EUR" }
    var importCategories: [OboloCore.Category] { OboloCore.Category.seeded }
    func presentImportEdit(_ id: Subscription.ID, prefill: SubscriptionFormPrefill?) {
        presentImportEdit(id)
    }
}
