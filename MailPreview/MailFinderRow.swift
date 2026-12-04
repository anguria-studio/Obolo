import AppKit
import SwiftUI
import OboloCore

/// One suggestion in the results list: a 60pt accordion row (chevron, icon, name, a mono
/// meta line, the price and a 96pt action column) that opens on its evidence.
struct MailFinderRow: View {
    let candidate: SubscriptionCandidate
    let action: MailFinderPresentation.RowAction
    /// The stored row's category, once added.
    var category: OboloCore.Category?
    let now: Date
    let isOpen: Bool
    /// Library rows this suggestion is already stored as (the one added here, or matches).
    let existing: [Subscription]
    /// A logo fetched for the suggestion before it was added.
    var logo: (logo: NSImage, dark: NSImage?)?
    /// Why Add and Edit are off (the library is loading, or a dialog is open), or nil.
    let unavailableReason: String?
    let onToggle: () -> Void
    let onAdd: () -> Void
    let onOpenExisting: (Subscription) -> Void

    @State private var showAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "emails", "files" or "emails and files", for the hints.
    private var sources: String { MailFinderPresentation.sourceNoun(candidate.evidence) }

    var body: some View {
        let title = MailFinderPresentation.title(candidate)
        let state = MailFinderPresentation.rowState(candidate, isAdded: action == .added)
        let meta = MailFinderPresentation.metaLine(candidate, state: state, category: category?.name, now: now)
        let price = MailFinderPresentation.price(candidate)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onToggle) {
                    HStack(spacing: 12) {
                        FinderChevron(isOpen: isOpen)
                        CandidateTile(name: title.name, stored: action == .added ? existing.first : nil, logo: logo)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(title.name).foregroundStyle(DS.Palette.ink)
                                if let product = title.product {
                                    Text(product).foregroundStyle(DS.Palette.inkMuted)
                                }
                            }
                            .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                            .lineLimit(1)
                            MetaLineView(meta: meta, hue: category?.tint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            HStack(spacing: 0) {
                                if price.flagged { Text("~").foregroundStyle(DS.Palette.warning) }
                                Text(price.amount).foregroundStyle(DS.Palette.ink)
                            }
                            if !price.suffix.isEmpty {
                                Text(price.suffix)
                                    .font(DSFonts.font(DSFonts.monoRegular, size: 11))
                                    .foregroundStyle(DS.Palette.inkDisabled)
                            }
                        }
                        .dsStyle(.data)
                        .lineLimit(1)
                        .fixedSize()
                    }
                    .padding(.leading, 14)
                    .frame(height: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FinderRowPartStyle())
                .focusEffectDisabled()
                .dsFocusRing(Rectangle())
                // The Button stays the accessibility element, so a plain press toggles it.
                .accessibilityLabel([title.name, title.product, meta.accessibility, price.accessibility].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint(isOpen ? "Hides the \(sources)" : "Shows the \(sources) behind this suggestion")

                actionColumn
                    .frame(width: 96, alignment: .trailing)
                    .padding(.trailing, 14)
            }
            .finderRowHover()
            if isOpen {
                MailFinderRowBody(candidate: candidate, action: action, now: now, existing: existing,
                                  unavailableReason: unavailableReason, onOpenExisting: onOpenExisting)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
        }
    }

    @ViewBuilder
    private var actionColumn: some View {
        switch action {
        case .add:
            Button("Add", action: onAdd)
                .buttonStyle(DSSecondaryButtonStyle(height: 28))
                .dsFocusRing(Capsule())
                .disabled(unavailableReason != nil)
                .help(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
                .accessibilityLabel("Add \(MailFinderPresentation.title(candidate).name)")
                .accessibilityHint(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
        case .added:
            AddedButton(isEnabled: unavailableReason == nil && existing.first != nil) {
                if let stored = existing.first { onOpenExisting(stored) }
            }
        }
    }
}

/// A row's mono meta line: the category's square marker and name when known, then the
/// status and next payment, or what to check in the warning colour.
struct MetaLineView: View {
    let meta: MailFinderPresentation.MetaLine
    var hue: CategoryHue?

    var body: some View {
        HStack(spacing: 6) {
            if let category = meta.category {
                if let hue { CategoryMarker(hue, size: 7) }
                Text(category).foregroundStyle(DS.Palette.inkMuted)
            }
            HStack(spacing: 0) {
                if !meta.info.isEmpty {
                    Text(meta.category == nil ? meta.info : "· \(meta.info)").foregroundStyle(DS.Palette.inkMuted)
                }
                if let warning = meta.warning {
                    Text(meta.category == nil && meta.info.isEmpty ? warning : (meta.info.isEmpty ? "· \(warning)" : " · \(warning)"))
                        .foregroundStyle(DS.Palette.warning)
                }
            }
        }
        .dsStyle(.labelSmall)
        .lineLimit(1)
    }
}

/// An opened row: why it was suggested, the months it was paid, and the emails behind it.
struct MailFinderRowBody: View {
    let candidate: SubscriptionCandidate
    let action: MailFinderPresentation.RowAction
    let now: Date
    let existing: [Subscription]
    let unavailableReason: String?
    let onOpenExisting: (Subscription) -> Void

    @State private var showsAll = false
    @State private var openMail: String?

    var body: some View {
        let strip = MailFinderPresentation.monthStrip(candidate.evidence, now: now)
        let mails = MailFinderPresentation.mailLines(candidate.evidence, now: now)
        let shown = showsAll ? mails : Array(mails.prefix(MailFinderPresentation.mailsShown))
        VStack(alignment: .leading, spacing: 0) {
            Text(candidate.basis)
                .dsStyle(.bodySmall)
                .foregroundStyle(candidate.confidence == .review ? DS.Palette.warning : DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if let since = MailFinderPresentation.payingSince(candidate) {
                Text(since)
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.top, 8)
            }

            HStack(alignment: .bottom, spacing: 12) {
                HStack(spacing: 3) {
                    ForEach(Array(strip.paid.enumerated()), id: \.offset) { _, paid in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(paid ? DS.Palette.accent : DS.Palette.bg400)
                            .frame(width: 6, height: 14)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(strip.accessibility)
                .accessibilityAddTraits(.isImage)
                Text(strip.range)
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkDisabled)
            }
            .padding(.top, 12)

            VStack(spacing: 0) {
                FinderDivider()
                ForEach(shown) { mail in
                    MailFinderMailRow(mail: mail, isOpen: openMail == mail.id) {
                        openMail = openMail == mail.id ? nil : mail.id
                    }
                    FinderDivider()
                }
            }
            .padding(.top, 14)

            HStack(spacing: 8) {
                if !showsAll, let more = MailFinderPresentation.moreMails(mails.count) {
                    Button(more) { showsAll = true }
                        .buttonStyle(.plain)
                        .dsStyle(.label)
                        .font(DSFonts.font(DSFonts.monoMedium, size: 11))
                        .foregroundStyle(DS.Palette.inkMuted)
                        .dsFocusRing(Capsule())
                        .accessibilityLabel("\(more) \(MailFinderPresentation.sourceNoun(candidate.evidence))")
                }
                Spacer()
                OpenExistingButton(existing: existing, title: action == .added ? "Edit in Obolo…" : "Open existing…",
                                   onOpen: onOpenExisting)
                    .disabled(unavailableReason != nil)
                    .help(unavailableReason ?? "")
            }
            .padding(.top, 10)
        }
        .padding(.leading, 72)
        .padding(.trailing, 18)
        .padding(.bottom, 16)
    }
}

/// "Open existing…": a button for one match, a menu for several.
struct OpenExistingButton: View {
    let existing: [Subscription]
    var title = "Open existing…"
    let onOpen: (Subscription) -> Void

    var body: some View {
        if existing.count == 1, let match = existing.first {
            Button(title) { onOpen(match) }
                .buttonStyle(DSSecondaryButtonStyle(height: 28))
                .dsFocusRing(Capsule())
                .accessibilityLabel("\(title.hasSuffix("…") ? String(title.dropLast()) : title) \(match.name)")
        } else if existing.count > 1 {
            Menu(title) {
                ForEach(existing) { match in
                    Button("\(match.name) · \(MoneyFormatting.amount(match.price, currency: match.currency))") { onOpen(match) }
                }
            }
            .menuStyle(.button)
            .buttonStyle(DSSecondaryButtonStyle(height: 28))
            .fixedSize()
        }
    }
}

/// One email behind a suggestion. Clicking it shows what was read from it and the excerpt.
struct MailFinderMailRow: View {
    let mail: MailFinderPresentation.MailLine
    let isOpen: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button(action: onToggle) { summary }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .dsFocusRing(Rectangle())
                    .accessibilityLabel([mail.date, mail.kind, mail.subject, mail.amount, mail.inferred ? "matched, not opened" : nil]
                        .compactMap { $0 }.joined(separator: ", "))
                    .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                    .accessibilityHint(mail.linkTitle == "Open" ? "Shows what was read from this file" : "Shows what was read from this email")
                if let url = mail.sourceURL {
                    ViewMailLink(url: url, subject: mail.subject, title: mail.linkTitle)
                }
            }
            .frame(minHeight: 36)
            .finderRowHover()

            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    if !mail.details.isEmpty {
                        Text(mail.details.joined(separator: " · "))
                            .dsStyle(.labelSmall)
                            .foregroundStyle(DS.Palette.inkMuted)
                    }
                    Text(mail.subject)
                        .font(DSFonts.font(DSFonts.sansRegular, size: 13))
                        .foregroundStyle(DS.Palette.ink)
                    if !mail.excerpt.isEmpty {
                        Text("“\(mail.excerpt)”")
                            .dsStyle(.bodySmall)
                            .foregroundStyle(DS.Palette.inkMuted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.leading, 96)
            }
        }
        .padding(.vertical, 6)
    }

    /// Date, kind, subject and amount: the part of the row that opens it.
    private var summary: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Text(mail.date)
                if mail.inferred {
                    Image(systemName: "circle.dotted")
                        .font(.system(size: 9))
                        .help("Not opened · matched to similar messages from this sender")
                }
            }
            .font(DSFonts.font(DSFonts.monoRegular, size: 12))
            .foregroundStyle(DS.Palette.inkMuted)
            .frame(width: 84, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(mail.kind)
                    .dsStyle(.labelSmall)
                    .foregroundStyle(mail.notable ? DS.Palette.warning : DS.Palette.inkMuted)
                Text(mail.subject)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 13))
                    .foregroundStyle(DS.Palette.ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let amount = mail.amount {
                Text(amount)
                    .font(DSFonts.font(DSFonts.monoRegular, size: 13))
                    .foregroundStyle(DS.Palette.ink)
                    .fixedSize()
            }
        }
        .contentShape(Rectangle())
    }
}

