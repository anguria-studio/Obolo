import OboloCore
import OboloImport
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Top-level Import modal sheet coordinating Start, Email account setup, App Store screenshots,
/// Reading, Results, Row detail, and nested prefilled Add / Edit / Detail sheets.
struct PhoneImportSheet: View {
    let model: PhoneLibrary

    @State private var showsAppStore = false
    @State private var picksFiles = false
    @Environment(\.dismiss) private var dismiss

    private var mailImport: MailImport { model.mailImport }
    private var router: PhoneImportRouter { model.importRouter }

    private var allowedFileTypes: [UTType] {
        mailImport.finder.modelAvailable
            ? PhoneImportStaging.fullFileTypes
            : PhoneImportStaging.fallbackFileTypes
    }

    var body: some View {
        Group {
            if showsAppStore {
                PhoneAppStoreImportView(
                    model: model,
                    onBack: { showsAppStore = false },
                    onPickedScreenshots: { urls in
                        showsAppStore = false
                        mailImport.readFiles(urls)
                    }
                )
            } else {
                switch mailImport.page {
                case .start:
                    PhoneImportStartView(
                        model: model,
                        onAppStore: { showsAppStore = true },
                        onChooseFiles: { picksFiles = true },
                        onClose: { dismiss() }
                    )
                case .account:
                    PhoneEmailAccountView(model: model)
                case .results:
                    if mailImport.finder.phase == .scanning {
                        PhoneImportReadingView(
                            model: model,
                            onClose: { dismiss() }
                        )
                    } else {
                        PhoneImportResultsView(
                            model: model,
                            onAddFiles: { picksFiles = true },
                            onAppStoreScreenshots: { showsAppStore = true },
                            onClose: { dismiss() }
                        )
                    }
                }
            }
        }
        .phoneSheet()
        .fileImporter(
            isPresented: $picksFiles,
            allowedContentTypes: allowedFileTypes,
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            let staged = PhoneImportStaging.stage(urls: urls)
            guard !staged.isEmpty else { return }
            mailImport.readFiles(staged)
        }
        .sheet(
            item: Binding(get: { router.modal }, set: { router.modal = $0 }),
            onDismiss: {
                mailImport.sheetChanged(to: router.activeFormSheetID)
                if router.triggerPendingAddedFeedback() {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        ) { modal in
            switch modal.kind {
            case .add(let prefill):
                SubscriptionFormSheet(
                    model: model,
                    original: nil,
                    draft: model.newDraft(prefill: prefill),
                    prefill: prefill,
                    onSaved: { saved in
                        mailImport.sheetSaved(saved, sheetID: modal.id, model: model)
                        let candidateID = mailImport.added.first(where: { $0.value == saved.id })?.key
                        router.recordAdded(candidateID: candidateID, subscriptionID: saved.id)
                    }
                )
            case .edit(let existing, let prefill):
                SubscriptionFormSheet(
                    model: model,
                    original: existing,
                    draft: model.editDraft(existing, prefill: prefill),
                    prefill: prefill,
                    onSaved: { saved in
                        mailImport.sheetSaved(saved, sheetID: modal.id, model: model)
                    }
                )
            case .detail(let id):
                DetailSheet(model: model, id: id) {
                    router.dismissModal()
                }
            }
        }
        .onAppear {
            mailImport.startServiceLogos(model)
            mailImport.importShown(windowActive: true)
            mailImport.fetchLogos(model)
            drainPendingSharedFiles()
        }
        .onDisappear {
            mailImport.importHidden()
        }
        .onChange(of: mailImport.finder.candidates.count) { _, _ in
            mailImport.fetchLogos(model)
        }
        .onChange(of: mailImport.finder.phase) { _, phase in
            mailImport.fetchLogos(model)
            if phase != .scanning {
                drainPendingSharedFiles()
            }
        }
    }

    private func drainPendingSharedFiles() {
        guard mailImport.canChooseFiles, !router.pendingSharedURLs.isEmpty else { return }
        let urls = router.pendingSharedURLs
        router.pendingSharedURLs = []
        mailImport.readFiles(urls)
    }
}
