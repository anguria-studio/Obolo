import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import Synchronization
@testable import OboloImport

// A scripted IMAP server for tests: an in-memory mailbox served over a local (Unix domain)
// socket, without TLS, through the reader's test-only endpoint (`EmailAccount.localTestSocket`,
// compiled with OBOLO_IMAP_TESTING). It speaks enough IMAP4rev1 for the reader: CAPABILITY,
// LOGIN, LIST, EXAMINE, UID SEARCH (SINCE, BEFORE, FROM, X-GM-RAW, CHARSET, RETURN (ALL),
// sequence sets), UID FETCH (UID, INTERNALDATE, ENVELOPE, RFC822.SIZE, BODYSTRUCTURE,
// BODY.PEEK[section]<partial>), NOOP and LOGOUT. Anything else is answered BAD and recorded.
// Sample data only: invented brands, people and example.com-style addresses.

/// One MIME part of a sample message: a leaf with its transfer-encoded body, a multipart, or an
/// attached message.
indirect enum TestPart: Sendable {
    case leaf(type: String, subtype: String, parameters: [(String, String)] = [], encoding: String = "7bit",
              body: Data, disposition: String? = nil, dispositionParameters: [(String, String)] = [])
    case multipart(String, [TestPart])
    case message(subject: String, TestPart)

    static func text(_ subtype: String, _ body: String, charset: String = "utf-8", encoding: String = "7bit") -> TestPart {
        .leaf(type: "text", subtype: subtype, parameters: [("charset", charset)], encoding: encoding, body: Data(body.utf8))
    }

    static func encoded(_ subtype: String, _ bytes: Data, charset: String, encoding: String) -> TestPart {
        .leaf(type: "text", subtype: subtype, parameters: [("charset", charset)], encoding: encoding, body: bytes)
    }

    static func pdf(_ filename: String, _ bytes: Data, type: String = "application", subtype: String = "pdf") -> TestPart {
        .leaf(type: type, subtype: subtype, parameters: [("name", filename)], encoding: "base64",
              body: Data(bytes.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]).utf8),
              disposition: "attachment", dispositionParameters: [("filename", filename)])
    }
}

struct TestMail: Sendable {
    var uid: UInt32
    var date: Date
    /// With angle brackets, as in the header. Nil: the message has none.
    var messageID: String?
    var fromName: String?
    var from: String
    var to: String = "Ada Rowe <ada.rowe@example.com>"
    /// The Subject header as sent (it may hold RFC 2047 words).
    var subject: String
    /// Sends the subject as an IMAP literal.
    var subjectAsLiteral = false
    var body: TestPart
    /// Matched by any X-GM-RAW search.
    var narrowed = false
}

struct TestFolder: Sendable {
    /// As the server spells it (modified UTF-7).
    var name: String
    var attributes: [String] = []
    var uidValidity: UInt32 = 7
    var mails: [TestMail] = []
}

final class ScriptedIMAPServer: Sendable {
    struct Script: Sendable {
        var capabilities = ["IMAP4rev1"]
        var greeting: String? = nil
        var username = "ada.rowe@example.com"
        var password = "Tr0ub4dor&3-sample"
        /// LOGIN's tagged answer when it fails, after the tag: "NO [AUTHENTICATIONFAILED] …".
        var loginFailure: String? = nil
        var folders: [TestFolder] = []
        var rejectGmailRaw = false
        /// Closes the connection after this many commands on the first connection only.
        var dropFirstConnectionAfter: Int? = nil
        /// Closes every connection after this many commands.
        var dropEveryConnectionAfter: Int? = nil
        /// Accepts connections and never answers.
        var silent = false
        /// Sends this instead of a greeting.
        var garbage: String? = nil
        /// Answers above 8 KB arrive in two writes 100 ms apart, as a slow network would deliver them.
        var splitLargeResponses = false
        /// Never answers commands starting with this verb ("UID SEARCH").
        var stallOn: String? = nil
        /// Special-use flags (RFC 6154) are listed only for `LIST … RETURN (SPECIAL-USE)`.
        var specialUseOnRequest = false
        /// `LIST … RETURN (…)` is answered BAD.
        var rejectListReturn = false
        /// If set, `UID SEARCH` answers with this raw untagged response (e.g. a hostile ESEARCH range).
        var rawSearchResponse: String? = nil
        /// If set, `UID FETCH ... BODY.PEEK[...]` returns OK with no FETCH responses for these UIDs (simulating expunge).
        var expungeBeforeBodyFetch: Set<UInt32> = []
        /// If true, emits an unsolicited `FETCH (UID ... FLAGS (\Seen))` before `BODYSTRUCTURE`.
        var unsolicitedFlagsBeforeBodyStructure = false
    }

