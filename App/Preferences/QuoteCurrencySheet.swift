import OboloCore
import SwiftUI

/// Which currency iCloud's rate was typed in, when it came from an older Obolo without
/// one. Only the user knows, so every currency can be found here.
struct QuoteCurrencySheet: View {
    let conflict: SyncConflict
    /// The likely ones, first.
    let familiar: [String]
    /// Every currency, the likely ones first.
    let all: [String]
    /// The library here, to say what keeping the rate does to it.
    let document: SyncedDocument
    let cancel: () -> Void
    /// What keeping it does, as shown.
    let use: (SyncRateChoice) -> Void

    @State private var search = ""
    @State private var picked: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which currency was this rate typed in?").font(.title2.bold())
            Text("The iCloud rate, \(syncRecordSummary(conflict.remote)), came from an older Obolo without its currency. To use it, pick the currency it was typed in.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Search currencies", text: $search)
                .textFieldStyle(.roundedBorder)
            List(selection: $picked) {
                if search.isEmpty {
                    Section("Likely") { rows(conflict.quoteChoices(from: familiar)) }
                    Section("All currencies") { rows(conflict.quoteChoices(from: all).filter { !familiar.contains($0) }) }
                } else {
                    rows(matches)
                }
            }
            .frame(minHeight: 220)
            if let kept {
                ForEach(kept.effects, id: \.self) { effect in
                    Text(effect.text(locale: .current)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(picked.map { "Use iCloud, in \($0)" } ?? "Use iCloud") {
                    if let kept { use(kept) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(kept == nil)
            }
        }
        .padding(20)
        .frame(width: 420, height: 480)
    }

    private var kept: SyncRateChoice? {
        picked.flatMap { conflict.keepingRemoteRate(quotedIn: $0, in: document) }
    }

    private var matches: [String] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return conflict.quoteChoices(from: all).filter {
            $0.localizedCaseInsensitiveContains(query) || Self.name($0).localizedCaseInsensitiveContains(query)
        }
    }

    private func rows(_ codes: [String]) -> some View {
        ForEach(codes, id: \.self) { code in
            HStack {
                Text(code).monospaced()
                Text(Self.name(code)).foregroundStyle(.secondary)
            }
            .tag(code)
        }
    }

    private static func name(_ code: String) -> String {
        Locale.current.localizedString(forCurrencyCode: code) ?? ""
    }
}
