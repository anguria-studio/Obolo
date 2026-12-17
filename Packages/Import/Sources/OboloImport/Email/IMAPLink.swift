import Foundation
import Network
import NIOCore
import NIOIMAP
#if DEBUG
import NIOPosix
#endif
import NIOTransportServices
import Synchronization

// The read-only IMAP security boundary and single-connection transport.
// Every command passes through `IMAPLink.run`, which enforces `IMAPCommandPolicy`'s allow-list
// before anything reaches the wire. TLS uses Apple's OS Network.framework (`NIOTransportServices`
// + `NWProtocolTLS`) exclusively — no third-party cryptography or BoringSSL is linked.

// MARK: - Read-only allow-list

/// The commands Import may send. Everything else, and any fetch that would mark a message read
/// (`BODY[...]` without PEEK, `RFC822`, `RFC822.TEXT`), is refused before it reaches the wire.
enum IMAPCommandPolicy {
    static func check(_ command: Command) throws(EmailError) {
        switch command {
        case .capability, .logout, .noop, .login, .examine, .list, .uidSearch:
            return
        case .uidFetch(_, let attributes, let modifiers):
            guard modifiers.isEmpty else { throw .forbiddenCommand("UID FETCH with modifiers") }
            for attribute in attributes {
                switch attribute {
                case .uid, .envelope, .internalDate, .rfc822Size, .bodyStructure, .flags:
                    continue
                case .bodySection(let peek, _, _):
                    guard peek else { throw .forbiddenCommand("BODY[] without PEEK") }
                default:
                    throw .forbiddenCommand("FETCH \(attribute)")
                }
            }
        default:
            throw .forbiddenCommand(Self.verb(command))
        }
    }

    private static func verb(_ command: Command) -> String {
        String(String(describing: command).prefix(while: { $0 != "(" }))
    }
}

// MARK: - Transport types

enum IMAPEndpoint: Sendable, Equatable, CustomStringConvertible {
    case host(String, port: UInt16)
    #if DEBUG
    case unixDomainSocket(path: String)
    #endif

    var description: String {
        switch self {
        case .host(let host, let port):
            "\(host):\(port)"
        #if DEBUG
        case .unixDomainSocket(let path):
            "unix:\(path)"
        #endif
        }
    }
}

struct IMAPConnectionConfiguration: Sendable, Equatable {
    var endpoint: IMAPEndpoint
    var useTLS: Bool
}

struct IMAPGreeting: Sendable {
    var status: UntaggedStatus
}

enum IMAPTransportError: Error, Sendable {
    case unexpectedGreeting
    case connectionClosed
    case missingTaggedResponse
    case unknownTag
}

// MARK: - One connection

/// The responses to one command, collected.
struct IMAPReply: Sendable {
    struct Message: Sendable {
        var sequence: UInt32?
        var uid: UInt32?
        var attributes: [MessageAttribute] = []
        /// Body sections streamed with the message, keyed "1.2".
        var sections: [String: Data] = [:]
    }

    var state: TaggedResponse.State
    var untagged: [ResponsePayload] = []
    var messages: [Message] = []

    var isOK: Bool { if case .ok = state { true } else { false } }
    var text: ResponseText {
        switch state {
        case .ok(let text), .no(let text), .bad(let text): text
        }
    }
}

/// Resolves once, from any task; waiting is cancellation-aware.
private final class OneShot<Value: Sendable>: Sendable {
    private enum State {
        case waiting(CheckedContinuation<Value, any Error>?)
        case done(Result<Value, any Error>)
    }
    private let state = Mutex(State.waiting(nil))

    func resolve(_ result: Result<Value, any Error>) {
        let continuation: CheckedContinuation<Value, any Error>? = state.withLock { state in
            guard case .waiting(let waiting) = state else { return nil }
            state = .done(result)
            return waiting
        }
        continuation?.resume(with: result)
    }