    private struct State {
        var script: Script
        var commands: [String] = []
        var connections = 0
    }

    private let state: Mutex<State>
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let channel: Mutex<Channel?> = Mutex(nil)
    private let stopped = Mutex(false)
    let socketPath: String

    init(_ script: Script) throws {
        state = Mutex(State(script: script))
        socketPath = NSTemporaryDirectory() + "imap-\(UUID().uuidString.prefix(8)).sock"
        let server = self
        do {
            let bound = try ServerBootstrap(group: group)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(Connection(server: server))
                    }
                }
                .bind(unixDomainSocketPath: socketPath, cleanupExistingSocketFile: true)
                .wait()
            channel.withLock { $0 = bound }
        } catch {
            shutdown()
            throw error
        }
    }

    deinit { shutdown() }

    /// Stops listening; safe to call more than once.
    func shutdown() {
        let shouldStop = stopped.withLock { value in
            guard !value else { return false }
            value = true
            return true
        }
        guard shouldStop else { return }
        if let bound = channel.withLock({ value in defer { value = nil }; return value }) {
            try? bound.close().wait()
        }
        try? group.syncShutdownGracefully()
        try? FileManager.default.removeItem(atPath: socketPath)
    }

    func account(password: String? = nil) -> EmailAccount {
        let script = state.withLock { $0.script }
        var account = EmailAccount(host: "imap.example.com", username: script.username, password: password ?? script.password,
                                   address: script.username, holderName: "Ada Rowe")
        account.localTestSocket = socketPath
        return account
    }

    /// Every command received, verb first ("UID FETCH 1:3 (UID ENVELOPE)"), LOGIN without its arguments.
    var commands: [String] { state.withLock { $0.commands } }
    var connections: Int { state.withLock { $0.connections } }
    func update(_ change: (inout Script) -> Void) { state.withLock { change(&$0.script) } }

    fileprivate func connected() -> (Script, Int) {
        state.withLock { state in
            state.connections += 1
            return (state.script, state.connections)
        }
    }

    fileprivate func record(_ command: String) { state.withLock { $0.commands.append(command) } }
    fileprivate var script: Script { state.withLock { $0.script } }
}

// MARK: - One connection

