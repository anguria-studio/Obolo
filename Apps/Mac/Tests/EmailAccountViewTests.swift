import OboloImport
import SwiftUI
import Testing

@MainActor
@Suite("Email account setup")
struct EmailAccountViewTests {
    @Test("The first layout reaches the password field for every provider", arguments: EmailProvider.ID.allCases)
    func firstLayout(providerID: EmailProvider.ID) {
        // MailImport starts with an in-memory account store and offline DNS.
        let mailImport = MailImport()
        let provider = EmailProvider.with(providerID)
        mailImport.setup.open(EmailAccountForm(address: "ada@example.com", provider: provider))

        // Lay out the real rows before onAppear has a chance to initialize their progress.
        let view = EmailAccountView(mailImport: mailImport).frame(width: 720, height: 640)
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        #expect(hasPasswordField(in: host))
    }

    private func hasPasswordField(in view: NSView) -> Bool {
        if view is NSSecureTextField { return true }
        for child in view.subviews where hasPasswordField(in: child) { return true }
        return false
    }
}