    func wait() async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
                let done: Result<Value, any Error>? = state.withLock { state in
                    switch state {
                    case .done(let result): return result
                    case .waiting: state = .waiting(continuation); return nil
                    }
                }
                if let done { continuation.resume(with: done) }
            }
        } onCancel: {
            resolve(.failure(CancellationError()))
        }
    }

    /// Waits at most `timeout`; resolves with `EmailError.timedOut` after it.
    func wait(timeout: Duration) async throws -> Value {
        let timer = Task { [self] in
            do {
                try await Task.sleep(for: timeout)
                resolve(.failure(EmailError.timedOut))
            } catch {}
        }
        defer { timer.cancel() }
        return try await wait()
    }
}

/// One open connection. The only place that sends commands.
final class IMAPLink: Sendable {
    private typealias IMAPChannel = NIOAsyncChannel<Response, IMAPClientHandler.OutboundIn>

    private final class BrokenFlag: Sendable {
        private let flag = Atomic<Bool>(false)
        var isBroken: Bool { flag.load(ordering: .relaxed) }
        func markBroken() { flag.store(true, ordering: .relaxed) }
    }

    private struct CommandRequest: Sendable {
        let command: Command
        let done: OneShot<IMAPReply>
    }

    let greeting: IMAPGreeting
    private let commands: AsyncStream<CommandRequest>.Continuation
    private let runner: Task<Void, Never>
    private let broken: BrokenFlag
    /// Most bytes one command may stream, so a hostile server cannot exhaust memory.
    static let maxReplyBytes = 48_000_000

    private init(greeting: IMAPGreeting,
                 commands: AsyncStream<CommandRequest>.Continuation,
                 runner: Task<Void, Never>,
                 broken: BrokenFlag) {
        self.greeting = greeting
        self.commands = commands
        self.runner = runner
        self.broken = broken
    }

    deinit { close() }

    var isBroken: Bool { broken.isBroken }

    /// Connects and waits for the greeting. Every failure is an `EmailError`.
    static func open(_ configuration: IMAPConnectionConfiguration, timeout: Duration) async throws -> IMAPLink {
        let (requestStream, requestContinuation) = AsyncStream<CommandRequest>.makeStream()
        let ready = OneShot<IMAPGreeting>()
        let broken = BrokenFlag()
        let runner = Task.detached {
            do {
                let channel = try await Self.connectChannel(configuration, timeout: timeout)
                try await channel.executeThenClose { inbound, outbound in
                    var iterator = inbound.makeAsyncIterator()
                    guard let first = try await iterator.next() else {
                        throw IMAPTransportError.connectionClosed
                    }
                    guard case .untagged(.conditionalState(let status)) = first else {
                        throw IMAPTransportError.unexpectedGreeting
                    }
                    ready.resolve(.success(IMAPGreeting(status: status)))

                    var nextTag: UInt64 = 1
                    for await request in requestStream {
                        do {
                            guard let tag = Command.Tag("A\(nextTag)") else {
                                throw EmailError.connectionLost
                            }
                            nextTag &+= 1
                            try await outbound.write(
                                .part(.tagged(TaggedCommand(tag: tag, command: request.command)))
                            )
                            let reply = try await Self.collect(tag: tag, iterator: &iterator)
                            request.done.resolve(.success(reply))
                        } catch {
                            broken.markBroken()
                            request.done.resolve(.failure(error))
                            throw error
                        }
                    }
                }
            } catch {
                broken.markBroken()
                ready.resolve(.failure(error))
            }
            broken.markBroken()
            ready.resolve(.failure(IMAPTransportError.connectionClosed))
        }
        do {
            let greeting = try await ready.wait(timeout: timeout)
            return IMAPLink(greeting: greeting, commands: requestContinuation, runner: runner, broken: broken)
        } catch {
            broken.markBroken()
            requestContinuation.finish()
            runner.cancel()
            if error is CancellationError { throw error }
            throw IMAPFailure.classify(error, connecting: true)
        }
    }

