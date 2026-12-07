import AppKit
import SwiftUI
import OboloCore
import OboloImport

/// One row of a results card: a 60pt accordion row (chevron, 32pt icon, name, a mono meta
/// line, the price and a 64pt action column) that opens on its evidence. The found rows,
/// "Already added" and "Not subscriptions" all use it, so they look and open alike.
struct FinderCardRow<Action: View, Details: View>: View {
    let name: String
    var product: String?
    /// The stored row whose icon the tile shows, once there is one.
    var stored: Subscription?
    var logo: (logo: NSImage, dark: NSImage?)?
    let meta: MailFinderPresentation.MetaLine
    /// The category's colour, for its square; nil draws none, or a grey one with `neutralMarker`.
    var hue: CategoryHue?
    /// The square is grey: the reason a row is not a subscription stands where a category does.
    var neutralMarker = false
    let price: MailFinderPresentation.PriceText
    let isOpen: Bool
    /// What VoiceOver says the row opens on: "emails", "files", "emails and files".
    let sources: String
    /// The part of the name the Import search matched, marked in `accentTint`.
    var nameHighlight: Range<String.Index>? = nil
    /// Set on the first result while searching, so ↓ from the field lands on it.
    var focus: FocusState<Bool>.Binding? = nil
    let onToggle: () -> Void
    @ViewBuilder let action: () -> Action
    @ViewBuilder let details: () -> Details

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onToggle) {
                    HStack(spacing: 12) {
                        FinderChevron(isOpen: isOpen)
                        CandidateTile(name: name, stored: stored, logo: logo)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(Self.marked(name, nameHighlight)).foregroundStyle(DS.Palette.ink)
                                if let product {
                                    Text(product).foregroundStyle(DS.Palette.inkMuted)
                                }
                            }
                            .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                            .lineLimit(1)
                            MetaLineView(meta: meta, hue: hue, neutralMarker: neutralMarker)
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
                .modifier(OptionalFocus(binding: focus))
                // Return opens a focused row, as a click does.
                .onKeyPress(.return) {
                    onToggle()
                    return .handled
                }
                // The Button stays the accessibility element, so a plain press toggles it.
                .accessibilityLabel([name, product, meta.accessibility, price.accessibility].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint(isOpen ? "Hides the \(sources)" : "Shows the \(sources) behind this row")

                // The same width on every row and card, so the prices line up in one column,
                // 10pt before it.
                action()
                    .frame(width: 80, alignment: .trailing)
                    .padding(.trailing, 14)
            }
            .finderRowHover()
            if isOpen {
                details()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
        }
    }

    /// The name with the search's match on an `accentTint` ground.
    private static func marked(_ name: String, _ range: Range<String.Index>?) -> AttributedString {
        var text = AttributedString(name)
        if let range, let marked = Range<AttributedString.Index>(range, in: text) {
            text[marked].backgroundColor = DS.Palette.accentTint
        }
        return text
    }
}

/// `.focused(_:)` when there is a binding, nothing otherwise.
private struct OptionalFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding)
        } else {
            content
        }
    }
}

