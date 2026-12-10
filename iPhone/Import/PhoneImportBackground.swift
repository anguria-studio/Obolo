import BackgroundTasks
import Foundation
import OboloImport
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Keeps an active email scan or file read alive in the background using iOS 26's
/// `BGContinuedProcessingTask` (which automatically drives the native Lock Screen &
/// Dynamic Island Live Activity with live progress and a Cancel button), falling back to
/// `UIApplication.beginBackgroundTask` when continued processing is unavailable (e.g.
/// Simulator or Background App Refresh disabled). Uses zero extra entitlements.
@MainActor
final class PhoneImportBackground {
    /// Bridges Obj-C `BGContinuedProcessingTask` cleanly across concurrency boundaries;
    /// all reads and mutations happen on `@MainActor`.
    private final class ContinuedTaskBox: @unchecked Sendable {
        let task: BGContinuedProcessingTask
        init(_ task: BGContinuedProcessingTask) { self.task = task }
    }

    private var fallbackTaskID: UIBackgroundTaskIdentifier = .invalid
    private var activeSessionID: String?
    private var activeTask: ContinuedTaskBox?
    private var highWaterUnits: Int64 = 0
    private var lastAppliedSnapshot: PhoneImportLiveSnapshot?
    private var heartbeat: Task<Void, Never>?
    private weak var mailImport: MailImport?
    private var foundCount: (@MainActor () -> Int)?

    func observe(_ mailImport: MailImport, foundCount: @escaping @MainActor () -> Int) {
        self.mailImport = mailImport
        self.foundCount = foundCount
        track()
    }

    private func track() {
        guard let mailImport else { return }
        let finder = mailImport.finder
        withObservationTracking {
            _ = mailImport.readsNow
            _ = finder.phase
            _ = finder.checked
            _ = finder.readsPlanned
            _ = finder.step
            _ = finder.fileReading
            _ = finder.candidates.count
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sync()
                self?.track()
            }
        }
        sync()
    }

    private func sync() {
        guard let mailImport else {
            finishSession(succeeded: false)
            return
        }
        if mailImport.readsNow {
            if activeSessionID == nil {
                startSession(for: mailImport)
            } else {
                pushLiveProgress(for: mailImport)
            }
        } else if activeSessionID != nil || fallbackTaskID != .invalid {
            finishSession(succeeded: mailImport.finder.phase == .finished)
        }
    }

    private func startSession(for mailImport: MailImport) {
        highWaterUnits = 0
        lastAppliedSnapshot = nil

        // Bridge background time immediately until iOS hands us the continued task
        // (and act as a fallback on Simulator or when Background App Refresh is off).
        beginFallbackTask()

        let sessionID = PhoneImportLiveSnapshot.uniqueTaskIdentifier()
        activeSessionID = sessionID

        let initial = currentSnapshot(for: mailImport)
        highWaterUnits = initial.completedUnits

        let registered = Self.registerContinuedTask(
            identifier: sessionID,
            onLaunch: { [weak self] box in
                Task { @MainActor in
                    self?.attachContinuedTask(box, sessionID: sessionID)
                }
            },
            onExpire: { [weak self] in
                Task { @MainActor in
                    self?.handleExpiration(sessionID: sessionID)
                }
            }
        )

        guard registered else { return }

        let title = initial.title
        let subtitle = initial.subtitle
        // Per BGTaskScheduler.h, avoid submitting synchronously on the main thread.
        Task.detached(priority: .utility) {
            let request = BGContinuedProcessingTaskRequest(
                identifier: sessionID,
                title: title,
                subtitle: subtitle
            )
            request.strategy = .queue
            request.requiredResources = []

            let scheduler = BGTaskScheduler.shared
            #if compiler(>=6.4)
            if #available(iOS 27.0, *) {
                try? await scheduler.submitTaskRequest(request)
                return
            }
            #endif
            try? scheduler.submit(request)
        }
    }

    private func attachContinuedTask(_ box: ContinuedTaskBox, sessionID: String) {
        // Scan already ended or a newer scan superseded this session before iOS launched it.
        guard activeSessionID == sessionID, let mailImport, mailImport.readsNow else {
            box.task.setTaskCompleted(success: mailImport?.finder.phase == .finished)
            return
        }

        activeTask = box

        // Continued processing now owns background execution; release the short fallback task.
        endFallbackTask()
        pushLiveProgress(for: mailImport)
        startHeartbeat()
    }

    /// Registers the continued processing task and sets `expirationHandler` from a `nonisolated`
    /// context so Swift 6 never attaches a `@MainActor` queue assertion (`_dispatch_assert_queue_fail`)
    /// to Obj-C callbacks invoked on a background queue.
    private nonisolated static func registerContinuedTask(
        identifier: String,
        onLaunch: @escaping @Sendable (ContinuedTaskBox) -> Void,
        onExpire: @escaping @Sendable () -> Void
    ) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let continued = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            continued.expirationHandler = {
                onExpire()
            }
            onLaunch(ContinuedTaskBox(continued))
        }
    }

    private func handleExpiration(sessionID: String) {
        guard activeSessionID == sessionID else { return }
        mailImport?.finder.cancel()
        finishSession(succeeded: false)
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                guard let self, let mailImport = self.mailImport, mailImport.readsNow else { return }
                self.pushLiveProgress(for: mailImport)
            }
        }
    }

    private func pushLiveProgress(for mailImport: MailImport) {
        guard let box = activeTask else { return }
        let snapshot = currentSnapshot(for: mailImport)
        highWaterUnits = snapshot.completedUnits
        guard snapshot != lastAppliedSnapshot else { return }
        lastAppliedSnapshot = snapshot

        box.task.progress.totalUnitCount = snapshot.totalUnits
        box.task.progress.completedUnitCount = snapshot.completedUnits
        box.task.updateTitle(snapshot.title, subtitle: snapshot.subtitle)
    }

    private func finishSession(succeeded: Bool) {
        heartbeat?.cancel()
        heartbeat = nil

        let pendingID = activeSessionID
        activeSessionID = nil

        if let box = activeTask {
            activeTask = nil
            box.task.expirationHandler = nil
            if succeeded {
                let done = PhoneImportLiveSnapshot.completed(found: foundCount?() ?? 0)
                box.task.progress.totalUnitCount = done.totalUnits
                box.task.progress.completedUnitCount = done.completedUnits
                box.task.updateTitle(done.title, subtitle: done.subtitle)
            }
            box.task.setTaskCompleted(success: succeeded)
        } else if let pendingID {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pendingID)
        }

        highWaterUnits = 0
        lastAppliedSnapshot = nil
        endFallbackTask()
    }

    private func currentSnapshot(for mailImport: MailImport) -> PhoneImportLiveSnapshot {
        let progress = mailImport.progress(at: Date())
        let found = foundCount?() ?? mailImport.finder.candidates.count
        return PhoneImportLiveSnapshot.make(
            progress: progress,
            found: found,
            previousCompleted: highWaterUnits
        )
    }

    private func beginFallbackTask() {
        guard fallbackTaskID == .invalid else { return }
        fallbackTaskID = UIApplication.shared.beginBackgroundTask(withName: "OboloImportScan") { [weak self] in
            Task { @MainActor in
                self?.endFallbackTask()
            }
        }
    }

    private func endFallbackTask() {
        guard fallbackTaskID != .invalid else { return }
        let id = fallbackTaskID
        fallbackTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}

