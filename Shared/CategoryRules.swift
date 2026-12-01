import Foundation
import OboloCore

/// What Settings may do with the categories, and its words for it.
extension StoreDocument {
    var orderedCategories: [OboloCore.Category] { categories.sorted { $0.sortOrder < $1.sortOrder } }

    func subscriptionCount(in category: OboloCore.Category) -> Int {
        subscriptions.count { $0.categoryID == category.id }
    }

    /// The fallback bucket is where a deleted category's subscriptions go, so it cannot
    /// itself be deleted — and neither can the last one standing.
    ///
    /// Both rules are `StoreDocument.removeCategory`'s, and this only has to agree with
    /// them well enough to disable a button. By ID, never by name: the user may rename
    /// the bucket, and a second category they happen to call "Other" is an ordinary one.
    func canDelete(_ category: OboloCore.Category) -> Bool {
        category.id != OboloCore.Category.fallbackID
            && category.id != fallbackCategoryID
            && categories.count > 1
    }

    /// Why a category has to stay; `nil` where it may go.
    func reasonToKeep(_ category: OboloCore.Category) -> String? {
        if canDelete(category) { return nil }
        if categories.count <= 1 { return "The last category cannot be deleted." }
        return "Subscriptions from a deleted category move here, so it cannot be deleted."
    }

    /// What the bucket is actually called. Read from the document rather than from the
    /// constant, because the user may have renamed it and the alert has to name the place
    /// their subscriptions are really going.
    var fallbackCategoryName: String {
        category(id: fallbackCategoryID)?.name ?? OboloCore.Category.fallbackName
    }

    /// What deleting a category does to its subscriptions.
    func deleteMessage(for category: OboloCore.Category) -> String {
        let held = subscriptionCount(in: category)
        guard held > 0 else { return "This category has no subscriptions." }
        return held == 1
            ? "Its 1 subscription moves to \(fallbackCategoryName)."
            : "Its \(held) subscriptions move to \(fallbackCategoryName)."
    }

    /// One more category at the end, with the next hue.
    func newCategory() -> OboloCore.Category {
        OboloCore.Category(
            name: "New category",
            tint: CategoryHue.roundRobin(categories.count),
            sortOrder: (categories.map(\.sortOrder).max() ?? -1) + 1
        )
    }

    /// The categories after a move, in order. `sortOrder` is a position, not an array index,
    /// so reordering rewrites it.
    func movingCategory(from offsets: IndexSet, to destination: Int) -> [OboloCore.Category] {
        var list = orderedCategories
        // `Array.move(fromOffsets:toOffset:)`, which is SwiftUI's.
        let moved = offsets.map { list[$0] }
        let before = offsets.count { $0 < destination }
        for index in offsets.reversed() { list.remove(at: index) }
        list.insert(contentsOf: moved, at: destination - before)
        for index in list.indices { list[index].sortOrder = index }
        return list
    }
}
