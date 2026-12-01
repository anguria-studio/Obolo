import UIKit

/// The system's share sheet for a file made for it, which goes once it has closed.
@MainActor
enum ShareFile {
    static func present(_ url: URL, onCompleted: @escaping () -> Void = {}) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.overrideUserInterfaceStyle = .dark
        sheet.completionWithItemsHandler = { _, completed, _, _ in
            MainActor.assumeIsolated {
                if completed { onCompleted() }
                // The folder made for it goes with it.
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }
        guard let top = topController else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return
        }
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }

    private static var topController: UIViewController? {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