/// "✓ Added", which turns into "Edit…" under the pointer and opens the stored row in the
/// editor with one click.
struct AddedButton: View {
    let isEnabled: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isHovering && isEnabled ? "pencil" : "checkmark").font(.system(size: 10, weight: .bold))
                Text(isHovering && isEnabled ? "Edit…" : "Added")
            }
            .dsStyle(.label)
            .font(DSFonts.font(DSFonts.monoMedium, size: 11))
            .foregroundStyle(isHovering && isEnabled ? DS.Palette.ink : DS.Palette.positive)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .dsFocusRing(Capsule())
        .disabled(!isEnabled)
        .onHover { isHovering = $0 }
        .help("Edit in Obolo")
        .accessibilityLabel("Added. Edit in Obolo")
    }
}

/// A merchant the scan left out, in "Not subscriptions": a compact 42pt row (22pt icon,
/// name, mono meta) that opens on why and on its emails. "Add anyway" shows under the
/// pointer, while the row is open, and when it has keyboard focus; VoiceOver reaches it
/// as an action on the row.
struct NotSubscriptionRow: View {
    let item: DismissedMerchant
    let now: Date
    let isOpen: Bool
    let isAdded: Bool
    var logo: (logo: NSImage, dark: NSImage?)?
    let unavailableReason: String?
    let onToggle: () -> Void
    let onAddAnyway: () -> Void

