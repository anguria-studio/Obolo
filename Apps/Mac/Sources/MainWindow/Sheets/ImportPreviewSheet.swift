import SwiftUI
import OboloCore

/// Lets the user review CSV rows before importing them.
///
/// `CSVImporter` splits import into a pure `preview` and an `apply`, and this is the gap
/// between them: every row the file produced, what the app made of it, and what it could
/// not. Nothing here writes to the document until Import is pressed.
///
/// Drawn like New subscription: 580 × 600 over the dimmed window, 24pt corners, a 52pt
/// header with the file's name, and a footer that says what Import will do. Each row has
/// its own checkbox. A row with an error is never imported (its box is off and
/// disabled); a row that looks like one already in Obolo starts unticked; everything
/// else starts ticked. Row-level problems never abort an import: a bad line must not
/// cost the user the other forty.
struct ImportPreviewSheet: View {
    let preview: ImportPreview
    let model: AppModel
    let sheetID: WindowSheet.ID

    @State private var selection: ImportPreviewSelection?
    /// On by default: the alternative is a pile of subscriptions in "Other", which is a
    /// worse default than a few new categories the user can rename.
    @State private var createMissingCategories = true
    /// On by default: a freshly imported list of letters is exactly the moment a logo is
    /// worth having. It runs after the import lands, and only while Fetch logos is on for
    /// this Mac: otherwise the row shows off and cannot be turned on.
    @State private var fetchLogosAfterImport = true
    @FocusState private var closeFocused: Bool

    private var currency: String { model.document.settings.baseCurrency }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let selection {
                ScrollView(.vertical) {
                    VStack(spacing: 8) {
                        rowsCard(selection)
                        optionsCard(selection)
                        note
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.automatic)
                .focusSection()
                footer(selection)
            } else {
                Spacer()
            }
        }
        .frame(width: 580, height: 600)
        .background(DS.Palette.bg100)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(DS.Palette.lineStrong, lineWidth: DS.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Import CSV")
        .onChange(of: preview, initial: true) { _, preview in
            selection = ImportPreviewSelection(preview: preview, document: model.document)
        }
        .onChange(of: model.document) { _, document in
            selection = ImportPreviewSelection(preview: preview, document: document, selected: selection?.selected)
        }
        .onAppear { Task { @MainActor in closeFocused = true } }
    }

    // MARK: - Header and footer

    private var header: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Import CSV")
                    .dsStyle(.heading)
                    .foregroundStyle(DS.Palette.ink)
                if let name = preview.sourceName {
                    Text(name)
                        .font(DSFonts.font(DSFonts.monoRegular, size: 13))
                        .foregroundStyle(DS.Palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark")
            }
            .buttonStyle(DSIconButtonStyle(size: 30))
            .dsFocusRing(Circle())
            .focused($closeFocused)
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .frame(height: 52)
    }

    private func footer(_ selection: ImportPreviewSelection) -> some View {
        let count = selection.selected.count
        return HStack(spacing: 10) {
            Text("\(Text.ink("\(count)")) to import · \(Text.ink(MoneyFormatting.amount(selection.selectedMonthly, currency: currency))) / mo")
                .dsLabel()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Cancel", action: close)
                .buttonStyle(DSSecondaryButtonStyle())
                .dsFocusRing(Capsule())

            Button(count > 0 ? "Import \(count)" : "Import") { importSelected(selection.selected) }
                .buttonStyle(DSPrimaryButtonStyle())
                .dsFocusRing(Capsule())
                .keyboardShortcut(.defaultAction)
                .disabled(count == 0)
        }
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .frame(height: 60)
        .overlay(alignment: .top) { Rectangle().fill(DS.Palette.line).frame(height: DS.hairline) }
    }

    // MARK: - Rows