private final class Connection: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let server: ScriptedIMAPServer
    private var buffer = [UInt8]()
    private var pending = [UInt8]()
    private var literal = 0
    private var selected: Int?
    private var count = 0
    private var number = 0
    private var dropAfter: Int?

    init(server: ScriptedIMAPServer) { self.server = server }

    func channelActive(context: ChannelHandlerContext) {
        let (script, number) = server.connected()
        self.number = number
        dropAfter = script.dropEveryConnectionAfter ?? (number == 1 ? script.dropFirstConnectionAfter : nil)
        if script.silent { return }
        if let garbage = script.garbage {
            send(garbage, context: context)
            return
        }
        send((script.greeting ?? "* OK [CAPABILITY \(script.capabilities.joined(separator: " "))] Sample IMAP ready") + "\r\n", context: context)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        buffer += bytes.readBytes(length: bytes.readableBytes) ?? []
        while true {
            if literal > 0 {
                let take = min(literal, buffer.count)
                guard take > 0 else { return }
                pending += buffer.prefix(take)
                buffer.removeFirst(take)
                literal -= take
                continue
            }
            guard let end = crlf() else { return }
            let line = Array(buffer[..<end])
            buffer.removeFirst(end + 2)
            pending += line
            let text = String(decoding: line, as: UTF8.self)
            if let match = text.firstMatch(of: /\{(\d+)(\+?)\}$/) {
                literal = Int(match.1)!
                pending += [13, 10]
                if match.2.isEmpty { send("+ Ready for literal data\r\n", context: context) }
                continue
            }
            let command = pending
            pending = []
            handle(command, context: context)
        }
    }

    private func crlf() -> Int? {
        guard buffer.count >= 2 else { return nil }
        for index in 0..<(buffer.count - 1) where buffer[index] == 13 && buffer[index + 1] == 10 { return index }
        return nil
    }

    private func send(_ text: String, context: ChannelHandlerContext) {
        send(Array(text.utf8), context: context)
    }

    private func send(_ bytes: [UInt8], context: ChannelHandlerContext) {
        let channel = context.channel
        if server.script.splitLargeResponses, bytes.count > 8_192 {
            let cut = 8_600
            channel.writeAndFlush(ByteBuffer(bytes: bytes[..<cut]), promise: nil)
            let rest = ByteBuffer(bytes: bytes[cut...])
            channel.eventLoop.scheduleTask(in: .milliseconds(100)) { channel.writeAndFlush(rest, promise: nil) }
        } else {
            channel.writeAndFlush(ByteBuffer(bytes: bytes), promise: nil)
        }
    }

    // MARK: Commands

    private func handle(_ raw: [UInt8], context: ChannelHandlerContext) {
        var tokens = Tokens(raw)
        guard let tag = tokens.atom(), var verb = tokens.atom()?.uppercased() else { return }
        if verb == "UID", let sub = tokens.atom()?.uppercased() { verb += " " + sub }
        let script = server.script
        server.record(verb == "LOGIN" ? "LOGIN" : verb + " " + tokens.restText)
        count += 1
        if let stall = script.stallOn, verb == stall { return }
        if let dropAfter, count > dropAfter {
            context.close(promise: nil)
            return
        }
        var out = [UInt8]()
        func line(_ text: String) { out += Array((text + "\r\n").utf8) }
        switch verb {
        case "CAPABILITY":
            line("* CAPABILITY \(script.capabilities.joined(separator: " "))")
            line("\(tag) OK CAPABILITY completed")
        case "NOOP":
            line("\(tag) OK NOOP completed")
        case "LOGOUT":
            line("* BYE Logging out")
            line("\(tag) OK LOGOUT completed")
            send(out, context: context)
            context.close(promise: nil)
            return
        case "LOGIN":
            let user = tokens.string() ?? ""
            let password = tokens.string() ?? ""
            if let failure = script.loginFailure {
                line("\(tag) \(failure)")
            } else if user == script.username && password == script.password {
                line("\(tag) OK [CAPABILITY \(script.capabilities.joined(separator: " "))] LOGIN completed")
            } else {
                line("\(tag) NO [AUTHENTICATIONFAILED] Invalid credentials")
            }
        case "LIST":
            let returns = tokens.restText.uppercased().contains("RETURN")
            if returns && script.rejectListReturn {
                line("\(tag) BAD LIST RETURN not supported")
                break
            }
            let specialUse: Set<String> = ["\\all", "\\archive", "\\drafts", "\\flagged", "\\junk", "\\sent", "\\trash", "\\important"]
            for folder in script.folders {
                let attributes = folder.attributes.filter { !script.specialUseOnRequest || returns || !specialUse.contains($0.lowercased()) }
                line("* LIST (\(attributes.joined(separator: " "))) \"/\" \(quoted(folder.name))")
            }
            line("\(tag) OK LIST completed")
        case "EXAMINE":
            let name = tokens.string() ?? ""
            guard let index = script.folders.firstIndex(where: { $0.name == name || ($0.name.uppercased() == "INBOX" && name.uppercased() == "INBOX") }) else {
                selected = nil
                line("\(tag) NO [NONEXISTENT] Unknown folder")
                break
            }
            selected = index
            let folder = script.folders[index]
            line("* \(folder.mails.count) EXISTS")
            line("* 0 RECENT")
            line("* OK [UIDVALIDITY \(folder.uidValidity)] UIDs valid")
            line("* OK [UIDNEXT \((folder.mails.map(\.uid).max() ?? 0) + 1)] Predicted next UID")
            line("\(tag) OK [READ-ONLY] EXAMINE completed")
        case "UID SEARCH":
            guard let selected else { line("\(tag) BAD No folder"); break }
            search(tag: tag, tokens: &tokens, folder: script.folders[selected], script: script, line: line)
        case "UID FETCH":
            guard let selected else { line("\(tag) BAD No folder"); break }
            out += fetch(tag: tag, tokens: &tokens, folder: script.folders[selected], script: script)
        default:
            line("\(tag) BAD Command not supported by the sample server")
        }
        send(out, context: context)
    }

    private func search(tag: String, tokens: inout Tokens, folder: TestFolder, script: ScriptedIMAPServer.Script, line: (String) -> Void) {
        var keys = tokens.flatten()
        var extended = false
        if keys.first?.uppercased() == "RETURN" {
            keys.removeFirst()
            if keys.first?.uppercased() == "ALL" { keys.removeFirst() }
            extended = true
        }
        if keys.first?.uppercased() == "CHARSET" { keys.removeFirst(2) }
        var since: Date?, before: Date?, from: String?, raw: String?, sequences: ClosedRange<Int>?
        var index = 0
        while index < keys.count {
            let key = keys[index].uppercased()
            let value = index + 1 < keys.count ? keys[index + 1] : ""
            switch key {
            case "SINCE": since = Self.day(value); index += 2
            case "BEFORE": before = Self.day(value); index += 2
            case "FROM": from = value.lowercased(); index += 2
            case "X-GM-RAW":
                if script.rejectGmailRaw {
                    line("\(tag) BAD Unknown search criterion X-GM-RAW")
                    return
                }
                raw = value; index += 2
            default:
                if let match = key.wholeMatch(of: /(\d+):(\d+)/) {
                    sequences = Int(match.1)!...Int(match.2)!
                }
                index += 1
            }
        }
        var found = [UInt32]()
        for (offset, mail) in folder.mails.enumerated() {
            if let sequences, !sequences.contains(offset + 1) { continue }
            if let since, mail.date < since { continue }
            if let before, mail.date >= before { continue }
            if let from, !mail.from.lowercased().contains(from) { continue }
            if raw != nil, !mail.narrowed { continue }
            found.append(mail.uid)
        }
        if let rawSearch = script.rawSearchResponse {
            line(rawSearch.replacingOccurrences(of: "{TAG}", with: tag))
            line("\(tag) OK SEARCH completed")
            return
        }
        if extended {
            line(found.isEmpty ? "* ESEARCH (TAG \"\(tag)\") UID" : "* ESEARCH (TAG \"\(tag)\") UID ALL \(found.map(String.init).joined(separator: ","))")
        } else {
            line("* SEARCH" + found.map { " \($0)" }.joined())
        }
        line("\(tag) OK SEARCH completed")
    }

    private func fetch(tag: String, tokens: inout Tokens, folder: TestFolder, script: ScriptedIMAPServer.Script) -> [UInt8] {
        let set = Self.uids(tokens.atom() ?? "")
        let items = tokens.flatten().map { $0.uppercased() }
        let isBodyFetch = items.contains { $0.hasPrefix("BODY.PEEK[") }
        let isBodyStructureFetch = items.contains("BODYSTRUCTURE")
        var out = [UInt8]()
        for (offset, mail) in folder.mails.enumerated() where set.contains(where: { $0.contains(mail.uid) }) {
            if isBodyFetch, script.expungeBeforeBodyFetch.contains(mail.uid) { continue }
            if isBodyStructureFetch, script.unsolicitedFlagsBeforeBodyStructure {
                out += Array("* \(offset + 1) FETCH (UID \(mail.uid) FLAGS (\\Seen))\r\n".utf8)
            }
            var parts = [[UInt8]]()
            parts.append(Array("UID \(mail.uid)".utf8))
            for item in items {
                switch item {
                case "UID": continue
                case "INTERNALDATE": parts.append(Array("INTERNALDATE \"\(Self.internalDate(mail.date))\"".utf8))
                case "RFC822.SIZE": parts.append(Array("RFC822.SIZE \(Self.size(mail.body) + 400)".utf8))
                case "ENVELOPE": parts.append(Array("ENVELOPE ".utf8) + envelope(mail))
                case "BODYSTRUCTURE": parts.append(Array("BODYSTRUCTURE ".utf8) + Self.structure(mail.body, top: true))
                default:
                    guard let match = item.wholeMatch(of: /BODY\.PEEK\[([0-9.]+)\](?:<(\d+)\.(\d+)>)?/) else { continue }
                    let section = String(match.1)
                    guard var bytes = Self.section(mail.body, String(section)) else {
                        parts.append(Array("BODY[\(section)] NIL".utf8))
                        continue
                    }
                    var origin = ""
                    if let start = match.2.flatMap({ Int($0) }), let length = match.3.flatMap({ Int($0) }) {
                        bytes = Array(bytes.dropFirst(start).prefix(length))
                        origin = "<\(start)>"
                    }
                    parts.append(Array("BODY[\(section)]\(origin) {\(bytes.count)}\r\n".utf8) + bytes)
                }
            }
            out += Array("* \(offset + 1) FETCH (".utf8)
            for (index, part) in parts.enumerated() {
                if index > 0 { out.append(32) }
                out += part
            }
            out += Array(")\r\n".utf8)
        }
        out += Array("\(tag) OK FETCH completed\r\n".utf8)
        return out
    }

    // MARK: Encoding

    private func envelope(_ mail: TestMail) -> [UInt8] {
        func address(_ name: String?, _ address: String) -> [UInt8] {
            let pieces = address.split(separator: "@", maxSplits: 1).map(String.init)
            var bytes = Array("((".utf8)
            bytes += nstring(name)
            bytes += " NIL ".utf8
            bytes += quotedBytes(pieces.first ?? "")
            bytes.append(32)
            bytes += quotedBytes(pieces.count > 1 ? pieces[1] : "")
            bytes += "))".utf8
            return bytes
        }
        let toParts = mail.to.firstMatch(of: /(.*)<(.*)>/)
        let to = toParts.map { address(String($0.1).trimmingCharacters(in: .whitespaces), String($0.2)) } ?? address(nil, mail.to)
        var out = Array("(".utf8) + quotedBytes(Self.headerDate(mail.date)) + [32]
        out += mail.subjectAsLiteral ? literalBytes(mail.subject) : nstring(mail.subject)
        let from = address(mail.fromName, mail.from)
        // ENVELOPE uses the same address for From, Sender and Reply-To.
        for field in [from, from, from, to] {
            out.append(32)
            out += field
        }
        out += " NIL NIL NIL ".utf8
        out += nstring(mail.messageID) + Array(")".utf8)
        return out
    }

    private func nstring(_ value: String?) -> [UInt8] {
        guard let value else { return Array("NIL".utf8) }
        if value.utf8.contains(where: { $0 > 126 || $0 == 13 || $0 == 10 }) { return literalBytes(value) }
        return quotedBytes(value)
    }

    private func literalBytes(_ value: String) -> [UInt8] {
        Array("{\(value.utf8.count)}\r\n".utf8) + Array(value.utf8)
    }

    private func quotedBytes(_ value: String) -> [UInt8] { Array(quoted(value).utf8) }

    private func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func parameters(_ list: [(String, String)]) -> String {
        list.isEmpty ? "NIL" : "(" + list.map { "\"\($0.0)\" \"\($0.1)\"" }.joined(separator: " ") + ")"
    }

    static func structure(_ part: TestPart, top: Bool = false) -> [UInt8] {
        switch part {
        case .leaf(let type, let subtype, let parameters, let encoding, let body, let disposition, let dispositionParameters):
            let lines = body.filter { $0 == 10 }.count
            let dsp = disposition.map { "(\"\($0)\" \(Self.parameters(dispositionParameters)))" } ?? "NIL"
            let text = type.lowercased() == "text" ? " \(lines)" : ""
            return Array("(\"\(type)\" \"\(subtype)\" \(Self.parameters(parameters)) NIL NIL \"\(encoding)\" \(body.count)\(text) NIL \(dsp) NIL NIL)".utf8)
        case .multipart(let subtype, let parts):
            return Array("(".utf8) + parts.flatMap { structure($0) } + Array(" \"\(subtype)\" (\"boundary\" \"b-\(subtype)\") NIL NIL NIL)".utf8)
        case .message(let subject, let inner):
            let envelope = "(\"Mon, 1 Jun 2026 09:00:00 +0000\" \"\(subject)\" ((\"Sample\" NIL \"billing\" \"example.net\")) ((\"Sample\" NIL \"billing\" \"example.net\")) ((\"Sample\" NIL \"billing\" \"example.net\")) NIL NIL NIL NIL NIL)"
            return Array("(\"message\" \"rfc822\" NIL NIL NIL \"7bit\" \(size(inner)) \(envelope) ".utf8) + structure(inner)
                + Array(" 10 NIL NIL NIL NIL)".utf8)
        }
    }

    static func size(_ part: TestPart) -> Int {
        switch part {
        case .leaf(_, _, _, _, let body, _, _): body.count
        case .multipart(_, let parts): parts.map(size).reduce(0, +) + 200
        case .message(_, let inner): size(inner) + 300
        }
    }

    /// The encoded bytes of a section, numbered as IMAP numbers them: a single-part message's
    /// body is 1, an attached message's parts continue its number (its single body is "n.1").
    static func section(_ part: TestPart, _ section: String) -> [UInt8]? {
        let numbers = section.split(separator: ".").compactMap { Int($0) }
        if case .leaf(_, _, _, _, let body, _, _) = part { return numbers == [1] ? Array(body) : nil }
        return child(part, numbers)
    }

    private static func child(_ node: TestPart, _ numbers: [Int]) -> [UInt8]? {
        switch node {
        case .leaf(_, _, _, _, let body, _, _):
            return numbers.isEmpty ? Array(body) : nil
        case .multipart(_, let parts):
            guard let first = numbers.first, parts.indices.contains(first - 1) else { return nil }
            return child(parts[first - 1], Array(numbers.dropFirst()))
        case .message(_, let inner):
            guard !numbers.isEmpty else { return nil }
            if case .multipart = inner { return child(inner, numbers) }
            return numbers == [1] ? child(inner, []) : nil
        }
    }

    static func uids(_ text: String) -> [ClosedRange<UInt32>] {
        text.split(separator: ",").compactMap { piece in
            let bounds = piece.split(separator: ":").compactMap { UInt32($0) }
            guard let first = bounds.first else { return nil }
            let last = bounds.count > 1 ? bounds[1] : first
            return min(first, last)...max(first, last)
        }
    }

    private static let posix: Locale = Locale(identifier: "en_US_POSIX")

    static func day(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = posix
        formatter.timeZone = .gmt
        formatter.dateFormat = "d-MMM-yyyy"
        return formatter.date(from: text)
    }

    static func internalDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = posix
        formatter.timeZone = .gmt
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }

    static func headerDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = posix
        formatter.timeZone = .gmt
        formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}