    @State private var isHovering = false
    @State private var showAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "emails", "files" or "emails and files", for the hints.
    private var sources: String { MailFinderPresentation.sourceNoun(item.evidence) }

    var body: some View {
        let meta = MailFinderPresentation.dismissedMeta(item, now: now)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onToggle) {
                    HStack(spacing: 12) {
                        CandidateTile(name: item.merchant.name, logo: logo, size: 22)
                        Text(item.merchant.name)
                            .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                            .foregroundStyle(DS.Palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(meta)
                            .dsStyle(.labelSmall)
                            .foregroundStyle(DS.Palette.inkDisabled)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.leading, 28)
                    .frame(height: 42)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FinderRowPartStyle())
                .focusEffectDisabled()
                .dsFocusRing(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .accessibilityLabel("\(item.merchant.name), \(meta)")
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint(isOpen ? "Hides the \(sources)" : "Shows why it isn’t a subscription")
                .accessibilityActions {
                    if !isAdded && unavailableReason == nil {
                        Button("Add anyway", action: onAddAnyway)
                    }
                }

                Group {
                    if isAdded {
                        AddedMark()
                    } else {
                        Button("Add anyway", action: onAddAnyway)
                            .buttonStyle(RevealedButtonStyle(isRevealed: isHovering || isOpen))
                            .dsFocusRing(Capsule())
                            .disabled(unavailableReason != nil)
                            .help(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
                            .accessibilityHidden(true)
                    }
                }
                .padding(.trailing, 8)
            }
            if isOpen {
                details(of: item)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
        }
        .background(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            .fill(isHovering || isOpen ? DS.Palette.bg300 : .clear))
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
        .padding(.horizontal, 6)
    }

    private func details(of item: DismissedMerchant) -> some View {
        let mails = MailFinderPresentation.mailLines(item.evidence, now: now)
        let shown = showAll ? mails : Array(mails.prefix(MailFinderPresentation.mailsShown))
        return VStack(alignment: .leading, spacing: 0) {
            Text(item.basis)
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.bottom, 6)
            ForEach(shown) { mail in
                FinderDivider()
                HStack(spacing: 12) {
                    Text(mail.date)
                        .font(DSFonts.font(DSFonts.monoRegular, size: 12))
                        .foregroundStyle(DS.Palette.inkMuted)
                        .frame(width: 60, alignment: .leading)
                    Text(mail.subject)
                        .font(DSFonts.font(DSFonts.sansRegular, size: 13))
                        .foregroundStyle(DS.Palette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let amount = mail.amount {
                        Text(amount)
                            .font(DSFonts.font(DSFonts.monoRegular, size: 13))
                            .foregroundStyle(DS.Palette.ink)
                            .fixedSize()
                    }
                    if let url = mail.sourceURL { ViewMailLink(url: url, subject: mail.subject, title: mail.linkTitle) }
                }
                .frame(height: 40)
                .accessibilityElement(children: .combine)
            }
            if !showAll, let more = MailFinderPresentation.moreMails(mails.count) {
                Button(more) { showAll = true }
                    .buttonStyle(.plain)
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .padding(.top, 6)
                    .dsFocusRing(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .padding(.leading, 62)
        .padding(.trailing, 16)
        .padding(.bottom, 10)
    }
}

/// The green "✓ Added" of a row saved from Import that has nothing more to offer.
struct AddedMark: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
            Text("Added")
        }
        .dsStyle(.label)
        .font(DSFonts.font(DSFonts.monoMedium, size: 11))
        .foregroundStyle(DS.Palette.positive)
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Added")
    }
}

/// The outline button, drawn only while `isRevealed` or while it has keyboard focus.
private struct RevealedButtonStyle: ButtonStyle {
    let isRevealed: Bool

    func makeBody(configuration: Configuration) -> some View {
        Revealed(configuration: configuration, isRevealed: isRevealed)
    }

    private struct Revealed: View {
        let configuration: ButtonStyleConfiguration
        let isRevealed: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            DSSecondaryButtonStyle(height: 26).makeBody(configuration: configuration)
                .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                .opacity(isRevealed || isFocused ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: isRevealed || isFocused)
        }
    }
}
