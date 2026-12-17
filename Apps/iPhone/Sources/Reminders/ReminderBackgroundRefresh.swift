import BackgroundTasks
import Foundation

enum ReminderBackgroundRefresh {
    static let identifier = "studio.anguria.obolo.iphone.reminders"

    /// Updating the same identifier replaces its previous request.
    static func update(earliest date: Date?) async {
        let scheduler = BGTaskScheduler.shared
        guard let date else {
            scheduler.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = date
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            try? await scheduler.submitTaskRequest(request)
            return
        }
        #endif
        try? scheduler.submit(request)
    }
}
