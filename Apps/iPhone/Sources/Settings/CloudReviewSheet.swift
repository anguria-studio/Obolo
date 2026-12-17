import OboloCore
import SwiftUI
import UIKit

/// The first sync, before anything changes: what goes to each side, or, where the two have the
/// same names, what to keep of them.
struct CloudReviewSheet: View {
    let sync: LibrarySync
    /// The one that was read, whatever comes meanwhile.
    let review: FirstSyncReview
    /// Shows another, or none.
    let onShow: (FirstSyncReview?) -> Void

    enum Page: Hashable { case pairs, here, there, decide }

    @State private var path: [Page] = []
    /// It came again after Continue: something had changed.
    @State private var isRefreshed = false
    @Environment(\.locale) private var locale

    private var isCurrent: Bool { sync.review?.id == review.id }

    var body: some View {
        let contents = CloudReviewContents(review: review, result: sync.preview(review))
        NavigationStack(path: $path) {
            Group {
                if contents.pairs.isEmpty { ordinary } else { same(contents) }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .pairs: CloudPairsPage(sync: sync, pairs: contents.pairs)
                case .here: list("Only here", contents.here, others: contents.otherHere, logos: [])
                case .there: list("Only in iCloud", contents.there, others: contents.otherThere, logos: contents.logos)
                case .decide: decide(contents.conflicts)
                }
            }
        }
        .phoneSheet()
        .interactiveDismissDisabled(sync.isActing)
        .onChange(of: review.id) { _, _ in path = [] }
    }

    // MARK: The same names

    private func same(_ contents: CloudReviewContents) -> some View {
        let count = contents.pairs.count
        return SettingsPage("First sync", onClose: { onShow(nil) }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: count == 1 ? "1 subscription is on both" : "\(count) subscriptions are on both")
                    .font(DesignSystem.font(.sansMedium, 20))
                    .tracking(-0.2)
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: count == 1
                    ? "It has the same name, but this iPhone and iCloud added it separately. Choose what to keep."
                    : "They have the same names, but this iPhone and iCloud added them separately. Choose what to keep.")
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            SettingsSection {
                option("Use iCloud’s", contents.useText(kept: sync.choice.kept), isOn: sync.choice.usesICloud) { sync.choice.usesICloud = true }
                option(
                    "Keep both", count == 1 ? "Both stay. 1 subscription shows twice." : "Both stay. \(count) subscriptions show twice.",
                    isOn: !sync.choice.usesICloud
                ) { sync.choice.usesICloud = false }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("What to keep"))
            SettingsSection(title: "What happens") {
                SettingsLinkRow(label: "The same on both", value: "\(count)", isMono: true) { path.append(.pairs) }
                SettingsLinkRow(label: "Only here, added to iCloud", value: "\(contents.here.count)", isMono: true) { path.append(.here) }
                SettingsLinkRow(label: "Only in iCloud, added here", value: "\(contents.there.count)", isMono: true) { path.append(.there) }
                if !contents.conflicts.isEmpty {
                    SettingsLinkRow(label: "Changed on both, you choose", value: "\(contents.conflicts.count)", isMono: true) { path.append(.decide) }
                }
            }
            note("Obolo has made a backup of this iPhone. Nothing changes until you continue.")
        }
        .disabled(sync.isActing)
        .safeAreaInset(edge: .bottom) { buttons }
    }

    private func option(_ title: String, _ detail: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            guard !isOn else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .strokeBorder(isOn ? DesignSystem.Palette.accent : DesignSystem.Palette.lineStrong, lineWidth: 1)
                    .overlay { if isOn { Circle().fill(DesignSystem.Palette.accent).frame(width: 12, height: 12) } }
                    .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(DesignSystem.font(.sansMedium, 16))
                        .foregroundStyle(DesignSystem.Palette.ink)
                    Text(verbatim: detail)
                        .font(DesignSystem.font(.sans, 13))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 74)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: detail))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("first-\(title)")
    }

    // MARK: The ordinary review

    private var ordinary: some View {
        SettingsPage("First sync", onClose: { onShow(nil) }) {
            changes("On this iPhone", review.result.changesForLocalStore.changes, existing: review.local.recordMap)
            changes("In iCloud", review.result.changesForRemoteStore.changes, existing: review.remote.recordMap)
            logoRows(SyncWords.logos(review))
            conflictRows(review.result.conflicts)
            note("Nothing changes until you continue. Obolo made a backup first.")
        }
        .safeAreaInset(edge: .bottom) { buttons }
    }

    private func note(_ quiet: String) -> some View {
        let isQuiet = sync.remoteError == nil && isCurrent && !(isRefreshed && !sync.isActing)
        let text = sync.remoteError ?? (sync.isActing ? "Checking iCloud" : isQuiet ? quiet : "The library changed. Review the updated changes before continuing.")
        return Text(verbatim: text)
            .font(DesignSystem.font(.sans, 13))
            .foregroundStyle(isQuiet || sync.isActing ? DesignSystem.Palette.inkMuted : DesignSystem.Palette.warning)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.top, -14)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Cancel") {
                let review = sync.review ?? review
                onShow(nil)
                // Cancel turns it off, and changes nothing.
                Task { await sync.cancel(review) }
            }
            .buttonStyle(AppButtonStyle(isPrimary: false))
            .accessibilityIdentifier("review-cancel")
            if isCurrent {
                Button("Continue", action: confirm)
                    .buttonStyle(AppButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("review-continue")
            } else {
                Button("Review again") {
                    isRefreshed = false
                    onShow(sync.review)
                }
                .buttonStyle(AppButtonStyle(isPrimary: true))
                .accessibilityIdentifier("review-again")
            }
        }
        .disabled(sync.isActing)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(DesignSystem.Palette.bg100)
    }

    private func confirm() {
        isRefreshed = false
        Task {
            await sync.confirm(review)
            // Something changed meanwhile: the newest, with the ticks that still apply.
            guard let next = sync.review, next.id != review.id else { return }
            isRefreshed = true
            onShow(next)
        }
    }

    // MARK: Lists

    private func list(_ title: LocalizedStringKey, _ subscriptions: [SyncChange], others: [SyncChange], logos: [SyncedSubscription]) -> some View {
        SettingsPage(title) {
            let isHere = title == "Only here"
            let existing = isHere ? review.remote.recordMap : review.local.recordMap
            changes("Subscriptions", subscriptions, existing: existing)
            changes("Categories and settings", others, existing: existing)
            logoRows(logos)
            if subscriptions.isEmpty, others.isEmpty, logos.isEmpty {
                Text("Nothing")
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.inkMuted)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func decide(_ conflicts: [SyncConflict]) -> some View {
        SettingsPage("Changed on both") { conflictRows(conflicts) }
    }

    @ViewBuilder
    private func changes(_ title: String, _ changes: [SyncChange], existing: [SyncRecordID: SyncRecord]) -> some View {
        if !changes.isEmpty {
            SettingsSection(title: "\(title) · \(changes.count)") {
                ForEach(changes, id: \.recordID) { change in
                    switch change {
                    case .save(let record): row(record, existing[record.id] == nil ? "Add" : "Update")
                    case .delete(let id): row(existing[id], "Remove")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func logoRows(_ logos: [SyncedSubscription]) -> some View {
        if !logos.isEmpty {
            SettingsSection(title: "Download logos · \(logos.count)") {
                ForEach(logos) { row(.subscription($0), nil) }
            }
        }
    }

    @ViewBuilder
    private func conflictRows(_ conflicts: [SyncConflict]) -> some View {
        if !conflicts.isEmpty {
            SettingsSection(title: "In both · \(conflicts.count)") {
                ForEach(conflicts) { conflict in
                    SettingsLines(title: SyncWords.title(conflict.local ?? conflict.remote ?? conflict.base), detail: "You choose after syncing")
                        .padding(.horizontal, 16)
                        .frame(minHeight: 60)
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func row(_ record: SyncRecord?, _ action: String?) -> some View {
        HStack(spacing: 12) {
            if case .subscription(let value) = record { SubscriptionIcon(subscription: value.subscription, size: 34) }
            SettingsLines(title: SyncWords.title(record), detail: SyncWords.detail(record, locale: locale))
            if let action {
                Text(verbatim: action)
                    .phoneLabel(size: 11)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: action))
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
    }
}

/// The pairs, each with its tick while iCloud's are to be used.
private struct CloudPairsPage: View {
    let sync: LibrarySync
    let pairs: [FirstSyncPair]

    @Environment(\.locale) private var locale

    private var ticked: Int { pairs.count { !sync.choice.kept.contains($0.id) } }

    var body: some View {
        let picks = sync.choice.usesICloud
        SettingsPage("The same on both") {
            Text(verbatim: picks
                ? "Untick the ones that aren’t the same: they stay here and in iCloud, as two. Different prices are in yellow."
                : "Both stay, here and in iCloud, as two. Different prices are in yellow.")
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) {
                if picks { header }
                SettingsSection {
                    ForEach(pairs) { pair in row(pair, picks: picks) }
                }
            }
        }
        .disabled(sync.isActing)
    }

    private var header: some View {
        let isAll = ticked == pairs.count
        return HStack(spacing: 8) {
            Text("\(Text(verbatim: "\(ticked)").foregroundStyle(DesignSystem.Palette.ink)) of \(pairs.count) use iCloud’s")
                .phoneLabel(size: 11)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(ticked) of \(pairs.count) use iCloud’s"))
            Spacer(minLength: 8)
            Button(isAll ? "None" : "All") {
                UISelectionFeedbackGenerator().selectionChanged()
                sync.choice.kept = isAll ? Set(pairs.map(\.id)) : []
            }
            .buttonStyle(.plain)
            .phoneLabel(size: 11, color: DesignSystem.Palette.ink)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(verbatim: isAll ? "None" : "All"))
            .accessibilityIdentifier("pairs-all")
        }
        .padding(.horizontal, 16)
    }

    private func row(_ pair: FirstSyncPair, picks: Bool) -> some View {
        let isTicked = !sync.choice.kept.contains(pair.id)
        let words = SyncWords.pair(pair, locale: locale)
        let content = HStack(spacing: 12) {
            if picks { tick(isTicked) }
            SubscriptionIcon(subscription: pair.remote.subscription, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: pair.remote.name)
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(DesignSystem.Palette.ink)
                    .phoneLineLimit()
                prices(words)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .opacity(picks && !isTicked ? 0.6 : 1)
        .padding(.horizontal, 16)
        .largerTextPadding()
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        return Group {
            if picks {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    if isTicked { sync.choice.kept.insert(pair.id) } else { sync.choice.kept.remove(pair.id) }
                } label: { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: pair.remote.name))
        .accessibilityValue(Text(verbatim: "Here \(words.here), iCloud \(words.there)"))
        .accessibilityAddTraits(picks ? (isTicked ? [.isButton, .isSelected] : .isButton) : [])
        .accessibilityHint(picks ? Text(isTicked ? "Uses iCloud’s. Double-tap to keep both." : "Keeps both. Double-tap to use iCloud’s.") : Text(verbatim: ""))
        .accessibilityIdentifier("pair-\(pair.remote.name)")
    }

    private func tick(_ isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return shape
            .fill(isOn ? DesignSystem.Palette.accent : .clear)
            .strokeBorder(isOn ? DesignSystem.Palette.accent : DesignSystem.Palette.lineStrong, lineWidth: 1)
            .overlay {
                if isOn { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(DesignSystem.Palette.accentInk) }
            }
            .frame(width: 22, height: 22)
    }

    private func prices(_ words: (here: String, there: String, differs: Bool)) -> some View {
        func amount(_ text: String) -> Text {
            Text(verbatim: text).foregroundStyle(words.differs ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
        }
        return Text("Here \(amount(words.here)) · iCloud \(amount(words.there))")
            .font(DesignSystem.font(.mono, 12))
            .tracking(0.24)
            .monospacedDigit()
            .foregroundStyle(DesignSystem.Palette.inkMuted)
            .phoneLineLimit()
            .minimumScaleFactor(0.75)
    }
}
