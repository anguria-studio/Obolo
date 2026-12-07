import Foundation
import IMAPCommands
import NIOCore
import NIOIMAP
import NIOPosix
import NIOSSL
import OSLog

// Domain types, errors, error classification, and folder/envelope models for the IMAP reader.

/// One email account Import reads.
///
/// The password stays in memory, for the connection only: it is left out of every description,
/// mirror and error, and is never logged or written.
public struct EmailAccount: Sendable, Equatable {
    public var host: String
    public var port: Int = 993
    public var username: String
    public var password: String
    /// The account's own address: the mailbox owner, never a merchant.
    public var address: String
    /// The holder's name as the account states it, when known.
    public var holderName: String? = nil
    #if DEBUG
    /// Debug/tests only (`internal`, accessible only via `@testable import OboloImport`):
    /// a scripted server on a local socket without TLS. Compiled out of Release builds so
    /// shipping apps have no plaintext path.
    var localTestSocket: String? = nil
    #endif

    public init(host: String, port: Int = 993, username: String, password: String, address: String, holderName: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.address = address
        self.holderName = holderName
    }
}

extension EmailAccount: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "EmailAccount(\(address) at \(host):\(port))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["host": host, "port": port, "username": username, "address": address,
                                "holderName": holderName as Any], displayStyle: .struct)
    }
}

/// Why reading email failed, in terms the setup screens can put into words.
public enum EmailError: Error, Equatable, Sendable {
    /// The server refused the user name or password.
    case signInRefused(serverText: String?)
    /// The provider wants an app password rather than the account password.
    case appPasswordRequired(serverText: String?)
    /// The account or its organisation does not allow signing in with a password over IMAP.
    case passwordSignInNotAllowed(serverText: String?)
    /// The server name does not resolve.
    case serverNotFound
    /// The server could not be reached or refused the connection.
    case couldNotConnect
    /// The server did not answer in time.
    case timedOut
    /// The server's certificate failed verification. There is no way to connect anyway.
    case certificateNotTrusted
    /// The server does not speak IMAP over TLS, or answered something unexpected.
    case unexpectedServer
    /// The server said it is unavailable (BYE on connect, `[UNAVAILABLE]`).
    case serverUnavailable(serverText: String?)
    /// The connection dropped and one reconnection did not bring it back.
    case connectionLost
    /// One message could not be read: it is gone, or the server refused or garbled it.
    case messageUnavailable
    /// The server refused one read command (NO or BAD), such as a search it cannot run.
    case commandRejected
    /// A response too large or malformed for the IMAP parser. The connection is closed; the
    /// reader splits the request and tries again.
    case unreadableResponse
    /// A command outside the read-only allow-list. A programming error; never sent.
    case forbiddenCommand(String)

    /// Loses one message (or ends one dive into older mail), not the scan.
    public var isMessageLevel: Bool {
        switch self {
        case .messageUnavailable, .commandRejected, .unreadableResponse: true
        default: false
        }
    }
}

extension EmailError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .signInRefused: "The email server refused the user name or password."
        case .appPasswordRequired: "The email provider requires an app password for this account."
        case .passwordSignInNotAllowed: "This email account does not allow signing in with a password."
        case .serverNotFound: "The email server could not be found."
        case .couldNotConnect: "Obolo could not connect to the email server."
        case .timedOut: "The email server did not respond in time."
        case .certificateNotTrusted: "The email server’s certificate is not trusted."
        case .unexpectedServer: "The server did not respond as an IMAP email server."
        case .serverUnavailable: "The email server is unavailable right now."
        case .connectionLost: "The connection to the email server was lost."
        case .messageUnavailable: "An email could not be read."
        case .commandRejected: "The email server refused a request."
        case .unreadableResponse: "The email server sent a response Obolo could not read."
        case .forbiddenCommand: "Obolo stopped a request that could change your email."
        }
    }
}