/// One suggestion in the found card.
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
    /// The search's match in the name, and the first result's focus (`FinderCardRow`).
    var nameHighlight: Range<String.Index>? = nil
    var focus: FocusState<Bool>.Binding? = nil
    let onToggle: () -> Void
    let onAdd: () -> Void
    let onOpenExisting: (Subscription) -> Void

    /// "emails", "files" or "emails and files", for the hints.
    private var sources: String { MailFinderPresentation.sourceNoun(candidate.evidence) }

    var body: some View {
        let title = MailFinderPresentation.title(candidate)
        let state = MailFinderPresentation.rowState(candidate, isAdded: action == .added)
        FinderCardRow(
            name: title.name, product: title.product, stored: action == .added ? existing.first : nil, logo: logo,
            meta: MailFinderPresentation.metaLine(candidate, state: state, category: category?.name, now: now),
            hue: category?.tint, price: MailFinderPresentation.price(candidate), isOpen: isOpen, sources: sources,
            nameHighlight: nameHighlight, focus: focus, onToggle: onToggle
        ) {
            switch action {
            case .add:
                Button("Add", action: onAdd)
                    .buttonStyle(DSSecondaryButtonStyle(height: 28))
                    .dsFocusRing(Capsule())
                    .disabled(unavailableReason != nil)
                    .help(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
                    .accessibilityLabel("Add \(title.name)")
                    .accessibilityHint(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
            case .added:
                AddedButton(isEnabled: unavailableReason == nil && existing.first != nil) {
                    if let stored = existing.first { onOpenExisting(stored) }
                }
            }
        } details: {
            FinderRowDetails(
                basis: candidate.basis, warns: candidate.confidence == .review,
                since: MailFinderPresentation.payingSince(candidate), evidence: candidate.evidence, showsStrip: true, now: now
            ) {
                OpenExistingButton(existing: existing, title: action == .added ? "Edit in Obolo…" : "Open existing…",
                                   onOpen: onOpenExisting)
                    .disabled(unavailableReason != nil)
                    .help(unavailableReason ?? "")
            }
        }
    }
}

/// A suggestion that matches rows the library already had: Override opens the stored row's
/// Edit sheet pre-filled with the scan's results; expanding also offers Open existing and Add as separate.
struct AlreadyAddedRow: View {
    let match: MailFinderPresentation.LibraryMatch
    /// The first stored row's category.
    var category: OboloCore.Category?
    let now: Date
    let isOpen: Bool
    var logo: (logo: NSImage, dark: NSImage?)?
    let unavailableReason: String?
    var nameHighlight: Range<String.Index>? = nil
    var focus: FocusState<Bool>.Binding? = nil
    let onToggle: () -> Void
    /// Adds it as a separate subscription, for a match that is not the same one.
    let onAddSeparate: () -> Void
    let onOpenExisting: (Subscription) -> Void
    let onOverrideExisting: (Subscription) -> Void

    var body: some View {
        let candidate = match.candidate
        let title = MailFinderPresentation.title(candidate)
        FinderCardRow(
            name: title.name, product: title.product, stored: match.matches.first, logo: logo,
            meta: MailFinderPresentation.alreadyAddedMeta(candidate, category: category?.name, now: now),
            hue: category?.tint, price: MailFinderPresentation.price(candidate), isOpen: isOpen,
            sources: MailFinderPresentation.sourceNoun(candidate.evidence), nameHighlight: nameHighlight, focus: focus,
            onToggle: onToggle
        ) {
            OpenExistingButton(existing: match.matches, title: "Override", inActionColumn: true, onOpen: onOverrideExisting)
                .disabled(unavailableReason != nil)
                .help(unavailableReason ?? "Opens the edit dialog with values from this scan")
        } details: {
            FinderRowDetails(
                basis: MailFinderPresentation.alreadyAddedBasis(candidate, matches: match.matches), warns: false,
                since: nil, evidence: candidate.evidence, showsStrip: true, now: now
            ) {
                OpenExistingButton(existing: match.matches, title: "Open existing…", onOpen: onOpenExisting)
                    .disabled(unavailableReason != nil)
                    .help(unavailableReason ?? "Opens your current subscription unchanged")
                Button("Add as separate…", action: onAddSeparate)
                    .buttonStyle(DSSecondaryButtonStyle(height: 28))
                    .dsFocusRing(Capsule())
                    .disabled(unavailableReason != nil)
                    .help(unavailableReason ?? "")
                    .accessibilityLabel("Add \(title.name) as a separate subscription")
            }
        }
    }
}

/// A merchant the scan left out, in "Not subscriptions": the reason where a category goes,
/// the range of its payments, and a plain Add that opens the add dialog for review.
struct NotSubscriptionRow: View {
    let item: DismissedMerchant
    let now: Date
    let isOpen: Bool
    /// The row an Add here stored, while it is still in the library.
    let stored: Subscription?
    var logo: (logo: NSImage, dark: NSImage?)?
    let unavailableReason: String?
    var nameHighlight: Range<String.Index>? = nil
    var focus: FocusState<Bool>.Binding? = nil
    let onToggle: () -> Void
    let onAdd: () -> Void
    let onOpenExisting: (Subscription) -> Void

    private var sources: String { MailFinderPresentation.sourceNoun(item.evidence) }

    var body: some View {
        FinderCardRow(
            name: item.merchant.name, stored: stored, logo: logo,
            meta: MailFinderPresentation.dismissedMeta(item, now: now), neutralMarker: true,
            price: MailFinderPresentation.dismissedPrice(item), isOpen: isOpen, sources: sources,
            nameHighlight: nameHighlight, focus: focus, onToggle: onToggle
        ) {
            if let stored {
                AddedButton(isEnabled: unavailableReason == nil) { onOpenExisting(stored) }
            } else {
                Button("Add", action: onAdd)
                    .buttonStyle(DSSecondaryButtonStyle(height: 28))
                    .dsFocusRing(Capsule())
                    .disabled(unavailableReason != nil)
                    .help(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
                    .accessibilityLabel("Add \(item.merchant.name)")
                    .accessibilityHint(unavailableReason ?? "Opens the add dialog in Obolo, filled in from these \(sources)")
            }
        } details: {
            FinderRowDetails(basis: item.basis, warns: false, since: nil, evidence: item.evidence,
                             showsStrip: MailFinderPresentation.showsMonthStrip(item.evidence), now: now) {
                EmptyView()
            }
        }
    }
}

/// A row's mono meta line: the category's square marker and name when known (or the reason,
/// with a grey square), then the status and next payment, or what to check in the warning colour.
struct MetaLineView: View {
    let meta: MailFinderPresentation.MetaLine
    var hue: CategoryHue?
    var neutralMarker = false

    var body: some View {
        HStack(spacing: 6) {
            if let category = meta.category {
                if let hue {
                    CategoryMarker(hue, size: 7)
                } else if neutralMarker {
                    CategoryMarker(color: DS.Palette.inkDisabled, size: 7)
                }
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

/// An opened row: why it is listed, the months it was paid, the emails and files behind it,
/// and the row's buttons at the bottom right.
struct FinderRowDetails<Trailing: View>: View {
    let basis: String
    /// The sentence is about something to check: in the warning colour.
    let warns: Bool
    let since: String?
    let evidence: [MailEvidence]
    let showsStrip: Bool
    let now: Date
    @ViewBuilder let trailing: () -> Trailing

    @State private var showsAll = false
    @Environment(\.finderGmailLinks) private var gmailLinks

    var body: some View {
        let mails = MailFinderPresentation.mailLines(evidence, now: now, gmailLinks: gmailLinks)
        let shown = showsAll ? mails : Array(mails.prefix(MailFinderPresentation.mailsShown))
        VStack(alignment: .leading, spacing: 0) {
            Text(basis)
                .dsStyle(.bodySmall)
                .foregroundStyle(warns ? DS.Palette.warning : DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if let since {
                Text(since)
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.top, 8)
            }

            if showsStrip {
                let strip = MailFinderPresentation.monthStrip(evidence, now: now)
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
            }

            VStack(spacing: 0) {
                FinderDivider()
                ForEach(shown) { mail in
                    MailFinderMailRow(mail: mail)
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
                        .accessibilityLabel("\(more) \(MailFinderPresentation.sourceNoun(evidence))")
                }
                Spacer()
                trailing()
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
    /// In a row's 64pt action column: 12pt at the sides so "Open" fits, and no menu arrow,
    /// so the pill is the same width with one match or several.
    var inActionColumn = false
    let onOpen: (Subscription) -> Void

    private var style: DSSecondaryButtonStyle {
        DSSecondaryButtonStyle(height: 28, sidePadding: inActionColumn ? 11 : nil)
    }

    var body: some View {
        if existing.count == 1, let match = existing.first {
            Button(title) { onOpen(match) }
                .buttonStyle(style)
                .dsFocusRing(Capsule())
                .accessibilityLabel("\(title.hasSuffix("…") ? String(title.dropLast()) : title) \(match.name)")
        } else if existing.count > 1 {
            Menu(title) {
                ForEach(existing) { match in
                    Button("\(match.name) · \(MoneyFormatting.amount(match.price, currency: match.currency))") { onOpen(match) }
                }
            }
            .menuStyle(.button)
            .menuIndicator(inActionColumn ? .hidden : .automatic)
            .buttonStyle(style)
            .fixedSize()
        }
    }
}

/// One email or file behind a suggestion, on one 48pt row: date, kind, subject, amount, and
/// its pill (`MailFinderPresentation.SourceLink`): OPEN ↗ for a file, VIEW ↗ for an email,
/// which opens it in Gmail or shows what Obolo kept. No pill without a Message-ID.
struct MailFinderMailRow: View {
    let mail: MailFinderPresentation.MailLine
    @State private var showsKept = false

    var body: some View {
        HStack(spacing: 12) {
            summary
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([mail.date, mail.kind, mail.subject, mail.amount, mail.inferred ? "matched, not opened" : nil]
                    .compactMap { $0 }.joined(separator: ", "))
            switch mail.link {
            case .file(let url), .gmail(let url):
                ViewMailLink(url: url, subject: mail.subject, title: mail.linkTitle)
            case .kept:
                Button { showsKept.toggle() } label: {
                    HStack(spacing: 3) {
                        Text(mail.linkTitle)
                        Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .semibold))
                    }
                }
                .buttonStyle(FinderPillStyle())
                .dsFocusRing(Capsule())
                .help(mail.subject)
                .accessibilityLabel("\(mail.linkTitle) email: \(mail.subject)")
                .accessibilityHint("Shows what Obolo kept of this email")
                .popover(isPresented: $showsKept, arrowEdge: .bottom) {
                    KeptMessageView(message: MailFinderPresentation.keptMessage(mail))
                }
            case nil:
                EmptyView()
            }
        }
        .frame(height: 48)
        .finderRowHover()
    }

    /// Date, kind, subject and amount.
    private var summary: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Text(mail.date)
                if mail.inferred {
                    Image(systemName: "circle.dotted")
                        .font(.system(size: 9))
                        .help("Not opened · matched to similar emails from this sender")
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

/// VIEW ↗'s popover for an email Obolo cannot open: the subject, sender and day, then what
/// was read from it and the excerpt.
struct KeptMessageView: View {
    let message: MailFinderPresentation.KeptMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message.subject)
                .font(DSFonts.font(DSFonts.sansMedium, size: 13))
                .foregroundStyle(DS.Palette.ink)
            Text([message.sender, message.date].filter { !$0.isEmpty }.joined(separator: " · "))
                .dsStyle(.labelSmall)
                .foregroundStyle(DS.Palette.inkMuted)
            if let facts = message.facts {
                Text(facts)
                    .dsStyle(.labelSmall)
                    .foregroundStyle(DS.Palette.inkMuted)
                    .padding(.top, 4)
            }
            if let excerpt = message.excerpt {
                Text(excerpt)
                    .dsStyle(.bodySmall)
                    .foregroundStyle(DS.Palette.inkMuted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .frame(width: 320, alignment: .leading)
        .dsPopoverPanel(padding: 14)
    }
}


/// "✓ Added", which turns into "Edit…" under the pointer and opens the stored row in the
/// editor with one click. No padding at its sides: its frame and its click area are the
/// text, so it fits the 64pt action column and stays out of the gap before it.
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
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dsFocusRing(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .disabled(!isEnabled)
        .onHover { isHovering = $0 }
        .help("Edit in Obolo")
        .accessibilityLabel("Added. Edit in Obolo")
    }
}