/// Copies security-scoped picked files or PhotosPicker image payloads into a short-lived
/// staging directory inside `temporaryDirectory` so `MailImport.readFiles(_:)` can read them
/// reliably after the picker or share sheet dismisses.
enum PhoneImportStaging {
    /// Apple's deep link to the user's App Store Subscriptions list.
    static let appStoreSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    /// Supported content types for the Files picker when Apple Intelligence is available.
    static let fullFileTypes: [UTType] = [.pdf, .commaSeparatedText, .plainText, .image]
    /// Supported content types when Apple Intelligence is unavailable (bank CSVs and subscription-list screenshots).
    static let fallbackFileTypes: [UTType] = [.commaSeparatedText, .plainText, .image]

    private static var rootDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OboloImportStaging", isDirectory: true)
    }

    /// Removes staged copies from earlier launches/sessions.
    static func pruneOldBatches() {
        try? FileManager.default.removeItem(at: rootDirectory)
    }

    /// Copies each URL (acquiring security scope if needed) into a fresh staging directory.
    static func stage(urls: [URL]) -> [URL] {
        guard !urls.isEmpty else { return [] }
        let batch = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        var staged: [URL] = []
        for (index, url) in urls.enumerated() {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let baseName = url.lastPathComponent.isEmpty ? "file-\(index + 1)" : url.lastPathComponent
            let dest = uniqueURL(in: batch, named: baseName)
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                staged.append(dest)
            } else if let data = try? Data(contentsOf: url), (try? data.write(to: dest, options: .atomic)) != nil {
                staged.append(dest)
            }
        }
        return staged
    }

    /// Writes raw image data picked from `PhotosPicker` into a fresh staging directory.
    static func stage(images: [(name: String, data: Data)]) -> [URL] {
        guard !images.isEmpty else { return [] }
        let batch = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        var staged: [URL] = []
        for item in images {
            let dest = uniqueURL(in: batch, named: item.name)
            if (try? item.data.write(to: dest, options: .atomic)) != nil {
                staged.append(dest)
            }
        }
        return staged
    }

    /// Streams each `PhotosPickerItem` straight to a staged file on disk one at a time so
    /// picking up to 20 high-res screenshots never holds all raw buffers in memory at once.
    static func stage(photoItems: [PhotosPickerItem], prefix: String = "Photo") async -> [URL] {
        guard !photoItems.isEmpty else { return [] }
        let batch = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        var staged: [URL] = []
        for (index, item) in photoItems.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "png"
            let dest = uniqueURL(in: batch, named: "\(prefix)-\(index + 1).\(ext)")
            if (try? data.write(to: dest, options: .atomic)) != nil {
                staged.append(dest)
            }
        }
        return staged
    }

    private static func uniqueURL(in directory: URL, named name: String) -> URL {
        var candidate = directory.appendingPathComponent(name)
        var suffix = 2
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
            candidate = directory.appendingPathComponent(next)
            suffix += 1
        }
        return candidate
    }
}
