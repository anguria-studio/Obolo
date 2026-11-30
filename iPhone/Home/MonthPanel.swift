import OboloCore
import SwiftUI
import UIKit

/// Home asked for the month panel under its pill.
struct MonthPanelRequest: Identifiable {
    let id = UUID()
    /// The pill, in the screen's coordinates.
    let anchor: CGRect
    let model: MonthPickerModel
    let onPick: (Date) -> Void
}

extension View {
    /// Shows the month panel over everything, the tab bar included. It is a presentation
    /// of its own, so that behind it nothing can be touched or read by VoiceOver; the
    /// presentation itself does not move, and the panel inside plays its own short one.
    func monthPanel(_ request: Binding<MonthPanelRequest?>) -> some View {
        fullScreenCover(item: request) { shown in
            MonthPanelLayer(request: shown) {
                MonthPanelRequest.withoutAnimation { request.wrappedValue = nil }
            }
            .presentationBackground(.clear)
            .preferredColorScheme(.dark)
        }
    }
}

extension MonthPanelRequest {
    @MainActor
    static func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

/// A scrim whose tap only closes the panel, and the panel under the pill, aligned with
/// its leading edge.
struct MonthPanelLayer: View {
    let request: MonthPanelRequest
    let onClosed: () -> Void

    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let animation = Animation.easeOut(duration: 0.14)

    var body: some View {
        ZStack(alignment: .topLeading) {
            PhoneDS.Palette.bg000.opacity(0.5)
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .accessibilityHidden(true)

            MonthPanel(model: request.model, onPick: { month in
                UISelectionFeedbackGenerator().selectionChanged()
                request.onPick(month)
                close()
            }, onClose: close)
                .offset(y: isShown || reduceMotion ? 0 : 6)
                .padding(.leading, request.anchor.minX)
                .padding(.top, request.anchor.maxY + 8)
        }
        .opacity(isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .onAppear { withAnimation(Self.animation) { isShown = true } }
    }

    private func close() {
        guard isShown else { return }
        withAnimation(Self.animation) { isShown = false } completion: { onClosed() }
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
                    .font(PhoneDS.font(.sansMedium, 17))
                    .monospacedDigit()
                    .foregroundStyle(PhoneDS.Palette.ink)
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
                    .phoneLabel(color: model.canReturn ? PhoneDS.Palette.ink : PhoneDS.Palette.inkDisabled)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .overlay(Capsule().stroke(PhoneDS.Palette.line, lineWidth: 1))
                    .frame(height: Self.target)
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
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(PhoneDS.Palette.bg200))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(PhoneDS.Palette.line, lineWidth: 1))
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
                .foregroundStyle(isEnabled ? PhoneDS.Palette.inkMuted : PhoneDS.Palette.inkDisabled)
                .frame(width: Self.target, height: Self.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    private func cell(_ cell: MonthPickerModel.Cell) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let ink = !cell.isAvailable ? PhoneDS.Palette.inkDisabled
            : cell.isCurrent ? PhoneDS.Palette.accent
            : cell.isPicked ? PhoneDS.Palette.ink : PhoneDS.Palette.inkMuted
        return Button { onPick(cell.month) } label: {
            Text(HomeText.monthAbbreviation(cell.month, calendar: model.calendar, locale: locale))
                .phoneLabel(color: ink)
                .frame(maxWidth: .infinity)
                .frame(height: Self.target)
                .background(shape.fill(
                    cell.isCurrent ? PhoneDS.Palette.accentTint
                        : cell.isPicked ? PhoneDS.Palette.bg400 : PhoneDS.Palette.bg300
                ))
                .overlay(shape.strokeBorder(
                    cell.isCurrent ? PhoneDS.Palette.accent : cell.isPicked ? PhoneDS.Palette.inkMuted : .clear,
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
