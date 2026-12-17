import SwiftUI

/// Settings › Licenses: displays third-party open-source license texts bundled in the app.
struct LicensesPage: View {
    private let licenses = License.bundled()

    var body: some View {
        SettingsPage("Licenses") {
            if licenses.isEmpty {
                SettingsSection {
                    Text(verbatim: "No third-party licenses found.")
                        .font(DesignSystem.font(.sans, 14))
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(licenses) { license in
                    SettingsSection(title: "\(license.name) · \(license.subtitle)") {
                        Text(verbatim: license.text)
                            .font(DesignSystem.font(.mono, 11.5))
                            .foregroundStyle(DesignSystem.Palette.inkMuted)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}
