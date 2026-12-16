import OboloCore
import OboloImport
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Top-level Import modal sheet coordinating Start, Email account setup, App Store screenshots,
/// Reading, Results, Row detail, and nested prefilled Add / Edit / Detail sheets.
struct PhoneImportSheet: View {
    let model: PhoneLibrary

    @State private var showsAppStore = false
    @State private var picksFiles = false
    @State private var picksPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @Environment(\.dismiss) private var dismiss

    private var mailImport: MailImport { model.mailImport }
    private var router: PhoneImportRouter { model.importRouter }

    private var allowedFileTypes: [UTType] {
        mailImport.finder.modelAvailable
            ? PhoneImportStaging.fullFileTypes
            : PhoneImportStaging.fallbackFileTypes
    }

    private var photoFilter: PHPickerFilter {
        mailImport.finder.modelAvailable ? .images : .screenshots
    }

    var body: some View {
        Group {
            if let file = router.csvFile {
                ImportPage(model: model, file: file) { result in
                    if result != nil, router.pendingCSVs.isEmpty, router.pendingSharedURLs.isEmpty {
                        dismiss()
                    } else {
                        router.csvFile = nil
                        model.drainPendingImportFiles()
                    }
                }
                .id(file.id)
            } else if showsAppStore {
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
                        onChoosePhotos: { picksPhotos = true },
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
                            onAddPhotos: { picksPhotos = true },
                            onAppStoreScreenshots: { showsAppStore = true },
                            onClose: { dismiss() }
                        )
                        .onAppear { model.importResultsViewed() }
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
            model.handleSharedImportURLs(staged)
        }
        .alert("Import CSV", isPresented: Binding(
            get: { router.csvError != nil },
            set: { presented in
                if !presented {
                    router.csvError = nil
                    model.drainPendingImportFiles()
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: router.csvError ?? "")
        }
        .photosPicker(
            isPresented: $picksPhotos,
            selection: $pickedPhotos,
            maxSelectionCount: 20,
            matching: photoFilter,
            photoLibrary: .shared()
        )
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            Task {
                let staged = await PhoneImportStaging.stage(photoItems: items, prefix: "Photo")
                guard !staged.isEmpty else { return }
                mailImport.readFiles(staged)
            }
        }
        .sheet(
            item: Binding(get: { router.modal }, set: { router.modal = $0 }),
            onDismiss: {
                mailImport.sheetChanged(to: router.activeFormSheetID)
                model.drainPendingImportFiles()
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
            mailImport.fetchLogos(model)
            model.drainPendingImportFiles()
        }
        .onChange(of: mailImport.finder.candidates.count) { _, _ in
            mailImport.fetchLogos(model)
        }
        .onChange(of: mailImport.finder.phase) { _, phase in
            mailImport.fetchLogos(model)
            if phase == .scanning {
                router.viewedEmptyResults = false
            } else {
                model.drainPendingImportFiles()
            }
        }
    }
}
