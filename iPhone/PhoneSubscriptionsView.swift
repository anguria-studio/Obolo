import OboloCore
import SwiftUI
import UIKit

struct PhoneSubscriptionsView: View {
    let model: PhoneLibrary

    @Environment(\.scenePhase) private var scenePhase
    @State private var editor: EditorRoute?

    var body: some View {
        NavigationStack {
            Group {
                if let error = model.loadError {
                    ContentUnavailableView {
                        Label("Couldn’t open your library", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { Task { await model.load() } }
                            .buttonStyle(.borderedProminent)
                            .tint(PhonePalette.actionFill)
                            .disabled(model.isBusy)
                    }
                } else if !model.isLoaded {
                    ProgressView("Opening your library…")
                } else if model.document.subscriptions.isEmpty {
                    ContentUnavailableView {
                        Label("No subscriptions yet", systemImage: "creditcard")
                    } description: {
                        Text("Add a subscription to see its price and next payment here.")
                    } actions: {
                        Button("Add Subscription") { presentAdd() }
                            .buttonStyle(.borderedProminent)
                            .tint(PhonePalette.actionFill)
                    }
                } else {
                    subscriptionList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PhonePalette.background)
            .navigationTitle("Subscriptions")
            .toolbar {
                if model.isLoaded && model.loadError == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: presentAdd) {
                            Label("Add Subscription", systemImage: "plus")
                        }
                        .accessibilityIdentifier("add-subscription")
                    }
                }
            }
            .sheet(item: $editor) { route in
                PhoneSubscriptionEditor(model: model, original: route.original, draft: route.draft)
            }
        }
        .tint(PhonePalette.accent)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshLedger() }
        }
    }

    private var subscriptionList: some View {
        List(model.ledger.sorted(.nextPayment, search: "", section: .all)) { summary in
            Button {
                editor = EditorRoute(
                    original: summary.subscription,
                    draft: model.editDraft(summary.subscription)
                )
            } label: {
                PhoneSubscriptionRow(summary: summary, calendar: model.calendar)
            }
            .buttonStyle(.plain)
            .listRowBackground(PhonePalette.surface)
            .accessibilityHint("Edits this subscription")
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("subscriptions-list")
    }

    private func presentAdd() {
        editor = EditorRoute(original: nil, draft: model.newDraft())
    }

    private struct EditorRoute: Identifiable {
        let id = UUID()
        let original: Subscription?
        let draft: SubscriptionDraft
    }
}

private struct PhoneSubscriptionRow: View {
    let summary: SubscriptionSummary
    let calendar: Calendar

    @Environment(\.locale) private var locale

    private var payment: String {
        guard summary.status.isBilling else { return summary.status.displayName }
        guard let nextPayment = summary.nextPayment else {
            return summary.status == .trial ? "Trial · No payment date" : "No payment date"
        }
        let date = DateFormatting.full(nextPayment, calendar: calendar, locale: locale)
        return summary.status == .trial ? "Trial · Next payment \(date)" : "Next payment \(date)"
    }

    private var amount: String {
        MoneyFormatting.amount(
            summary.nextCharge?.price ?? summary.price,
            currency: summary.nextCharge?.currency ?? summary.currency,
            estimate: summary.isEstimate,
            locale: locale
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PhoneSubscriptionIcon(subscription: summary.subscription)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.name)
                    .font(.headline)
                Text("\(summary.category.name) · \(payment)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        amountText
                        cadenceText
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 2) {
                        amountText
                        cadenceText
                    }
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.name)
        .accessibilityValue("\(summary.category.name), \(payment), \(amount), \(summary.cycle.displayName)")
    }

    private var amountText: some View {
        Text(amount)
            .font(.subheadline.weight(.medium).monospacedDigit())
    }

    private var cadenceText: some View {
        Text(summary.cycle.perUnitSuffix)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

private struct PhoneSubscriptionIcon: View {
    let subscription: Subscription

    var body: some View {
        Group {
            switch subscription.icon {
            case .emoji(let value):
                Text(value)
            case .symbol(let name):
                Image(systemName: name)
            default:
                Text(subscription.name.prefix(1).uppercased())
            }
        }
        .font(.system(.subheadline, design: .monospaced, weight: .semibold))
        .foregroundStyle(PhonePalette.accent)
        .lineLimit(1)
        .frame(width: 38, height: 38)
        .background(PhonePalette.accentSurface, in: Circle())
    }
}

enum PhonePalette {
    // TEMPORARY: three sets under comparison (`PhoneBackground`).
    @MainActor static var background: Color { adaptive(light: 0xF4F4F6, dark: PhoneBackground.tokens.bg100) }
    @MainActor static var surface: Color { adaptive(light: 0xFFFFFF, dark: PhoneBackground.tokens.bg200) }
    static let accent = adaptive(light: 0x9E3813, dark: 0xFF9A6F)
    static let actionFill = adaptive(light: 0x9E3813, dark: 0xA23D18)
    static let accentSurface = adaptive(light: 0xFDECE3, dark: 0x2B1A11)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: Double((hex >> 16) & 0xFF) / 255,
                green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
