import OboloCore
import SwiftUI
import UIKit

/// The rows of a CSV, before any is added.
struct ImportPage: View {
    let model: Library
    let file: ImportFile
    let onClose: (ImportResult?) -> Void

    @State private var preview: ImportPreview?
    @State private var selection: ImportPreviewSelection?
    @State private var createsCategories = true
    @State private var fetchesLogos = true
    @State private var isImporting = false
    @State private var problem: String?
    @State private var bottomInset: CGFloat = 0
    @Environment(\.locale) private var locale

    var body: some View {
        SettingsPage("Import CSV", onClose: close) {
            if let preview, let selection {
                VStack(alignment: .leading, spacing: 8) {
                    counts(preview, selection)
                    FormCard { ForEach(preview.rows) { row($0, selection) } }
                }
                if !selection.selectedNewCategories.isEmpty || model.canFetchLogos {
                    FormCard {
                        if !selection.selectedNewCategories.isEmpty {
                            option("Create missing categories", ImportRowFlag.newCategories(selection.selectedNewCategories), $createsCategories)
                        }
                        if model.canFetchLogos {
                            option("Fetch logos after import", "From each service’s website", $fetchesLogos)
                        }
                    }
                }
                Text(verbatim: note(preview))
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        .disabled(isImporting)
        .interactiveDismissDisabled(isImporting)
        // The rows are the library's as it is: one that changes is read against again, and the
        // ticks stay.
        .onChange(of: model.document, initial: true) { _, document in
            guard !isImporting, let read = try? model.previewImport(file.data, named: file.name) else { return }
            preview = read
            selection = ImportPreviewSelection(preview: read, document: document, selected: selection?.selected)
        }
        .alert("Obolo cannot import “\(file.name)”", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: problem ?? "")
        }
    }

    private func close() {
        onClose(nil)
    }

    // MARK: Rows

    private func counts(_ preview: ImportPreview, _ selection: ImportPreviewSelection) -> some View {
        HStack(spacing: 8) {
            (Text(verbatim: "\(preview.rows.count)").foregroundStyle(DesignSystem.Palette.ink) + Text(" found · ")
                + Text(verbatim: "\(selection.checkCount)").foregroundStyle(DesignSystem.Palette.warning) + Text(" to check · ")
                + Text(verbatim: "\(selection.errorCount)").foregroundStyle(DesignSystem.Palette.danger) + Text(" skipped"))
                .phoneLabel(size: 11)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Text(verbatim: "\(preview.rows.count) found, \(selection.checkCount) to check, \(selection.errorCount) skipped")
                )
            Spacer(minLength: 8)
            if selection.hasSelectableRows {
                let word = selection.allSelected ? "None" : "All"
                Button { selection.selectAll(!selection.allSelected) } label: {
                    Text(verbatim: word)
                        .phoneLabel(size: 11, color: DesignSystem.Palette.ink)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Select \(word.lowercased())"))
                .padding(.vertical, -14)
            }
        }
        .padding(.horizontal, 16)
    }

    private func row(_ row: ImportRow, _ selection: ImportPreviewSelection) -> some View {
        let details = selection.detailsByLine[row.lineNumber]
        let isImportable = details?.isImportable == true
        let isOn = selection.selected.contains(row.lineNumber)
        let flag = ImportRowFlag(row, isDuplicate: details?.knownSubscription != nil)
        let name = row.subscription?.name ?? "Row \(row.lineNumber)"
        let category = row.categoryName.isEmpty ? OboloCore.Category.fallbackName : row.categoryName
        let amount = row.subscription.map { Money.amount($0.price, currency: $0.currency, estimate: $0.isEstimate, locale: locale) }
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selection.setSelected(row.lineNumber, to: !isOn)
        } label: {
            HStack(spacing: 12) {
                ImportBox(isOn: isOn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name)
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.ink)
                        .phoneLineLimit()
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(DesignSystem.category(selection.categoryHue(for: row.categoryName)))
                            .frame(width: 8, height: 8)
                        (Text(verbatim: category)
                            + (selection.isNewCategory(row.categoryName) ? Text(verbatim: " · New").foregroundStyle(DesignSystem.Palette.accent) : Text(verbatim: ""))
                            + (flag.map { Text(verbatim: " · \($0.text)").foregroundStyle($0.isError ? DesignSystem.Palette.danger : DesignSystem.Palette.warning) } ?? Text(verbatim: "")))
                            .font(DesignSystem.font(.mono, 12))
                            .tracking(0.24)
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .phoneLineLimit()
                            .minimumScaleFactor(0.8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                (Text(verbatim: amount ?? "–")
                    + (row.subscription.map { Text(verbatim: $0.cycle.compactSuffix).font(DesignSystem.font(.mono, 12)).foregroundStyle(DesignSystem.Palette.inkMuted) } ?? Text(verbatim: "")))
                    .font(DesignSystem.font(.mono, 15))
                    .monospacedDigit()
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 16)
            .largerTextPadding()
            .frame(minHeight: 56)
            .opacity(!isImportable ? 0.45 : isOn ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isImportable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [name, category, flag?.text].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(amount ?? "")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("import-\(row.lineNumber)")
    }

    private func option(_ title: String, _ detail: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { SettingsLines(title: title, detail: detail) }
            .tint(DesignSystem.Palette.accent)
            .padding(.horizontal, 16)
            .frame(minHeight: 60)
    }

    private func note(_ preview: ImportPreview) -> String {
        var parts: [String] = []
        if !preview.unmatchedColumns.isEmpty {
            let noun = preview.unmatchedColumns.count == 1 ? "Ignored column" : "Ignored columns"
            parts.append("\(noun): \(preview.unmatchedColumns.joined(separator: ", ")).")
        }
        parts.append("Rows are matched to your categories by name.")
        return parts.joined(separator: " ")
    }

    // MARK: Bottom

    private var buttons: some View {
        let count = selection?.selected.count ?? 0
        return HStack(spacing: 10) {
            Button("Cancel", action: close)
                .buttonStyle(AppButtonStyle(isPrimary: false))
            Button(count > 0 ? "Import \(count)" : "Import", action: add)
                .buttonStyle(AppButtonStyle(isPrimary: true))
                .disabled(count == 0)
                .accessibilityIdentifier("import-add")
        }
        .padding(.horizontal, 16)
        .padding(.top, 24)
        .padding(.bottom, bottomInset > 0 ? 0 : 16)
        .background {
            LinearGradient(
                stops: [.init(color: DesignSystem.Palette.bg100.opacity(0), location: 0), .init(color: DesignSystem.Palette.bg100, location: 0.3)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    private func add() {
        guard let selected = selection?.selected, !selected.isEmpty, !isImporting else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let result = try await model.importCSV(file.data, selected: selected, createMissingCategories: createsCategories)
                // Not this page's: it is closing.
                if model.canFetchLogos && fetchesLogos { Task { [model] in await model.fetchMissingLogos() } }
                onClose(result)
            } catch {
                problem = DataPage.words(error)
            }
        }
    }
}

/// A row's tick.
private struct ImportBox: View {
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        shape
            .fill(isOn ? DesignSystem.Palette.accent : .clear)
            .strokeBorder(isOn ? .clear : DesignSystem.Palette.lineStrong, lineWidth: 1)
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(DesignSystem.Palette.accentInk)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}