/// Tokens of a command line: atoms, quoted strings, literals (inlined by the line reader) and
/// parentheses.
private struct Tokens {
    private let bytes: [UInt8]
    private var index = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var restText: String { String(decoding: bytes[index...], as: UTF8.self).trimmingCharacters(in: .whitespaces) }

    private mutating func skipSpaces() {
        while index < bytes.count, bytes[index] == 32 { index += 1 }
    }

    mutating func atom() -> String? {
        skipSpaces()
        guard index < bytes.count else { return nil }
        let start = index
        var depth = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "[") { depth += 1 }
            if byte == UInt8(ascii: "]") { depth -= 1 }
            if depth == 0 && (byte == 32 || byte == UInt8(ascii: "(") || byte == UInt8(ascii: ")")) { break }
            index += 1
        }
        return index > start ? String(decoding: bytes[start..<index], as: UTF8.self) : nil
    }

    /// A quoted string, a literal or an atom.
    mutating func string() -> String? {
        skipSpaces()
        guard index < bytes.count else { return nil }
        if bytes[index] == UInt8(ascii: "\"") {
            index += 1
            var out = [UInt8]()
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                if bytes[index] == UInt8(ascii: "\\"), index + 1 < bytes.count { index += 1 }
                out.append(bytes[index])
                index += 1
            }
            index += 1
            return String(decoding: out, as: UTF8.self)
        }
        if bytes[index] == UInt8(ascii: "{") {
            var end = index
            while end < bytes.count, bytes[end] != UInt8(ascii: "}") { end += 1 }
            let digits = String(decoding: bytes[(index + 1)..<end], as: UTF8.self).replacingOccurrences(of: "+", with: "")
            let length = Int(digits) ?? 0
            let start = end + 3
            index = min(bytes.count, start + length)
            return String(decoding: bytes[min(start, bytes.count)..<index], as: UTF8.self)
        }
        return atom()
    }

    /// Every remaining token, parentheses dropped.
    mutating func flatten() -> [String] {
        var out = [String]()
        while true {
            skipSpaces()
            guard index < bytes.count else { return out }
            if bytes[index] == UInt8(ascii: "(") || bytes[index] == UInt8(ascii: ")") { index += 1; continue }
            guard let token = string() else { return out }
            out.append(token)
        }
    }
}

