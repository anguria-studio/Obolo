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
            case .connect, .connecting, .authorizingGmail:
                Text("Connect your email").dsStyle(.heading)
                Text("Find receipts and renewals from the past 13 months. Apple’s model checks the evidence on this Mac. You review each suggestion before saving it.")
                if finder.phase == .authorizingGmail {
                    HStack { ProgressView().controlSize(.small); Text("Waiting for Google sign-in…") }
                    Button("Cancel") { finder.disconnect() }
                } else {
                    Button("Connect Gmail") { finder.connectGmail() }
                        .buttonStyle(DSPrimaryButtonStyle(height: 34))
                        .disabled(finder.phase == .connecting)
                    Text("Sign in with Google for read-only access to Gmail, including archived receipts.")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Button(finder.phase == .connecting ? "Waiting for Mail…" : "Connect Apple Mail") { finder.connect() }
                        .disabled(finder.phase == .connecting)
                    Text("Use an account that has already synced to Apple Mail on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            case .gmailReady:
                Text("Gmail connected").dsStyle(.heading)
                if let address = finder.gmailAddress { Label(address, systemImage: "checkmark.circle") }
                Text("Obolo searches 13 months of Gmail for billing subjects, payment phrases such as “amount paid,” and named plans such as “Claude Pro.” It checks matching messages and billing PDFs for renewals, paid plans, trials and cancellations.")
                Button("Find subscriptions") { finder.scan() }
                    .buttonStyle(DSPrimaryButtonStyle(height: 34))
                Button("Disconnect") { finder.disconnect() }
                Text("This preview keeps the sign-in session in memory while this window is open.")
                    .font(.callout).foregroundStyle(.secondary)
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
                HStack {
                    Button("Refresh accounts") { finder.connect() }
                    Button("Choose another connection") { finder.disconnect() }
                }
                Spacer()
            case .scanning, .finished, .stopped, .incomplete:
                VStack(alignment: .leading, spacing: 3) {
                    Text(finder.dateRange)
                    if let address = finder.gmailAddress {
                        Text("Gmail · \(address)")
                    } else if !finder.mailboxes.isEmpty {
                        Text(finder.mailboxes.count == 1 ? finder.mailboxes[0].label : "\(finder.mailboxes.count) mailboxes")
                            .help(finder.mailboxes.map { $0.path.joined(separator: " / ") }.joined(separator: "\n"))
                    }
                }.font(.callout).foregroundStyle(.secondary)
                HStack {
                    if finder.phase == .scanning {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finder.detail)
                            if !finder.suggestions.isEmpty {
                                Text("Older receipts may add price changes. Reopen a review after the scan to include them.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Stop") { finder.cancel() }
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            if finder.phase == .finished {
                                Label("Scan complete · \(finder.suggestionCount)", systemImage: "checkmark.circle")
                                    .font(.headline)
                                Text(finder.scanSummary)
                                if finder.gmailAddress != nil { searchExplanation }
                            } else {
                                Text(finder.phase == .stopped ? "Scan stopped" : "Scan incomplete").font(.headline)
                                if finder.total > 0 { Text("\(finder.checked) of \(finder.total) billing messages processed") }
                            }
                        }
                        Spacer()
                        Button("New scan") { finder.newScan() }
                    }
                }
                if finder.skipped > 0 {
                    DisclosureGroup(finder.skipped == 1 ? "1 message couldn’t be analyzed." : "\(finder.skipped) messages couldn’t be analyzed.") {
                        ForEach(finder.skipReasons.keys.sorted(), id: \.self) { reason in
                            Text("\(reason) · \(finder.skipReasons[reason, default: 0])")
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                if finder.suggestions.isEmpty && finder.phase == .incomplete {
                    Spacer()
                } else if finder.suggestions.isEmpty {
                    Spacer()
                    Text(finder.phase == .scanning ? "Suggestions will appear here as they’re found." : "No subscription suggestions from the messages checked.")
                        .frame(maxWidth: .infinity).foregroundStyle(.secondary)
                    if finder.phase == .finished && finder.gmailAddress == nil && finder.subjectCount == 0 {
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

    private var searchExplanation: some View {
        DisclosureGroup("What did Obolo look for?") {
            Text("Gmail matched billing words in subjects, attachment names and messages. Obolo checks the results on this Mac and groups related receipts and billing notices into a history for each service. Open the history to see the evidence for each event.")
                .font(.callout).foregroundStyle(.secondary)
        }.font(.callout)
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

    private func card(_ history: MailProductHistory) -> some View {
        let matches = libraryMatches(history)
        let name = MailProductHistory.canonicalProductName(history.name)
        let hasOtherGroups = finder.suggestions.contains {
            $0.id != history.id &&
            MailProductHistory.canonicalProductName($0.name).localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        let prefill = history.prefill
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 4) {
                Text(history.name).font(.headline)
                if let plan = history.currentPlan, plan.localizedCaseInsensitiveCompare(history.name) != .orderedSame {
                    Text(plan).font(.subheadline)
                }
                if let domain = Subscription.normalizedDomain(history.website?.absoluteString) {
                    Text(domain).font(.callout).foregroundStyle(.secondary)
                }
                if let account = history.accountLabel {
                    Text(account).font(.callout).foregroundStyle(.secondary)
                } else if hasOtherGroups {
                    Text("Account unconfirmed").font(.callout).foregroundStyle(.secondary)
                }
                if let event = history.latestEvent {
                    Text(label(event.suggestion.event)).font(.caption).foregroundStyle(.secondary)
                }
                if let price = prefill.price, let currency = prefill.currency {
                    let amount = MoneyFormatting.amount(price, currency: currency)
                    let cadence = prefill.cycle.map { " \($0.perUnitSuffix)" } ?? ""
                    if prefill.reviewLastPayment {
                        Text("Last paid \(amount) · confirm during review").font(.callout)
                    } else {
                        Text("Recurring \(amount)\(cadence)").font(.callout)
                    }
                    if prefill.priceTimeline.count > 1 {
                        let changes = prefill.priceTimeline.count - 1
                        Text(changes == 1 ? "1 price change to review" : "\(changes) price changes to review")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if history.latestEvent?.suggestion.event != .cancelled {
                    if let cycle = prefill.cycle {
                        Text(cycle.displayName).font(.callout)
                    }
                    Text("Recurring price unconfirmed · enter it during review")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let payment = history.latestPayment, let facts = payment.facts {
                    let amount = MoneyFormatting.amount(facts.amountPaid, currency: facts.currency)
                    let date = payment.suggestion.date.formatted(date: .abbreviated, time: .omitted)
                    Text("Last paid \(amount) · \(date)").font(.callout)
                }
                if let previous = history.findings.lazy.compactMap({ $0.facts?.previousPlan }).first {
                    Text("Plan change from \(previous)").font(.callout).foregroundStyle(.secondary)
                }
            }
            DisclosureGroup("Billing history (\(history.findings.count))") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(history.findings) { finding in
                        Divider()
                        historyRow(finding)
                    }
                }
                .padding(.top, 6)
            }
            if !matches.isEmpty {
                Text(matches.count == 1
                     ? "Possible library match · \(matches[0].name)"
                     : "\(matches.count) possible matches in your library")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if matches.count == 1, let match = matches.first {
                    Button("Open existing…") { openExisting(match) }
                } else if matches.count > 1 {
                    Menu("Open existing…") {
                        ForEach(matches) { match in
                            Button {
                                openExisting(match)
                            } label: {
                                let amount = MoneyFormatting.amount(match.price, currency: match.currency)
                                Text("\(match.name) · \(amount)")
                            }
                        }
                    }
                }
                if history.latestEvent?.suggestion.event != .cancelled {
                    let reviewTitle = matches.isEmpty && !hasOtherGroups ? "Review and add…" : "Review separate subscription…"
                    Button(finder.phase == .scanning && matches.isEmpty && !hasOtherGroups ? "Review results so far…" : reviewTitle) {
                        MainWindowPresenter.present { openWindow(id: OboloWindow.main) }
                        model.presentAdd(prefill: prefill)
                    }
                }
            }
            .disabled(model.isFormPresented || !model.isLoaded)
        }
        .padding(14).dsPanel()
    }

    private func historyRow(_ finding: MailFinding) -> some View {
        let item = finding.suggestion
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(finding.plan).font(.subheadline.weight(.medium))
                Spacer()
                Text(item.date, style: .date).font(.caption).foregroundStyle(.secondary)
            }
            if let facts = finding.facts {
                Text("Paid \(MoneyFormatting.amount(facts.amountPaid, currency: facts.currency))")
                    .font(.callout)
                if let previous = facts.previousPlan {
                    Text("Plan change from \(previous)").font(.caption).foregroundStyle(.secondary)
                }
                if facts.isAdjusted {
                    Text("Includes a billing adjustment").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(label(item.event)).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.subject).font(.callout)
            if let sourceURL = finding.sourceURL {
                Link("Open email", destination: sourceURL)
                    .font(.callout)
                    .accessibilityHint(Text(item.subject))
            }
            Text("“\(item.excerpt)”")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func libraryMatches(_ history: MailProductHistory) -> [Subscription] {
        let names = Set(([history.name] + history.findings.map(\.plan)).map {
            MailProductHistory.canonicalProductName($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        })
        let domain = Subscription.normalizedDomain(history.website?.absoluteString)
        return model.document.subscriptions.filter {
            // A website can be shared by multiple products, so it only breaks ties between names.
            names.contains(MailProductHistory.canonicalProductName($0.name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))
        }.sorted {
            let firstMatchesDomain = domain != nil && $0.effectiveDomain == domain
            let secondMatchesDomain = domain != nil && $1.effectiveDomain == domain
            if firstMatchesDomain != secondMatchesDomain {
                return firstMatchesDomain
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func openExisting(_ subscription: Subscription) {
        MainWindowPresenter.present { openWindow(id: OboloWindow.main) }
        model.presentEdit(subscription.id)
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