    /// Sends one allowed command and collects its responses. A timeout, a cancellation or a
    /// connection failure leaves the link broken: the caller opens a new one.
    func run(_ command: Command, timeout: Duration) async throws -> IMAPReply {
        try IMAPCommandPolicy.check(command)
        guard !isBroken else { throw EmailError.connectionLost }
        try Task.checkCancellation()
        let done = OneShot<IMAPReply>()
        if case .terminated = commands.yield(CommandRequest(command: command, done: done)) {
            broken.markBroken()
            throw EmailError.connectionLost
        }
        do {
            return try await done.wait(timeout: timeout)
        } catch {
            close()
            if error is CancellationError { throw error }
            throw IMAPFailure.classify(error, connecting: false)
        }
    }

    /// Closes the connection. Commands sent after this fail.
    func close() {
        broken.markBroken()
        commands.finish()
        runner.cancel()
    }

    // MARK: Channel bootstrap & collection

    private static func connectChannel(_ configuration: IMAPConnectionConfiguration, timeout: Duration) async throws -> IMAPChannel {
        let nioTimeout = Self.timeAmount(for: timeout)
        switch configuration.endpoint {
        case .host(let host, let port):
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw EmailError.serverNotFound }
            var bootstrap = NIOTSConnectionBootstrap(group: NIOTSEventLoopGroup.singleton)
                .connectTimeout(nioTimeout)
                .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            if configuration.useTLS {
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
                bootstrap = bootstrap.tlsOptions(tls)
            }
            return try await bootstrap.connect(host: trimmed, port: Int(port)) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
                    return try IMAPChannel(wrappingChannelSynchronously: channel)
                }
            }
        #if DEBUG
        case .unixDomainSocket(let path):
            let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .connectTimeout(nioTimeout)
            return try await bootstrap.connect(unixDomainSocketPath: path) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
                    return try IMAPChannel(wrappingChannelSynchronously: channel)
                }
            }
        #endif
        }
    }

    private static func timeAmount(for duration: Duration) -> TimeAmount {
        let components = duration.components
        let millis = components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
        return .milliseconds(max(1, millis))
    }

    private static func collect(
        tag: Command.Tag,
        iterator: inout NIOAsyncChannelInboundStream<Response>.AsyncIterator
    ) async throws -> IMAPReply {
        var untagged = [ResponsePayload]()
        var messages = [IMAPReply.Message]()
        var current = IMAPReply.Message()
        var streamKey: String?
        var stream = Data()
        var total = 0
        while let response = try await iterator.next() {
            switch response {
            case .tagged(let tagged):
                guard tagged.tag == tag else { throw IMAPTransportError.unknownTag }
                return IMAPReply(state: tagged.state, untagged: untagged, messages: messages)
            case .untagged(let payload):
                untagged.append(payload)
            case .fatal:
                throw EmailError.connectionLost
            case .fetch(let part):
                switch part {
                case .start(let sequence):
                    current = IMAPReply.Message(sequence: sequence.rawValue)
                case .startUID(let uid):
                    current = IMAPReply.Message(uid: uid.rawValue)
                case .simpleAttribute(let attribute):
                    if case .uid(let uid) = attribute { current.uid = uid.rawValue }
                    current.attributes.append(attribute)
                case .streamingBegin(let kind, let byteCount):
                    guard byteCount >= 0, total <= maxReplyBytes - byteCount else { throw EmailError.unreadableResponse }
                    streamKey = sectionKey(kind)
                    stream = streamKey == nil ? Data() : Data(capacity: min(byteCount, 1 << 20))
                case .streamingBytes(let bytes):
                    total += bytes.readableBytes
                    guard total <= maxReplyBytes else { throw EmailError.unreadableResponse }
                    if streamKey != nil { stream.append(contentsOf: bytes.readableBytesView) }
                case .streamingEnd:
                    if let streamKey { current.sections[streamKey] = stream }
                    streamKey = nil
                    stream = Data()
                case .finish:
                    messages.append(current)
                    current = IMAPReply.Message()
                }
            default:
                break
            }
        }
        throw IMAPTransportError.connectionClosed
    }

    private static func sectionKey(_ kind: StreamingKind) -> String? {
        guard case .body(let section, _) = kind, section.kind == .complete else { return nil }
        return Array(section.part).map(String.init).joined(separator: ".")
    }
}
