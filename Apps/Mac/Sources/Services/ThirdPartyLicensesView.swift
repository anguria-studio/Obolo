import Foundation
import SwiftUI

/// Loads and displays bundled third-party open-source license texts (`SwiftNIO-IMAP.txt`,
/// `Sparkle.txt`, `Geist-OFL.txt`) for whichever packages this edition ships.
struct ThirdPartyLicense: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let text: String

    private static let candidates: [(resource: String, subdirectory: String?, title: String)] = [
        ("SwiftNIO-IMAP", nil, "SwiftNIO IMAP & Dependencies"),
        ("Sparkle", nil, "Sparkle"),
        ("Geist-OFL", nil, "Geist Font Family"),
        ("Geist-OFL", "Fonts", "Geist Font Family"),
    ]

    static func loadBundled(from bundle: Bundle = .main) -> [ThirdPartyLicense] {
        var seen = Set<String>()
        var loaded = [ThirdPartyLicense]()
        for entry in candidates {
            guard !seen.contains(entry.resource),
                  let url = bundle.url(forResource: entry.resource, withExtension: "txt", subdirectory: entry.subdirectory),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            seen.insert(entry.resource)
            loaded.append(ThirdPartyLicense(id: entry.resource, title: entry.title, text: text))
        }
        return loaded
    }
}

struct ThirdPartyLicensesView: View {
    @State private var licenses: [ThirdPartyLicense] = ThirdPartyLicense.loadBundled()
    @State private var selectedID: String?

    var body: some View {
        NavigationSplitView {
            List(licenses, selection: $selectedID) { license in
                Text(license.title)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 13))
                    .tag(license.id)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
        } detail: {
            if let current = licenses.first(where: { $0.id == selectedID }) ?? licenses.first {
                ScrollView {
                    Text(current.text)
                        .font(DSFonts.font(DSFonts.monoRegular, size: 11.5))
                        .foregroundStyle(DS.Palette.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                }
                .background(DS.Palette.bg100)
            } else {
                Text("No third-party licenses bundled in this build.")
                    .font(DSFonts.font(DSFonts.sansRegular, size: 13))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DS.Palette.bg100)
            }
        }
        .frame(minWidth: 680, minHeight: 460)
        .preferredColorScheme(.dark)
        .onAppear {
            if selectedID == nil { selectedID = licenses.first?.id }
        }
    }
}
