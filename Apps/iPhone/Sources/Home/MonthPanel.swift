import OboloCore
import SwiftUI
import UIKit

/// The month panel, asked for under Home's pill or Calendar's title.
struct MonthPanelRequest: Identifiable {
    let id = UUID()
    /// The pill, in the screen's coordinates.
    let anchor: CGRect
    let model: MonthPickerModel
    let onPick: (Date) -> Void
}

extension View {
    func monthPanel(_ request: Binding<MonthPanelRequest?>, onDismiss: @escaping () -> Void = {}) -> some View {
        phonePanel(request, anchor: \.anchor, onDismiss: onDismiss) { shown, close in
            MonthPanel(model: shown.model, onPick: { month in
                close(onAccept: { UISelectionFeedbackGenerator().selectionChanged() }) { shown.onPick(month) }
            }, onClose: { close() })
        }
    }
}

/// A year and its twelve months, in the card's style.
private struct MonthPanel: View {
    let model: MonthPickerModel
    let onPick: (Date) -> Void
    let onClose: () -> Void

    @State private var year: Int
    @AccessibilityFocusState private var isFocused: Bool
    @Environment(\.locale) private var locale

    private static let width: CGFloat = 296
    private static let target: CGFloat = 44

    init(model: MonthPickerModel, onPick: @escaping (Date) -> Void, onClose: @escaping () -> Void) {
        self.model = model
        self.onPick = onPick
        self.onClose = onClose
        _year = State(initialValue: model.openingYear)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text(verbatim: "\(year)")
                    .font(DesignSystem.font(.sansMedium, 17))
                    .monospacedDigit()
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isFocused)
                    .accessibilityIdentifier("month-panel-year")
                Spacer(minLength: 8)
                arrow("chevron.left", "Previous year", isEnabled: model.hasYear(before: year)) { year -= 1 }
                arrow("chevron.right", "Next year", isEnabled: model.hasYear(after: year)) { year += 1 }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(model.cells(year: year)) { cell($0) }
            }

            Button { onPick(model.current) } label: {
                Text("This month")
                    .phoneLabel(color: model.canReturn ? DesignSystem.Palette.ink : DesignSystem.Palette.inkDisabled)
                    .padding(.horizontal, 14)
                    .largerTextPadding()
                    .frame(minHeight: 32)
                    .overlay(Capsule().stroke(DesignSystem.Palette.line, lineWidth: 1))
                    .frame(minHeight: Self.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canReturn)
            // Verbatim: a localized key would take the label's capitals.
            .accessibilityLabel(Text(verbatim: "This month"))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(DesignSystem.Palette.bg200))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(DesignSystem.Palette.line, lineWidth: 1))
        // Between the cells is still the panel, not outside it.
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose a month")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .accessibilityIdentifier("month-panel")
        .onAppear { isFocused = true }
    }

    private func arrow(_ symbol: String, _ label: LocalizedStringKey, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isEnabled ? DesignSystem.Palette.inkMuted : DesignSystem.Palette.inkDisabled)
                .frame(width: Self.target, height: Self.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    private func cell(_ cell: MonthPickerModel.Cell) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let ink = !cell.isAvailable ? DesignSystem.Palette.inkDisabled
            : cell.isCurrent ? DesignSystem.Palette.accent
            : cell.isPicked ? DesignSystem.Palette.ink : DesignSystem.Palette.inkMuted
        return Button { onPick(cell.month) } label: {
            Text(HomeText.monthAbbreviation(cell.month, calendar: model.calendar, locale: locale))
                .phoneLabel(color: ink)
                .frame(maxWidth: .infinity)
                .largerTextPadding()
                .frame(minHeight: Self.target)
                .background(shape.fill(
                    cell.isCurrent ? DesignSystem.Palette.accentTint
                        : cell.isPicked ? DesignSystem.Palette.bg400 : DesignSystem.Palette.bg300
                ))
                .overlay(shape.strokeBorder(
                    cell.isCurrent ? DesignSystem.Palette.accent : cell.isPicked ? DesignSystem.Palette.inkMuted : .clear,
                    lineWidth: 1
                ))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!cell.isAvailable)
        .accessibilityLabel(HomeText.monthAndYear(cell.month, calendar: model.calendar, locale: locale))
        .accessibilityAddTraits(cell.isPicked ? .isSelected : [])
    }
}