/// Timeouts for one account's connection. Tests shorten them.
struct IMAPTimeouts: Sendable {
    /// Connecting, TLS and the server's greeting.
    var connect: Duration = .seconds(30)
    /// Any command, plus `perMegabyte` for each megabyte a fetch asks for.
    var command: Duration = .seconds(60)
    var perMegabyte: Duration = .seconds(15)

    static let standard = IMAPTimeouts()
}

// MARK: - Error classification

enum IMAPFailure {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "IMAP")

    /// Maps what the library, SwiftNIO and TLS throw to `EmailError`. Only type names are logged.
    static func classify(_ error: any Error, connecting: Bool) -> EmailError {
        if let error = error as? EmailError { return error }
        let mapped = map(error, connecting: connecting)
        log.notice("IMAP \(connecting ? "connect" : "command", privacy: .public) failed: \(String(reflecting: type(of: error)), privacy: .public) → \(String(describing: mapped).prefix(while: { $0 != "(" }), privacy: .public)")
        return mapped
    }

    private static func map(_ error: any Error, connecting: Bool) -> EmailError {
        switch error {
        case let error as EmailError:
            return error
        case let error as IMAPConnection.Error:
            switch error {
            case .connectionFailed(let underlying): return map(underlying, connecting: connecting)
            case .unexpectedGreeting: return .unexpectedServer
            case .connectionClosed, .missingTaggedResponse, .unknownTag: return connecting ? .unexpectedServer : .connectionLost
            }
        case is ByteToMessageDecoderError.PayloadTooLargeError:
            return connecting ? .unexpectedServer : .unreadableResponse
        case is IMAPDecoderError:
            return connecting ? .unexpectedServer : .unreadableResponse
        case let error as NIOSSLError:
            switch error {
            case .handshakeFailed(let underlying):
                return String(describing: underlying).contains("CERTIFICATE_VERIFY_FAILED") ? .certificateNotTrusted : .unexpectedServer
            case .unableToValidateCertificate, .noCertificateToValidate, .cannotMatchULabel:
                return .certificateNotTrusted
            case .uncleanShutdown:
                return connecting ? .unexpectedServer : .connectionLost
            default:
                return connecting ? .unexpectedServer : .connectionLost
            }
        case let error as NIOSSLExtraError:
            if case .failedToValidateHostname = error { return .certificateNotTrusted }
            return .couldNotConnect
        case let error as NIOConnectionError:
            if error.connectionErrors.isEmpty, error.dnsAError != nil || error.dnsAAAAError != nil { return .serverNotFound }
            if error.connectionErrors.contains(where: { failure in
                if case ChannelError.connectTimeout = failure.error { return true }
                return false
            }) {
                return .timedOut
            }
            return .couldNotConnect
        case is SocketAddressError:
            return .serverNotFound
        case let error as ChannelError:
            if case .connectTimeout = error { return .timedOut }
            return connecting ? .couldNotConnect : .connectionLost
        case is IOError:
            return connecting ? .couldNotConnect : .connectionLost
        default:
            return connecting ? .couldNotConnect : .connectionLost
        }
    }

    /// The error for a refused LOGIN, from the response code where the server sends one and
    /// otherwise from what its text says. The server's text is kept, without the password.
    static func signIn(_ text: ResponseText, password: String) -> EmailError {
        let shown = serverText(text.text, password: password)
        let words = text.text.lowercased()
        if words.matchesRegex(#"\b(?:app(?:lication)?[- ]specific password|app[- ]passwords?|application passwords?)\b"#) {
            return .appPasswordRequired(serverText: shown)
        }
        switch text.code {
        case .authorizationFailed?, .privacyRequired?, .contactAdmin?, .noPermission?:
            return .passwordSignInNotAllowed(serverText: shown)
        case .unavailable?:
            return .serverUnavailable(serverText: shown)
        default:
            break
        }
        if words.matchesRegex(#"web ?browser|web login|webalert|log ?in via|sign ?in via|basic ?auth\w*|legacy ?auth\w*|less secure|not enabled for imap|imap (?:access )?(?:is )?(?:disabled|not enabled|not allowed)|oauth|modern auth"#) {
            return .passwordSignInNotAllowed(serverText: shown)
        }
        return .signInRefused(serverText: shown)
    }

    /// At most 200 characters of the server's text, with the password and control/bidi characters removed.
    static func serverText(_ text: String, password: String) -> String? {
        var cleaned = text
        if !password.isEmpty { cleaned = cleaned.replacingOccurrences(of: password, with: "•••") }
        let scalars = cleaned.unicodeScalars.compactMap { scalar -> UnicodeScalar? in
            if CharacterSet.controlCharacters.contains(scalar) {
                return (scalar == "\n" || scalar == "\r" || scalar == "\t") ? " " : nil
            }
            // Strip Unicode bidirectional override/isolate controls (e.g. U+202E RLO).
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
                || scalar.value == 0x200E || scalar.value == 0x200F || scalar.value == 0x061C {
                return nil
            }
            return scalar
        }
        cleaned = String(String.UnicodeScalarView(scalars))
            .replacingRegex(#"\s+"#, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(200))
    }
}

// MARK: - Folders and envelopes

/// One folder as the server lists it.
struct IMAPFolder: Sendable, Hashable {
    /// The name as the server spells it (modified UTF-7), sent back as is.
    let name: [UInt8]
    /// Decoded path components, for labels and name rules.
    let components: [String]
    /// Lowercased attributes such as "\\all" and "\\noselect".
    let attributes: Set<String>

    var label: String { components.last ?? "" }

    func has(_ attribute: String) -> Bool { attributes.contains(attribute.lowercased()) }

    /// Gmail's All Mail, found by its `\All` flag (its name is localised): only it is read.
    /// Otherwise every selectable folder except trash, junk, drafts and sent mail (by flag, and by
    /// the names `ScanMailbox` excludes for Apple Mail), and virtual views of flagged mail.
    static func select(_ folders: [IMAPFolder]) -> [IMAPFolder] {
        var seen = Set<[UInt8]>()
        let unique = folders.filter { seen.insert($0.name).inserted }
        let selectable = unique.filter { !$0.has("\\Noselect") && !$0.has("\\NonExistent") }
        if let all = selectable.first(where: { $0.has("\\All") }) { return [all] }
        let skipped = ["\\Trash", "\\Junk", "\\Drafts", "\\Sent", "\\Flagged", "\\Important"]
        return selectable.filter { folder in
            !skipped.contains(where: folder.has) &&
                !folder.components.flatMap { $0.split(separator: "/").map(String.init) }
                    .contains(where: ScanMailbox.isExcludedName)
        }
    }
}

/// What a listing reads of one message.
struct IMAPEnvelope: Sendable, Equatable {
    let uid: UInt32
    /// INTERNALDATE: when the server received the message.
    let date: Date
    /// Message-ID without angle brackets, nil when the message has none.
    let messageID: String?
    let subject: String
    /// "Name <address>".
    let from: String
    let to: String
    let size: Int
    /// The Date header as sent, for the fallback identity.
    let sentDate: String?

    /// The id a scan knows the message by: its Message-ID, so a message filed in several
    /// folders (or accounts) is one message. Without one, a digest of what any copy shares.
    var scanID: String {
        if let messageID, !messageID.isEmpty { return messageID }
        let basis = [from.lowercased(), subject, sentDate ?? String(Int(date.timeIntervalSince1970)), String(size)].joined(separator: "\n")
        return "nomsgid-" + EmailDigest.hex(basis)
    }
}

enum EmailDigest {
    /// 16 hex digits of FNV-1a over UTF-8: stable across launches, unlike `hashValue`.
    static func hex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return String(format: "%016llx", hash)
    }
}
