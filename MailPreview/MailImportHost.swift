import Foundation
import OboloCore

/// Raw fetched logo bytes (light + optional dark variant) passed between `MailFinderLogos`
/// and the app's library without coupling `MailImport` directly to `AppModel`.
struct MailFinderLogoData: Equatable, Sendable {
    let logo: Data
    let dark: Data?
}

/// Dock progress badge sink (`ImportDockProgress` in the app; no-op in hostless tests).
@MainActor
protocol ImportDockSink: AnyObject {
    func show(_ fraction: Double?)
    func clear()
}

/// Narrow host interface `MailImport` needs from the app (`AppModel` conforms in preview builds;
/// hostless unit tests inject a lightweight mock).
@MainActor
protocol MailImportHost: AnyObject {
    var importLibrary: [Subscription] { get }
    var importBaseCurrency: String { get }
    /// The user's categories, which a service from Obolo's list is filed under.
    var importCategories: [OboloCore.Category] { get }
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

extension MailImportHost {
    var importBaseCurrency: String { "EUR" }
    var importCategories: [OboloCore.Category] { OboloCore.Category.seeded }
    func presentImportEdit(_ id: Subscription.ID, prefill: SubscriptionFormPrefill?) {
        presentImportEdit(id)
    }
}
