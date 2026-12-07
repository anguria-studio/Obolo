import Foundation
import IMAPCommands
import NIOCore
import NIOIMAP
import Synchronization

// The read-only IMAP security boundary and single-connection transport.
// Every command passes through `IMAPLink.run`, which enforces `IMAPCommandPolicy`'s allow-list
// before anything reaches the wire.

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
    private let connection: IMAPConnection
    let greeting: IMAPConnection.Greeting
    private let closer: AsyncStream<Void>.Continuation
    private let runner: Task<Void, Never>
    private let broken = Atomic<Bool>(false)
    /// Most bytes one command may stream, so a hostile server cannot exhaust memory.
    static let maxReplyBytes = 48_000_000

    private init(connection: IMAPConnection, greeting: IMAPConnection.Greeting,
                 closer: AsyncStream<Void>.Continuation, runner: Task<Void, Never>) {
        self.connection = connection
        self.greeting = greeting
        self.closer = closer
        self.runner = runner
    }

    deinit { close() }

    var isBroken: Bool { broken.load(ordering: .relaxed) }

    /// Connects and waits for the greeting. Every failure is an `EmailError`.
    static func open(_ configuration: IMAPConnection.Configuration, timeout: Duration) async throws -> IMAPLink {
        let (closeSignal, closer) = AsyncStream<Void>.makeStream()
        let ready = OneShot<(IMAPConnection.Greeting, IMAPConnection)>()
        let runner = Task.detached {
            do {
                try await IMAPConnection.withConnection(configuration: configuration) { greeting, connection in
                    ready.resolve(.success((greeting, connection)))
                    for await _ in closeSignal {}
                }
            } catch {
                ready.resolve(.failure(error))
            }
            ready.resolve(.failure(EmailError.couldNotConnect))
        }
        do {
            let (greeting, connection) = try await ready.wait(timeout: timeout)
            return IMAPLink(connection: connection, greeting: greeting, closer: closer, runner: runner)
        } catch {
            closer.finish()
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
        let connection = connection
        let sender = Task {
            do {
                let reply = try await connection.send(command) { _, responses in
                    try await Self.collect(responses)
                }
                done.resolve(.success(reply))
            } catch {
                done.resolve(.failure(error))
            }
        }
        do {
            return try await done.wait(timeout: timeout)
        } catch {
            sender.cancel()
            close()
            if error is CancellationError { throw error }
            throw IMAPFailure.classify(error, connecting: false)
        }
    }

    private static func collect(_ responses: IMAPConnection.ResponseStream) async throws -> IMAPReply {
        var state: TaggedResponse.State?
        var untagged = [ResponsePayload]()
        var messages = [IMAPReply.Message]()
        var current = IMAPReply.Message()
        var streamKey: String?
        var stream = Data()
        var total = 0
        for try await response in responses {
            switch response {
            case .tagged(let tagged):
                state = tagged.state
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
        guard let state else { throw EmailError.connectionLost }
        return IMAPReply(state: state, untagged: untagged, messages: messages)
    }

    private static func sectionKey(_ kind: StreamingKind) -> String? {
        guard case .body(let section, _) = kind, section.kind == .complete else { return nil }
        return Array(section.part).map(String.init).joined(separator: ".")
    }

    /// Closes the connection. Commands sent after this fail.
    func close() {
        broken.store(true, ordering: .relaxed)
        closer.finish()
        runner.cancel()
    }
}