// MARK: - Plain listeners for connection tests

/// A TLS server on 127.0.0.1 with a self-signed certificate no trust store accepts.
final class UntrustedTLSServer: Sendable {
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let channel: Mutex<Channel?> = Mutex(nil)
    private let stopped = Mutex(false)
    let port: Int

    init() throws {
        do {
            let certificate = try NIOSSLCertificate(bytes: Array(SampleTLS.certificate.utf8), format: .pem)
            let key = try NIOSSLPrivateKey(bytes: Array(SampleTLS.key.utf8), format: .pem)
            let configuration = TLSConfiguration.makeServerConfiguration(certificateChain: [.certificate(certificate)], privateKey: .privateKey(key))
            let context = try NIOSSLContext(configuration: configuration)
            let bound = try ServerBootstrap(group: group)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    }
                }
                .bind(host: "127.0.0.1", port: 0)
                .wait()
            port = bound.localAddress?.port ?? 0
            channel.withLock { $0 = bound }
        } catch {
            stopped.withLock { $0 = true }
            try? group.syncShutdownGracefully()
            throw error
        }
    }

    deinit { shutdown() }

    /// Stops listening; safe to call more than once.
    func shutdown() {
        let shouldStop = stopped.withLock { value in
            guard !value else { return false }
            value = true
            return true
        }
        guard shouldStop else { return }
        if let bound = channel.withLock({ value in defer { value = nil }; return value }) {
            try? bound.close().wait()
        }
        try? group.syncShutdownGracefully()
    }
}