    private func rowsCard(_ selection: ImportPreviewSelection) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            rowsHeader(selection)
                .padding(.bottom, 10)
            if preview.isEmpty {
                Text("That file has a header row, but no rows to import.")
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(DS.Palette.line).frame(height: DS.hairline) }
            } else {
                ForEach(preview.rows) { row in
                    rowView(row, selection: selection)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .importCard()
    }

    private func rowsHeader(_ selection: ImportPreviewSelection) -> some View {
        HStack(spacing: 10) {
            Toggle("Select all", isOn: Binding(
                get: { selection.allSelected },
                set: { selection.selectAll($0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!selection.hasSelectableRows)

            Text("\(Text.ink("\(preview.rows.count)")) found · \(Text("\(selection.checkCount)").foregroundStyle(DS.Palette.warning)) to check · \(Text("\(selection.errorCount)").foregroundStyle(DS.Palette.danger)) skipped")
                .dsLabel()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("/ month")
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkDisabled)
        }
    }

    private func rowView(_ row: ImportRow, selection: ImportPreviewSelection) -> some View {
        let isOn = selection.selected.contains(row.lineNumber)
        let details = selection.detailsByLine[row.lineNumber]
        let isImportable = details?.isImportable == true
        let flag = ImportRowFlag(row, isDuplicate: details?.knownSubscription != nil)
        return HStack(spacing: 10) {
            Toggle(row.subscription?.name ?? "Row \(row.lineNumber)", isOn: Binding(
                get: { selection.selected.contains(row.lineNumber) },
                set: { selection.setSelected(row.lineNumber, to: $0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!isImportable)

            icon(row, known: details?.knownSubscription)

            VStack(alignment: .leading, spacing: 0) {
                Text(row.subscription?.name ?? "Row \(row.lineNumber)")
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    CategoryMarker(color: DS.category(selection.categoryHue(for: row.categoryName)), size: 7)
                    Text(categoryName(row))
                    if selection.isNewCategory(row.categoryName) {
                        Text("· New").foregroundStyle(DS.Palette.accent)
                    }
                    if let flag {
                        Text("· \(flag.text)")
                            .foregroundStyle(flag.isError ? DS.Palette.danger : DS.Palette.warning)
                    }
                }
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            amount(row)
                .frame(width: 130, alignment: .trailing)

            Text(details?.monthly.map { MoneyFormatting.amount($0, currency: currency) } ?? "–")
                .font(DSFonts.font(DSFonts.monoRegular, size: 13))
                .foregroundStyle(DS.Palette.inkMuted)
                .lineLimit(1)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 40)
        .opacity(!isImportable ? 0.45 : isOn ? 1 : 0.55)
        .overlay(alignment: .top) { Rectangle().fill(DS.Palette.line).frame(height: DS.hairline) }
        .help(row.issues.map(\.message).joined(separator: "\n"))
    }

    /// The logo when the subscription is already known, else a calm initials square.
    @ViewBuilder
    private func icon(_ row: ImportRow, known: Subscription?) -> some View {
        if let known, known.icon.imageFilename != nil {
            IconInitial(subscription: known, size: 22)
        } else {
            Text(initials(row.subscription?.name ?? "?"))
                .font(DSFonts.font(DSFonts.monoMedium, size: 9))
                .foregroundStyle(DS.Palette.inkMuted)
                .frame(width: 22, height: 22)
                .background(SubscriptionIcon.shape(size: 22).fill(DS.Palette.bg300))
                .overlay(SubscriptionIcon.shape(size: 22).strokeBorder(DS.Palette.line, lineWidth: DS.hairline))
        }
    }

    private func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" }).prefix(2)
        let letters = words.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters
    }

    /// "14,99 €" with "/mo" after it in 11pt `inkDisabled`.
    @ViewBuilder
    private func amount(_ row: ImportRow) -> some View {
        if let subscription = row.subscription {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(MoneyFormatting.amount(subscription.price, currency: subscription.currency, estimate: subscription.isEstimate))
                    .dsStyle(.data)
                    .foregroundStyle(DS.Palette.ink)
                Text(subscription.cycle.compactSuffix)
                    .font(DSFonts.font(DSFonts.monoRegular, size: 11))
                    .foregroundStyle(DS.Palette.inkDisabled)
            }
            .lineLimit(1)
        } else {
            Text("–").dsStyle(.data).foregroundStyle(DS.Palette.ink)
        }
    }

    // MARK: - Categories

    private func categoryName(_ row: ImportRow) -> String {
        row.categoryName.isEmpty ? OboloCore.Category.fallbackName : row.categoryName
    }

    // MARK: - Options

    private func optionsCard(_ selection: ImportPreviewSelection) -> some View {
        VStack(spacing: 0) {
            if !selection.selectedNewCategories.isEmpty {
                optionRow(
                    "Create missing categories",
                    newCategoriesDescription(selection.selectedNewCategories, selectedCount: selection.selected.count),
                    isOn: $createMissingCategories
                )
                Rectangle().fill(DS.Palette.line).frame(height: DS.hairline)
            }
            if model.canFetchLogos {
                optionRow(
                    "Fetch logos after import",
                    "Obolo connects once to each service's website.",
                    isOn: $fetchLogosAfterImport
                )
            } else {
                optionRow(
                    "Fetch logos after import",
                    "Logo fetching is off. Turn it on in Settings › General.",
                    isOn: .constant(false)
                )
                .disabled(true)
            }
        }
        .padding(.horizontal, 18)
        .importCard()
    }

    /// "Mobile is new; the other rows match your categories."
    private func newCategoriesDescription(_ names: [String], selectedCount: Int) -> String {
        let rest = selectedCount > names.count ? "; the other rows match your categories." : "."
        return "\(ImportRowFlag.newCategories(names))\(rest)"
    }

    private func optionRow(_ title: String, _ description: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(DS.Palette.ink)
                Text(description)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: isOn)
                .dsSwitch()
                .controlSize(.small)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 52)
    }

    private var note: some View {
        var parts: [String] = []
        if !preview.unmatchedColumns.isEmpty {
            let noun = preview.unmatchedColumns.count == 1 ? "Ignored column" : "Ignored columns"
            parts.append("\(noun): \(preview.unmatchedColumns.joined(separator: ", ")).")
        }
        parts.append("Rows are matched to your categories by name.")
        return Text(parts.joined(separator: " "))
            .font(DSFonts.font(DSFonts.sansRegular, size: 12))
            .foregroundStyle(DS.Palette.inkDisabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 2)
            .padding(.bottom, 4)
    }

    // MARK: - Import

    private func importSelected(_ selected: Set<Int>) {
        guard model.activeSheet?.id == sheetID, !selected.isEmpty else { return }
        _ = model.importCSV(preview.keeping(selected), createMissingCategories: createMissingCategories)
        // Detached from this view on purpose: the sheet is closing, and the pass reports
        // its progress through the model.
        if fetchLogosAfterImport, model.canFetchLogos {
            Task { await model.fetchMissingLogos() }
        }
        close()
    }

    private func close() {
        model.dismissSheet(sheetID)
    }
}

private extension View {
    /// A card in the sheet: `bg200`, 1pt `line`, 18pt corners (`DS.panelShape`).
    func importCard() -> some View {
        dsCard(border: DS.hairline)
    }
}
