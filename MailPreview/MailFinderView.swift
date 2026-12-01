import AppKit
import SwiftUI
import OboloCore

struct MailFinderView: View {
    let model: AppModel
    @State private var finder = MailFinder()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Find subscriptions", systemImage: "envelope.open")
                .font(.title2.weight(.semibold))
            switch finder.phase {
            case .connect, .connecting:
                Text("Connect Apple Mail").dsStyle(.heading)
                Text("Choose a mail account to look for subscription receipts and renewals. Apple’s model reads the messages on this Mac. You review each suggestion before saving it.")
                Button(finder.phase == .connecting ? "Waiting for Mail…" : "Connect Apple Mail") { finder.connect() }
                    .buttonStyle(DSPrimaryButtonStyle(height: 34))
                    .disabled(finder.phase == .connecting)
                Text("macOS will ask for permission to control Mail. This preview uses that permission to read messages.").foregroundStyle(.secondary)
                accountSetup
                Spacer()
            case .choose:
                Text("Choose an account").dsStyle(.heading)
                if finder.accounts.isEmpty {
                    Text("Apple Mail hasn’t returned any accounts. Add Google in Internet Accounts, enable Mail, and wait for your inbox to sync.")
                } else {
                    Picker("Mail account", selection: Binding(get: { finder.selectedID }, set: finder.chooseAccount)) {
                        Text("Select an account").tag(nil as String?)
                        ForEach(finder.accounts) { account in
                            Text(account.address.isEmpty ? account.name : "\(account.name) · \(account.address)").tag(Optional(account.id))
                        }
                    }
                    if finder.checkingFolders {
                        HStack { ProgressView().controlSize(.small); Text("Checking folder access…") }
                    } else if !finder.mailboxes.isEmpty {
                        let scope = finder.mailboxes.count == 1 ? finder.mailboxes[0].label : "\(finder.mailboxes.count) folders"
                        Label("Ready to search · \(scope)", systemImage: "checkmark.circle")
                    } else if finder.selectedID != nil {
                        Button("Refresh folder list") { finder.chooseAccount(finder.selectedID) }
                    }
                    Text("Obolo checks the past 13 months of mail available in Apple Mail. It looks for billing subjects and reads matching messages and billing PDFs, newest first.")
                    Text("If Mail is downloading messages, wait for it to finish to include older receipts.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Find subscriptions") { finder.scan() }
                        .buttonStyle(DSPrimaryButtonStyle(height: 34))
                        .disabled(finder.checkingFolders || finder.mailboxes.isEmpty)
                }
                accountSetup
                Button("Refresh accounts") { finder.connect() }
                Spacer()
            case .scanning, .finished, .stopped, .incomplete:
                VStack(alignment: .leading, spacing: 3) {
                    Text(finder.dateRange)
                    if !finder.mailboxes.isEmpty {
                        Text(finder.mailboxes.count == 1 ? finder.mailboxes[0].label : "\(finder.mailboxes.count) mailboxes")
                            .help(finder.mailboxes.map { $0.path.joined(separator: " / ") }.joined(separator: "\n"))
                    }
                }.font(.callout).foregroundStyle(.secondary)
                HStack {
                    if finder.phase == .scanning {
                        ProgressView().controlSize(.small)
                        Text(finder.detail)
                        Spacer()
                        Button("Stop") { finder.cancel() }
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            if finder.phase == .finished {
                                Label("Scan complete · \(finder.suggestionCount)", systemImage: "checkmark.circle")
                                    .font(.headline)
                                Text(finder.scanSummary)
                            } else {
                                Text(finder.phase == .stopped ? "Scan stopped" : "Scan incomplete").font(.headline)
                                if finder.total > 0 { Text("\(finder.checked) of \(finder.total) billing messages processed") }
                            }
                        }
                        Spacer()
                        Button("New scan") { finder.connect() }
                    }
                }
                if finder.skipped > 0 {
                    Text(finder.skipped == 1 ? "1 message couldn’t be analyzed." : "\(finder.skipped) messages couldn’t be analyzed.").foregroundStyle(.secondary)
                }
                if finder.suggestions.isEmpty && finder.phase == .incomplete {
                    Spacer()
                } else if finder.suggestions.isEmpty {
                    Spacer()
                    Text(finder.phase == .scanning ? "Suggestions will appear here as they’re found." : "No subscription suggestions from the messages checked.")
                        .frame(maxWidth: .infinity).foregroundStyle(.secondary)
                    if finder.phase == .finished && finder.subjectCount == 0 {
                        Text("If you just added Gmail, wait for the inbox to sync in Apple Mail, then choose New scan.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(finder.suggestions) { item in card(item) }
                        }
                    }
                }
            }
            if finder.unavailableFolders > 0 {
                Text("Some folders were unavailable in Apple Mail. You can refresh after Mail finishes syncing.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let error = finder.error {
                Text(error).foregroundStyle(.primary).textSelection(.enabled)
            }
        }
        .padding(24)
        .frame(minWidth: 475, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Palette.bg100)
        .onDisappear { finder.disconnect() }
    }

    private var accountSetup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("To add Gmail, open Internet Accounts, choose Google, and enable Mail.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Open Internet Accounts…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!)
            }
            .buttonStyle(.link)
        }
    }

    private func card(_ item: MailSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(item.name).font(.headline)
                Spacer()
                Text(item.date, style: .date).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.subject).font(.subheadline)
            Text("“\(item.excerpt)”").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Text(label(item.event)).font(.caption)
                Spacer()
                if model.document.subscriptions.contains(where: { $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame }) {
                    Text("In your library").foregroundStyle(.secondary)
                } else if item.event != .cancelled {
                    Button("Review and add…") {
                        MainWindowPresenter.present { openWindow(id: OboloWindow.main) }
                        model.presentAdd(prefill: item.prefill)
                    }
                    .disabled(model.isFormPresented || !model.isLoaded)
                }
            }
        }
        .padding(14).dsPanel()
    }

    private func label(_ event: MailEvent) -> String {
        switch event {
        case .ongoing: "Recurring service"
        case .trial: "Trial"
        case .cancelled: "Cancellation"
        case .billingProblem: "Payment issue"
        }
    }
}
