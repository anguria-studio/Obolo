import OboloImport
import PhotosUI
import SwiftUI

/// Import › App Store (Screens 77, 78 & 79): 3-step guided screenshot flow that deep-links
/// into iOS Subscriptions, flips Step 1 to `✓` when returning to Obolo, and opens a
/// screenshots-only `PhotosPicker` (requiring zero Photo Library usage permission).
struct AppStoreImportView: View {
    let model: Library
    let onBack: () -> Void
    let onPickedScreenshots: ([URL]) -> Void

    @State private var openedSubscriptions = false
    @State private var returnedFromSubscriptions = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var isLoadingPhotos = false

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private var step3Leads: Bool { returnedFromSubscriptions }

    var body: some View {
        VStack(spacing: 0) {
            ImportSheetHeader("App Store", isBack: true, onLeading: onBack)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(verbatim: "Obolo can’t see the subscriptions you pay for through Apple. A screenshot of the list is how they get in.")
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineSpacing(3)
                        .padding(.horizontal, 4)

                    FormCard {
                        stepOne
                        stepTwo
                        stepThree
                    }

                    Text(verbatim: "The text is read on this iPhone. Only subscriptions that renew are suggested: Obolo stops at Inactive, so expired ones are skipped. A screenshot from Google Play works too.")
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .lineSpacing(2)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .background(DesignSystem.Palette.bg100)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, openedSubscriptions {
                withAnimation(.easeOut(duration: 0.2)) {
                    returnedFromSubscriptions = true
                }
            }
        }
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadScreenshots(items) }
        }
    }

    private var stepOne: some View {
        HStack(alignment: .top, spacing: 12) {
            ImportStepBadge(number: 1, isDone: returnedFromSubscriptions)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Open your subscriptions")
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                Text(verbatim: "The App Store’s list of everything you pay for through Apple.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)

                Button {
                    openedSubscriptions = true
                    openURL(ImportStaging.appStoreSubscriptionsURL)
                } label: {
                    let isLead = !step3Leads
                    HStack(spacing: 5) {
                        Text(verbatim: "Open Subscriptions")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(isLead ? DesignSystem.Palette.accentInk : DesignSystem.Palette.ink)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(Capsule().fill(isLead ? DesignSystem.Palette.accent : .clear))
                    .overlay(Capsule().strokeBorder(isLead ? .clear : DesignSystem.Palette.lineStrong, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .accessibilityIdentifier("import-open-app-store")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var stepTwo: some View {
        HStack(alignment: .top, spacing: 12) {
            ImportStepBadge(number: 2, isDone: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Take a screenshot")
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                Text(verbatim: "Side button and volume up together. If the list is longer, scroll and take another.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var stepThree: some View {
        let leads = step3Leads
        let loading = isLoadingPhotos
        return HStack(alignment: .top, spacing: 12) {
            ImportStepBadge(number: 3, isDone: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Choose them here")
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                Text(verbatim: "Only screenshots show, newest first. Pick one or several.")
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)

                PhotosPicker(
                    selection: $pickedItems,
                    maxSelectionCount: 20,
                    matching: .screenshots,
                    photoLibrary: .shared()
                ) {
                    HStack(spacing: 8) {
                        if loading {
                            ProgressView()
                                .tint(leads ? DesignSystem.Palette.accentInk : DesignSystem.Palette.ink)
                        }
                        Text(verbatim: loading ? "Opening screenshots…" : "Choose screenshots")
                    }
                    .font(DesignSystem.font(.sansMedium, 15))
                    .foregroundStyle(leads ? DesignSystem.Palette.accentInk : DesignSystem.Palette.ink)
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(Capsule().fill(leads ? DesignSystem.Palette.accent : .clear))
                    .overlay(Capsule().strokeBorder(leads ? .clear : DesignSystem.Palette.lineStrong, lineWidth: 1))
                }
                .disabled(loading || !model.mailImport.canChooseFiles)
                .padding(.top, 8)
                .accessibilityIdentifier("import-choose-screenshots")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func loadScreenshots(_ items: [PhotosPickerItem]) async {
        isLoadingPhotos = true
        defer {
            isLoadingPhotos = false
            pickedItems = []
        }
        let urls = await ImportStaging.stage(photoItems: items, prefix: "Screenshot")
        guard !urls.isEmpty else { return }
        onPickedScreenshots(urls)
    }
}
