import OboloCore
import SwiftUI
import UIKit

/// A group of rows, with a line between each two.
struct FormCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    row.overlay(alignment: .top) {
                        if row.id != rows.first?.id { Rectangle().fill(DesignSystem.Palette.line).frame(height: 1) }
                    }
                }
            }
        }
        .phoneCard()
    }
}

extension View {
    /// A row's place in a card.
    func formRow() -> some View {
        padding(.horizontal, 16).largerTextPadding().frame(minHeight: 50)
    }
}

extension View {
    /// The row to fill in.
    func formMark(_ isOn: Bool) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(DesignSystem.Palette.warning.opacity(0.08))
                .strokeBorder(DesignSystem.Palette.warning.opacity(0.45), lineWidth: 1)
                .padding(1)
                .opacity(isOn ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .animation(.easeOut(duration: 0.15), value: isOn)
    }
}

/// A label and its field.
struct FormRow<Field: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let field: Field
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ label: LocalizedStringKey, @ViewBuilder field: () -> Field) {
        self.label = label
        self.field = field()
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(label)
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .phoneFixedSize()
                .accessibilityHidden(true)
            field
        }
        .formRow()
    }
}

/// A row whose whole width opens a panel.
struct FormButtonRow<Leading: View>: View {
    let label: String
    let value: String
    var isMono = false
    var isEmpty = false
    /// It is what is missing: its empty value is a warning.
    var isMarked = false
    /// Its wheels are open under it; `nil` where it opens something else.
    var isOpen: Bool?
    let onFrame: (CGRect) -> Void
    let action: () -> Void
    let trailing: Leading

    init(
        _ label: String, value: String, isMono: Bool = false, isEmpty: Bool = false, isMarked: Bool = false, isOpen: Bool? = nil,
        onFrame: @escaping (CGRect) -> Void = { _ in }, action: @escaping () -> Void, @ViewBuilder trailing: () -> Leading
    ) {
        self.label = label
        self.value = value
        self.isMono = isMono
        self.isEmpty = isEmpty
        self.isMarked = isMarked
        self.isOpen = isOpen
        self.onFrame = onFrame
        self.action = action
        self.trailing = trailing()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: label)
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .phoneFixedSize()
                Spacer(minLength: 8)
                trailing
                Text(verbatim: value)
                    .font(DesignSystem.font(isMono ? .mono : .sans, 15))
                    .foregroundStyle(isOpen == true ? DesignSystem.Palette.accent : isMarked ? DesignSystem.Palette.warning : isEmpty ? DesignSystem.Palette.inkDisabled : DesignSystem.Palette.ink)
                    .multilineTextAlignment(.trailing)
                    .phoneLineLimit()
                Image(systemName: "chevron.down")
                    .phoneSymbol(11)
                    .foregroundStyle(isOpen == true ? DesignSystem.Palette.accent : DesignSystem.Palette.inkMuted)
                    .rotationEffect(.degrees(isOpen == true ? 180 : 0))
                    .frame(minWidth: 16)
                    .padding(.leading, 4)
            }
            .formRow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrame($0) }
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(value)
        .accessibilityHint(Text(verbatim: isOpen.map { $0 ? "Collapses" : "Expands" } ?? ""))
        .accessibilityIdentifier("form-\(label)")
    }
}

extension FormButtonRow where Leading == EmptyView {
    init(
        _ label: String, value: String, isMono: Bool = false, isEmpty: Bool = false, isMarked: Bool = false, isOpen: Bool? = nil,
        onFrame: @escaping (CGRect) -> Void = { _ in }, action: @escaping () -> Void
    ) {
        self.init(label, value: value, isMono: isMono, isEmpty: isEmpty, isMarked: isMarked, isOpen: isOpen, onFrame: onFrame, action: action) { EmptyView() }
    }
}

/// A field at the row's far end.
struct FormTextField: View {
    @Binding var text: String
    let prompt: String
    let face: DesignSystem.Face
    var axis: Axis = .horizontal
    var promptColor = DesignSystem.Palette.inkDisabled

