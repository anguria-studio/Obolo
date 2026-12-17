import OboloCore
import SwiftUI

/// When access ends, asked before a subscription is marked as cancelled: from Detail's ··· and
/// from a card swiped open in All, a short sheet with the wheels in a card. It starts on the
/// day `Library.defaultEnd(for:)` gives. Its buttons say Keep, never Cancel, so that the
/// word means one thing.
struct CancelSheet: View {
    let name: String
    let calendar: Calendar
    let onKeep: () -> Void
    let onConfirm: (BillingDay) -> Void

    @State private var end: BillingDay
    /// What it takes, under the grab handle: the sheet is as tall as that.
    @State private var height: CGFloat?
    @State private var buttonsWidth: CGFloat = 0

    init(name: String, end: BillingDay, calendar: Calendar, onKeep: @escaping () -> Void, onConfirm: @escaping (BillingDay) -> Void) {
        self.name = name
        self.calendar = calendar
        self.onKeep = onKeep
        self.onConfirm = onConfirm
        _end = State(initialValue: end)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text("Mark as cancelled")
                    .font(DesignSystem.font(.sansMedium, 17))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: "\(name) · access ends")
                    .font(DesignSystem.font(.mono, 13))
                    .tracking(0.26)
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .phoneLineLimit(2)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
            DateWheels(day: $end, calendar: calendar)
                .padding(.top, 6)
                .phoneCard()
                .padding(.top, 14)
            Text("Billing stops today. The date sets when access ends. Your payment history stays.")
                .font(DesignSystem.font(.mono, 12))
                .tracking(0.24)
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            // Keep and the wider Mark as cancelled, 1 to 1.6.
            HStack(spacing: 10) {
                Button("Keep", action: onKeep)
                    .buttonStyle(AppButtonStyle(isPrimary: false))
                    .frame(width: buttonsWidth > 0 ? (buttonsWidth - 10) / 2.6 : nil)
                Button("Mark as cancelled") { onConfirm(end) }
                    .buttonStyle(AppButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("cancel-confirm")
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { buttonsWidth = $0 }
            .padding(.top, 18)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 + 13 }
        .frame(maxHeight: .infinity, alignment: .top)
        .phoneSheet(height: height ?? 480)
        .accessibilityAction(.escape, onKeep)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cancel-sheet")
    }
}

/// What Detail and a swiped card ask before a delete: the same words in both, and Keep rather
/// than Cancel for the way out.
enum DeleteQuestion {
    static func title(_ name: String?) -> String { "Delete \(name ?? "subscription")?" }
    static var message: LocalizedStringKey { "Its payments and price history go with it. This can’t be undone." }
}