/// A throwaway self-signed certificate for "localhost", made for these tests only.
enum SampleTLS {
    static let certificate = """
    -----BEGIN CERTIFICATE-----
    MIIBrTCCAVKgAwIBAgIUGZvtNzyeqYikWRZeBfSR1h4oxuwwCgYIKoZIzj0EAwIw
    MTESMBAGA1UEAwwJbG9jYWxob3N0MRswGQYDVQQKDBJTYW1wbGUgVGVzdCBTZXJ2
    ZXIwHhcNMjYxMjAzMjIwNDI1WhcNMzYxMTMwMjIwNDI1WjAxMRIwEAYDVQQDDAls
    b2NhbGhvc3QxGzAZBgNVBAoMElNhbXBsZSBUZXN0IFNlcnZlcjBZMBMGByqGSM49
    AgEGCCqGSM49AwEHA0IABIqKgUvrw1TqKTKFYGw6UY0/MYprcCVSYgZil93qN5fV
    jnH6TrjJQ+/fA/WA4BTTtF9e32W1VjxkuUmaYkhxgk2jSDBGMB0GA1UdDgQWBBTb
    rhtsT0vxeEsuX3D2VcLw6K9tSjAPBgNVHRMBAf8EBTADAQH/MBQGA1UdEQQNMAuC
    CWxvY2FsaG9zdDAKBggqhkjOPQQDAgNJADBGAiEAj5GPmJG6htFViCMxv8UnMF8+
    6TLm3wI4MPSP4xg5RF4CIQCMFMu7f11sPOySUbQV8h/WxYCKGQeiw9SX/ziPC5zP
    YA==
    -----END CERTIFICATE-----
    """
    static let key = """
    -----BEGIN PRIVATE KEY-----
    MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgnOgTsMlANA5ty14+
    LPmm6DpKfGO+GVJ0/Cfq4JLHXnqhRANCAASKioFL68NU6ikyhWBsOlGNPzGKa3Al
    UmIGYpfd6jeX1Y5x+k64yUPv3wP1gOAU07RfXt9ltVY8ZLlJmmJIcYJN
    -----END PRIVATE KEY-----
    """
}
