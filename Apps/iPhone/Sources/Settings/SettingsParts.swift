import SwiftUI
import UIKit

/// A page of Settings: its round button, its title and its sections.
struct SettingsPage<Trailing: View, Content: View>: View {
    let title: LocalizedStringKey
    /// The first page closes the sheet; the others go back.
    let onClose: (() -> Void)?
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(DesignSystem.font(.sansMedium, 17))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings-title")
                HStack {
                    CircleButton(symbol: onClose == nil ? "chevron.left" : "xmark", label: onClose == nil ? "Back" : "Close") {
                        if let onClose { onClose() } else { dismiss() }
                    }
                    .accessibilityIdentifier(onClose == nil ? "settings-back" : "settings-close")
                    Spacer()
                    trailing
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { content }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .top) {
                LinearGradient(colors: [DesignSystem.Palette.bg100, DesignSystem.Palette.bg100.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
                    .allowsHitTesting(false)
            }
            .accessibilityIdentifier("settings-scroll")
        }
        .background(DesignSystem.Palette.bg100)
        .background(EdgeSwipeBack().accessibilityHidden(true))
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension SettingsPage where Trailing == EmptyView {
    init(_ title: LocalizedStringKey, onClose: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, onClose: onClose, trailing: { EmptyView() }, content: content)
    }
}

/// Keeps the swipe from the edge, which goes with the system's hidden bar.
private struct EdgeSwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ probe: Probe, context: Context) {}

    final class Probe: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let swipe = navigationController?.interactivePopGestureRecognizer else { return }
            swipe.delegate = self
            swipe.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}

/// A label over its card and a note under it.
struct SettingsSection<Content: View>: View {
    var title: String?
    var note: LocalizedStringKey?
    /// What just happened, under the note's place.
    var result: String?
    var resultIsError = false
    /// Picked among others: its card has an edge of ink.
    var isPicked = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(verbatim: title)
                    .phoneLabel(size: 11)
                    .padding(.leading, 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: title))
                    .accessibilityAddTraits(.isHeader)
            }
            FormCard { content }
                .overlay {
                    if isPicked { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(DesignSystem.Palette.ink, lineWidth: 1) }
                }
            if let note {
                Text(note)
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
            if let result {
                Text(verbatim: result)
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(resultIsError ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
        }
    }
}

/// A row that opens something: a page with ›, a panel with ⌄.
struct SettingsLinkRow: View {
    let label: String
    let value: String
    var isMono = false
    /// A panel, rather than a page.
    var isPanel = false
    /// Its wheels are open under it.
    var isOpen = false
    var onFrame: (CGRect) -> Void = { _ in }
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: label)
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .phoneFixedSize()
                Spacer(minLength: 8)
                Text(verbatim: value)
                    .font(DesignSystem.font(isMono ? .mono : .sans, 15))
                    .monospacedDigit()
                    .foregroundStyle(isOpen ? DesignSystem.Palette.accent : DesignSystem.Palette.inkMuted)
                    .multilineTextAlignment(.trailing)
                    .phoneLineLimit()
                Image(systemName: isPanel ? "chevron.down" : "chevron.right")
                    .phoneSymbol(11, weight: .medium)
                    .foregroundStyle(isOpen ? DesignSystem.Palette.accent : DesignSystem.Palette.inkMuted)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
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
        .accessibilityIdentifier("settings-\(label)")
    }
}

/// A row with a second line that opens something.
struct SettingsActionRow: View {
    let title: String
    let detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsLines(title: title, detail: detail)
                Image(systemName: "chevron.right")
                    .phoneSymbol(11, weight: .medium)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .frame(minWidth: 16)
            }
            .padding(.horizontal, 16)
            .largerTextPadding()
            .frame(minHeight: detail == nil ? 50 : 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(verbatim: detail ?? ""))
        .accessibilityIdentifier("settings-\(title)")
    }
}

/// Two lines at a row's start.
struct SettingsLines: View {
    let title: String
    var detail: String?
    var detailColor = DesignSystem.Palette.inkMuted

    /// The detail takes more than its one line: its row grows around it.
    @State private var isWrapped = false
    /// One line of the detail.
    @ScaledMetric(relativeTo: .caption) private var detailLine: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .phoneLineLimit()
            if let detail {
                Text(verbatim: detail)
                    .font(DesignSystem.font(.mono, 12))
                    .tracking(0.24)
                    .foregroundStyle(detailColor)
                    .phoneLineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: Bool.self) { [detailLine] geometry in
                        geometry.size.height > detailLine
                    } action: { isWrapped = $0 }
            }
        }
        .padding(.vertical, detail != nil && isWrapped ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