    var body: some View {
        TextField("", text: $text, prompt: Text(verbatim: prompt).foregroundStyle(promptColor), axis: axis)
            .font(DesignSystem.font(face, 15))
            .foregroundStyle(DesignSystem.Palette.ink)
            .tint(DesignSystem.Palette.accent)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: .infinity, minHeight: axis == .horizontal ? 44 : 22, alignment: .trailing)
    }
}

/// A small switch between a few words.
struct FormSegments<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    let selection: Value
    let label: String
    var height: CGFloat = 28
    let onSelect: (Value) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    init(options: [(Value, String)], selection: Value, label: String, height: CGFloat = 28, onSelect: @escaping (Value) -> Void) {
        self.options = options.map { (value: $0.0, title: $0.1) }
        self.selection = selection
        self.label = label
        self.height = height
        self.onSelect = onSelect
    }

    var body: some View {
        // Its words are labels: they grow, and the pill with them, up to the labels' cap.
        let height = TextScale.scaled(self.height, .caption2, at: textSize, upTo: TextScale.labelCap)
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button {
                    guard !isOn else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    onSelect(option.value)
                } label: {
                    Text(verbatim: option.title)
                        .font(DesignSystem.font(.monoMedium, 10.5))
                        .tracking(0.42)
                        .textCase(.uppercase)
                        .foregroundStyle(isOn ? DesignSystem.Palette.ink : DesignSystem.Palette.inkMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                        .background { if isOn { SegmentOn() } }
                        .frame(height: max(44, height + 16))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: option.title))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .background {
            Capsule().fill(DesignSystem.Palette.segmentTrack)
                .overlay(Capsule().strokeBorder(DesignSystem.Palette.segmentTrackEdge, lineWidth: 1))
                .frame(height: height + 6)
        }
        .dynamicTypeSize(...TextScale.labelCap)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// A secondary mono pill: + ADD, TODAY, FETCH.
struct FormPillStyle: ButtonStyle {
    var height: CGFloat = 32
    var isPrimary = false
    var isDestructive = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var textSize

    func makeBody(configuration: Configuration) -> some View {
        // A label: it grows with its words, up to the labels' cap.
        let height = TextScale.scaled(self.height, .caption, at: textSize, upTo: TextScale.labelCap)
        return configuration.label
            .phoneLabel(color: isPrimary ? DesignSystem.Palette.accentInk : isDestructive ? DesignSystem.Palette.danger : DesignSystem.Palette.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(Capsule().fill(isPrimary ? DesignSystem.Palette.accent : .clear))
            .overlay(Capsule().strokeBorder(isPrimary ? .clear : isDestructive ? DesignSystem.Palette.danger : DesignSystem.Palette.lineStrong, lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
            .frame(height: max(44, height + 12))
            .contentShape(Rectangle())
    }
}

/// Add and Save.
struct FormSaveStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var textSize

    func makeBody(configuration: Configuration) -> some View {
        // On the sheet's top row, beside 40 pt circles: it grows only as far as the labels.
        configuration.label
            .font(DesignSystem.font(.sansMedium, 15))
            .lineLimit(1)
            .foregroundStyle(DesignSystem.Palette.accentInk)
            .padding(.horizontal, 18)
            .frame(height: TextScale.scaled(40, .subheadline, at: textSize, upTo: TextScale.labelCap))
            .dynamicTypeSize(...TextScale.labelCap)
            .background(Capsule().fill(DesignSystem.Palette.accent))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

/// The large amount, typed in place, with its currency and its period after it.
struct FormAmount: View {
    @Binding var text: String
    let symbol: String
    let placeholder: String
    let period: String
    let label: String
    let currency: String
    var focus: FocusState<SubscriptionFormSheet.Field?>.Binding
    let onCurrency: () -> Void
    let onFrame: (CGRect) -> Void

    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var textSize

    /// A big figure: the line grows with Larger Text up to the figures' cap.
    private var grown: CGFloat { TextScale.scaled(1, .largeTitle, at: textSize, upTo: TextScale.figureCap) }

    var body: some View {
        let size = fontSize
        let grown = grown
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            TextField("", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(DesignSystem.Palette.inkDisabled))
                .font(DesignSystem.fixedFont(.sans, size))
                .tracking(-0.025 * size)
                .monospacedDigit()
                .foregroundStyle(DesignSystem.Palette.ink)
                .tint(DesignSystem.Palette.accent)
                .keyboardType(.decimalPad)
                .fixedSize()
                .focused(focus, equals: .amount)
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityIdentifier("form-amount")
            Button(action: onCurrency) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: symbol).font(DesignSystem.fixedFont(.sans, 28 * grown))
                    Image(systemName: "chevron.down").font(.system(size: 11 * grown))
                }
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrame($0) }
                .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(Text(verbatim: "Currency, \(currency)"))
            .accessibilityIdentifier("form-currency")
            Text(verbatim: period)
                .font(DesignSystem.fixedFont(.mono, 15 * grown))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .fixedSize()
        }
        .frame(height: 64 * grown)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// 60 pt (grown with Larger Text), or what lets the number, its symbol and its period
    /// share the line.
    private var fontSize: CGFloat {
        func measured(_ text: String, _ face: DesignSystem.Face, _ size: CGFloat) -> CGFloat {
            let font = UIFont(name: face.rawValue, size: size) ?? .systemFont(ofSize: size)
            return (text as NSString).size(withAttributes: [.font: font]).width
        }
        let grown = grown
        let full = 60 * grown
        guard width > 0 else { return full }
        let number = measured(text.isEmpty ? placeholder : text, .sans, full)
        let room = width - measured(symbol, .sans, 28 * grown) - 15 * grown - measured(period, .mono, 15 * grown) - 24
        return number > room ? max(20, full * room / number) : full
    }
}

extension View {
    /// Asks before a sheet that holds unsaved work is swiped away.
    func sheetDismissal(isBlocked: Bool, onPresented: @escaping () -> Void, onAttempt: @escaping () -> Void) -> some View {
        background(SheetDismissal(isBlocked: isBlocked, onPresented: onPresented, onAttempt: onAttempt))
            .interactiveDismissDisabled(isBlocked)
    }
}

/// Hears a swipe that a blocked sheet turned down. The sheet's own delegate still gets
/// everything else.
private struct SheetDismissal: UIViewControllerRepresentable {
    let isBlocked: Bool
    let onPresented: () -> Void
    let onAttempt: () -> Void

    func makeCoordinator() -> Delegate { Delegate() }

    func makeUIViewController(context: Context) -> Probe { Probe(delegate: context.coordinator) }

    func updateUIViewController(_ probe: Probe, context: Context) {
        context.coordinator.isBlocked = isBlocked
        context.coordinator.onPresented = onPresented
        context.coordinator.onAttempt = onAttempt
    }

    final class Probe: UIViewController {
        private let delegate: Delegate

        init(delegate: Delegate) {
            self.delegate = delegate
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            delegate.onPresented()
            var top: UIViewController = self
            while let parent = top.parent { top = parent }
            guard let presentation = top.presentationController, presentation.delegate !== delegate else { return }
            delegate.original = presentation.delegate
            presentation.delegate = delegate
        }
    }

    final class Delegate: NSObject, UIAdaptivePresentationControllerDelegate {
        var isBlocked = false
        var onPresented: () -> Void = {}
        var onAttempt: () -> Void = {}
        weak var original: (any UIAdaptivePresentationControllerDelegate)?

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            isBlocked ? false : original?.presentationControllerShouldDismiss?(presentationController) ?? true
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            original?.presentationControllerDidAttemptToDismiss?(presentationController)
            if isBlocked { onAttempt() }
        }

        func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
            original?.presentationControllerWillDismiss?(presentationController)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            original?.presentationControllerDidDismiss?(presentationController)
        }

        func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
            original?.adaptivePresentationStyle?(for: controller, traitCollection: traitCollection) ?? controller.presentationStyle
        }
    }
}
