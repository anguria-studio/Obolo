import Foundation
import OboloImport
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Keeps an active email scan or file read alive for iOS's background grace period when
/// the user leaves Obolo, ending the task cleanly as soon as reading finishes or iOS
/// signals expiration. Uses zero extra entitlements.
@MainActor
final class PhoneImportBackground {
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private weak var mailImport: MailImport?

    func observe(_ mailImport: MailImport) {
        self.mailImport = mailImport
        track()
    }

    private func track() {
        guard let mailImport else { return }
        withObservationTracking {
            _ = mailImport.readsNow
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sync()
                self?.track()
            }
        }
        sync()
    }

    private func sync() {
        let reading = mailImport?.readsNow ?? false
        if reading, taskID == .invalid {
            taskID = UIApplication.shared.beginBackgroundTask(withName: "OboloImportScan") { [weak self] in
                Task { @MainActor in
                    self?.endTask()
                }
            }
        } else if !reading {
            endTask()
        }
    }

    func endTask() {
        guard taskID != .invalid else { return }
        let id = taskID
        taskID = .invalid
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
