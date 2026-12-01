import AppKit
import OSLog
@preconcurrency import AppAuth
@preconcurrency import AppAuthCore

struct GoogleDesktopClient: Decodable {
    let client_id: String
    let client_secret: String

    static func decode(_ data: Data) throws -> Self {
        struct File: Decodable { let installed: GoogleDesktopClient }
        guard let client = try? JSONDecoder().decode(File.self, from: data).installed,
              client.client_id.hasSuffix(".apps.googleusercontent.com"), !client.client_secret.isEmpty else {
            throw FinderError("Obolo needs a Google Desktop app OAuth client configuration.")
        }
        return client
    }

    static func load() throws -> Self {
        guard let url = Bundle.main.url(forResource: "GoogleDesktopClient", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            throw FinderError("The Google Desktop app client hasn’t been configured for this preview.")
        }
        return try decode(data)
    }
}

@MainActor
final class GmailAuthorization {
    static let scope = "https://www.googleapis.com/auth/gmail.readonly"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "GmailSignIn")
    private var listener: OIDRedirectHTTPHandler?
    private var authState: OIDAuthState?

    func connect() async throws {
        disconnect()
        let client = try GoogleDesktopClient.load()
        let handler = OIDRedirectHTTPHandler(successURL: nil)
        var listenerError: NSError?
        let redirect = handler.startHTTPListener(&listenerError)
        if listenerError != nil { throw FinderError("Obolo couldn’t open the local sign-in callback. Try connecting again.") }
        listener = handler
        defer {
            handler.currentAuthorizationFlow = nil
            handler.cancelHTTPListener()
            if listener === handler { listener = nil }
        }
        let request = Self.request(client: client, redirect: redirect)
        // The Desktop client returns to a random loopback port in the default browser.
        let result: OIDAuthState = try await withCheckedThrowingContinuation { continuation in
            handler.currentAuthorizationFlow = OIDAuthState.authState(byPresenting: request) { state, error in
                if let state, state.isAuthorized {
                    continuation.resume(returning: state)
                } else {
                    let failure = error as NSError?
                    Self.log.error("Google sign-in ended. Domain: \(failure?.domain ?? "unknown", privacy: .public). Code: \(failure?.code ?? 0).")
                    let message = failure?.domain == OIDOAuthTokenErrorDomain
                        ? "Google rejected the desktop client’s token exchange. Check the preview’s OAuth configuration."
                        : "Google sign-in didn’t finish. Connect again using the registered test account and allow read-only access to Gmail."
                    continuation.resume(throwing: FinderError(message))
                }
            }
        }
        try Task.checkCancellation()
        guard listener === handler else { throw CancellationError() }
        authState = result
    }

    static func request(client: GoogleDesktopClient, redirect: URL) -> OIDAuthorizationRequest {
        let configuration = OIDServiceConfiguration(
            authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!)
        return OIDAuthorizationRequest(configuration: configuration, clientId: client.client_id,
            clientSecret: client.client_secret, scopes: [Self.scope], redirectURL: redirect,
            responseType: OIDResponseTypeCode, additionalParameters: ["access_type": "offline", "prompt": "select_account consent"])
    }

    func accessToken(forceRefresh: Bool) async throws -> String {
        guard let authState else { throw GmailAPIError(status: 401, data: Data()) }
        if forceRefresh { authState.setNeedsTokenRefresh() }
        return try await withCheckedThrowingContinuation { continuation in
            authState.performAction { accessToken, _, error in
                if let accessToken {
                    continuation.resume(returning: accessToken)
                } else {
                    let failure = error as NSError?
                    let underlying = failure?.userInfo[NSUnderlyingErrorKey] as? NSError
                    if let network = [failure, underlying].compactMap({ $0 }).first(where: { $0.domain == NSURLErrorDomain }) {
                        continuation.resume(throwing: URLError(URLError.Code(rawValue: network.code)))
                    } else if let server = [failure, underlying].compactMap({ $0 }).first(where: { $0.domain == OIDHTTPErrorDomain && (500...599).contains($0.code) }) {
                        continuation.resume(throwing: GmailAPIError(status: server.code, data: Data()))
                    } else {
                        continuation.resume(throwing: GmailAPIError(status: 401, data: Data()))
                    }
                }
            }
        }
    }

    func disconnect() {
        listener?.cancelHTTPListener()
        listener = nil
        authState = nil
    }
}
