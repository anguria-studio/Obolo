import OboloCore
import SwiftUI

/// Settings › iCloud.
struct CloudPage: View {
    let model: Library
    let sync: LibrarySync
    @Binding var path: [SettingsSheet.Page]

    @State private var asksStart = false
    @State private var asksAccount = false
    /// The review that is open: the one that was read, whatever comes meanwhile.
    @State private var shown: FirstSyncReview?
    @State private var showsReview = false
    @Environment(\.locale) private var locale

    /// On, or a start that failed and has something to say.
    private var isActive: Bool { sync.isOn || sync.status.phase != .disabled }

    private var lines: [(text: String, isError: Bool)] {
        SyncWords.notes(sync.status, errors: [sync.localError, sync.remoteError])
    }

    var body: some View {
        SettingsPage("iCloud") {
            SettingsSection {
                Toggle(isOn: Binding { sync.isOn } set: { if $0 { asksStart = true } else { Task { await sync.turnOff() } } }) {
                    Text("Sync with iCloud")
                        .font(DesignSystem.font(.sans, 15))
                        .foregroundStyle(DesignSystem.Palette.ink)
                }
                .tint(DesignSystem.Palette.accent)
                .disabled(sync.isActing)
                .formRow()
                .accessibilityIdentifier("cloud-switch")
                if isActive {
                    status
                    if let date = sync.status.lastSuccessfulSyncAt { lastSync(date) }
                }
                #if OBOLO_PHONE_DEV
                if sync.isOn, let environment = sync.environment {
                    fact("Test iCloud") { Text(verbatim: environment.zone) }
                    SettingsLinkRow(label: "Export trace", value: "") {
                        if let trace = try? CloudSyncTrace.shared.copyForExport() { ShareFile.present(trace) }
                    }
                }
                #endif
            }
            notes
            if let stopped = SyncWords.stopped(sync.status, isOn: sync.isOn, remoteError: sync.remoteError) { again(stopped) }
            if let review = sync.review { firstSync(review) }
            if !sync.status.conflicts.isEmpty { conflicts }
            if sync.isOn, let backup = sync.backup { safety(backup) }
        }
        .alert("Start iCloud sync?", isPresented: $asksStart) {
            Button("Cancel", role: .cancel) {}
            Button("Start Sync") { Task { await sync.turnOn() } }
        } message: {
            Text("Obolo makes a local backup and checks iCloud. If both libraries have subscriptions, you can review the changes before syncing.")
        }
        .alert("Continue with this iCloud account?", isPresented: $asksAccount) {
            Button("Cancel", role: .cancel) {}
            Button("Continue") { Task { await sync.approveAccount() } }
        } message: {
            Text("Obolo makes a new local backup and checks this iCloud account. If both libraries have subscriptions, you can review the changes before syncing.")
        }
        // One sheet, whichever review it shows.
        .sheet(isPresented: $showsReview) {
            if let shown { CloudReviewSheet(sync: sync, review: shown, onShow: show) }
        }
        // It opens by itself once, and goes with what it is about.
        .onChange(of: sync.review?.id) { old, new in
            if new == nil { show(nil) } else if old == nil { show(sync.review) }
        }
    }

    private func show(_ review: FirstSyncReview?) {
        // What goes keeps its words while it does.
        if let review { shown = review }
        showsReview = review != nil
    }

    // MARK: On

    private var status: some View {
        fact("Status") {
            HStack(spacing: 8) {
                switch dot {
                case .progress: ProgressView().controlSize(.small)
                case .color(let color): Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                case .none: EmptyView()
                }
                Text(verbatim: SyncWords.status(sync.status, hasReview: sync.review != nil, remoteError: sync.remoteError))
                    .font(DesignSystem.font(.sans, 15))
            }
        }
        .accessibilityIdentifier("cloud-status")
    }

    private enum Dot {
        case progress, none
        case color(Color)
    }

    private var dot: Dot {
        if SyncWords.needsAttention(sync.status, remoteError: sync.remoteError) || sync.review != nil { return .color(DesignSystem.Palette.warning) }
        return switch sync.status.phase {
        case .preparing, .syncing: .progress
        case .current: .color(DesignSystem.Palette.positive)
        case .paused, .failed: .color(DesignSystem.Palette.warning)
        case .disabled: .none
        }
    }

    private func lastSync(_ date: Date) -> some View {
        fact("Last sync") {
            TimelineView(.everyMinute) { context in
                Text(verbatim: SyncTimes.ago(date, now: context.date, locale: locale))
            }
        }
    }

    private func fact(_ label: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: label)
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.ink)
                .phoneFixedSize()
            Spacer(minLength: 8)
            value()
                .font(DesignSystem.font(.mono, 15))
                .monospacedDigit()
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .multilineTextAlignment(.trailing)
                .phoneLineLimit()
        }
        .formRow()
        .accessibilityElement(children: .combine)
    }

    // MARK: Words

    @ViewBuilder
    private var notes: some View {
        let quiet = isActive
            ? ["Turning sync off keeps your data here and in iCloud."]
            : [
                "Keeps the same subscriptions, logos, categories, base currency, default reminder and typed rates on your iPhone and Mac, in your private iCloud.",
                "Theme, notifications and automatic rates stay on each device.",
            ]
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in note(line.text, isError: line.isError) }
            ForEach(quiet, id: \.self) { note($0, isError: false) }
        }
        .padding(.top, -14)
    }

    private func note(_ text: String, isError: Bool) -> some View {
        Text(verbatim: text)
            .font(DesignSystem.font(.sans, 13))
            .foregroundStyle(isError ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
    }

    // MARK: What waits

    private func again(_ stopped: (title: String, detail: String, button: String)) -> some View {
        SettingsSection {
            row(stopped.title, stopped.detail, button: stopped.button) {
                if sync.status.requiresAccountApproval { asksAccount = true } else { Task { await sync.retry() } }
            }
        }
    }

    private func firstSync(_ review: FirstSyncReview) -> some View {
        SettingsSection {
            row("First sync", "Review the changes to this iPhone and iCloud", button: "Review") { show(review) }
        }
    }

    private func row(_ title: String, _ detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SettingsLines(title: title, detail: detail).accessibilityElement(children: .combine)
            Button(button, action: action)
                .buttonStyle(FormPillStyle(height: 30))
                .disabled(sync.isActing)
                .accessibilityLabel(Text(verbatim: button))
                .accessibilityIdentifier("cloud-\(button)")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
    }

    private var conflicts: some View {
        SettingsSection(title: "To decide") {
            ForEach(sync.status.conflicts) { conflict in
                Button { path.append(.conflict(conflict.recordID)) } label: {
                    HStack(spacing: 12) {
                        SettingsLines(
                            title: SyncWords.title(conflict.local ?? conflict.remote ?? conflict.base),
                            detail: conflict.local == nil || conflict.remote == nil ? "Deleted on one side, changed on the other" : "Changed here and in iCloud",
                            detailColor: DesignSystem.Palette.warning
                        )
                        Image(systemName: "chevron.right")
                            .phoneSymbol(11, weight: .medium)
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .frame(minWidth: 16)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func safety(_ backup: BackupEntry) -> some View {
        SettingsSection(title: "Safety") {
            SettingsLines(
                title: "Backup before syncing",
                detail: backup.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
            )
            .padding(.horizontal, 16)
            .frame(minHeight: 60)
            .accessibilityElement(children: .combine)
        }
    }
}

enum SyncTimes {
    /// "Just now", "5 min ago".
    static func ago(_ date: Date, now: Date, locale: Locale) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
