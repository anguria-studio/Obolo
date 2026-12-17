import Foundation
import dnssd

/// DNS answers the lookup needs. The app asks the system resolver (`SystemDNSResolver`);
/// tests inject records and never touch the network.
public protocol EmailDNSResolver: Sendable {
    /// The domain's MX hosts; empty when there are none or the query fails.
    func mx(_ domain: String) async -> [String]
    /// SRV records for `name` ("_imaps._tcp.example.com").
    func srv(_ name: String) async -> [EmailSRVRecord]
    /// The host name has an address.
    func resolves(_ host: String) async -> Bool
}

/// Answers nothing: what Import uses before launch hands it the system resolver, and in the
/// demo, which never asks DNS.
public struct OfflineDNSResolver: EmailDNSResolver {
    public init() {}
    public func mx(_ domain: String) async -> [String] { [] }
    public func srv(_ name: String) async -> [EmailSRVRecord] { [] }
    public func resolves(_ host: String) async -> Bool { false }
}

/// Finds a domain's mail server from DNS alone: no web service is asked. A failed or slow
/// lookup is not an error: it answers `.notFound`, and the user types the server.
enum EmailDiscovery {
    /// The whole lookup gives up after this; the account screen then asks for the server.
    static let deadline: Duration = .seconds(6)

    static func lookUp(_ domain: String, resolver: any EmailDNSResolver, deadline: Duration = deadline) async -> EmailLookupResult {
        await withTaskGroup(of: EmailLookupResult?.self) { group in
            group.addTask { await resolve(domain, resolver: resolver) }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .notFound
        }
    }

    /// MX first (who hosts the mail), then the RFC 6186 SRV record, then `imap.<domain>` only
    /// when neither named a server (and SRV did not explicitly opt out with ".").
    private static func resolve(_ domain: String, resolver: any EmailDNSResolver) async -> EmailLookupResult {
        let mx = await resolver.mx(domain)
        if let hosted = EmailLookup.provider(forMX: mx) { return hosted }
        guard !Task.isCancelled else { return .notFound }
        let srv = await resolver.srv("_imaps._tcp." + domain)
        switch EmailLookup.srvOutcome(from: srv) {
        case .server(let host, let port):
            return .server(host: host, port: port)
        case .unavailable:
            return .notFound
        case .none:
            break
        }
        guard !Task.isCancelled else { return .notFound }
        let resolves = await resolver.resolves(EmailLookup.guess(for: domain))
        return EmailLookup.interpret(domain: domain, mx: mx, srv: srv, guessResolves: resolves)
    }
}

/// The system resolver, through `DNSServiceQueryRecord` (dns_sd): allowed in the App Sandbox
/// with the network client entitlement, and it follows the Mac's own DNS settings.
public struct SystemDNSResolver: EmailDNSResolver {
    /// Each query gives up after this.
    public var timeout: TimeInterval = 2.5

    public init(timeout: TimeInterval = 2.5) {
        self.timeout = timeout
    }

    public func mx(_ domain: String) async -> [String] {
        await DNSQuery.run(name: domain, type: UInt16(kDNSServiceType_MX), timeout: timeout).compactMap { data in
            guard data.count > 2 else { return nil }
            return DNSWire.name(in: data, from: 2)
        }
    }

    public func srv(_ name: String) async -> [EmailSRVRecord] {
        await DNSQuery.run(name: name, type: UInt16(kDNSServiceType_SRV), timeout: timeout).compactMap(DNSWire.srv)
    }

    public func resolves(_ host: String) async -> Bool {
        let timeout = timeout
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await !DNSQuery.run(name: host, type: UInt16(kDNSServiceType_A), timeout: timeout).isEmpty }
            group.addTask { await !DNSQuery.run(name: host, type: UInt16(kDNSServiceType_AAAA), timeout: timeout).isEmpty }
            for await found in group where found {
                group.cancelAll()
                return true
            }
            return false
        }
    }
}

/// Reads record data as dns_sd hands it over: names as length-prefixed labels.
enum DNSWire {
    static func name(in data: Data, from start: Int) -> String? {
        guard start >= 0 else { return nil }
        let bytes = [UInt8](data)
        guard start < bytes.count else { return nil }
        var index = start
        var labels = [String]()
        var totalLength = 0
        while index < bytes.count {
            let length = Int(bytes[index])
            if length == 0 { return labels.joined(separator: ".") }
            // A compression pointer, or a label running past the end: not something to trust.
            guard length < 64, index + 1 + length <= bytes.count else { return nil }
            let slice = bytes[(index + 1)..<(index + 1 + length)]
            // Reject control characters, whitespace and non-ASCII bytes in DNS wire labels.
            guard slice.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }),
                  let label = String(bytes: slice, encoding: .ascii) else { return nil }
            totalLength += length + (labels.isEmpty ? 0 : 1)
            guard totalLength <= 253 else { return nil }
            labels.append(label)
            index += 1 + length
        }
        return nil
    }

    static func srv(_ data: Data) -> EmailSRVRecord? {
        let bytes = [UInt8](data)
        guard bytes.count > 6 else { return nil }
        func number(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        guard let target = name(in: data, from: 6) else { return nil }
        return EmailSRVRecord(priority: number(0), weight: number(2), port: number(4), target: target)
    }
}

/// One dns_sd query, on its own serial queue. Answers until the last of the first batch, a
/// "no such record", the timeout or cancellation, whichever comes first.
private final class DNSQuery: @unchecked Sendable {
    // Everything below is touched only on `queue`.
    private static let sharedQueue = DispatchQueue(label: "studio.anguria.obolo.dns")
    private var queue: DispatchQueue { Self.sharedQueue }
    private let type: UInt16
    private var reference: DNSServiceRef?
    private var records: [Data] = []
    private var continuation: CheckedContinuation<[Data], Never>?
    private var timeoutWork: DispatchWorkItem?
    private var done = false

    private init(type: UInt16) { self.type = type }

    static func run(name: String, type: UInt16, timeout: TimeInterval) async -> [Data] {
        let query = DNSQuery(type: type)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                query.queue.async { query.start(name: name, timeout: timeout, continuation: continuation) }
            }
        } onCancel: {
            query.queue.async { query.finish() }
        }
    }

    private func start(name: String, timeout: TimeInterval, continuation: CheckedContinuation<[Data], Never>) {
        guard !done else {
            continuation.resume(returning: [])
            return
        }
        self.continuation = continuation
        var reference: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceQueryRecord(&reference, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates), 0, name, type,
                                          UInt16(kDNSServiceClass_IN), { _, flags, _, error, _, rrtype, _, length, data, _, context in
            guard let context else { return }
            let query = Unmanaged<DNSQuery>.fromOpaque(context).takeUnretainedValue()
            let record = data.map { Data(bytes: $0, count: Int(length)) }
            query.received(flags: flags, error: error, type: rrtype, data: record)
        }, context)
        guard error == DNSServiceErrorType(kDNSServiceErr_NoError), let reference else {
            finish()
            return
        }
        self.reference = reference
        guard DNSServiceSetDispatchQueue(reference, queue) == DNSServiceErrorType(kDNSServiceErr_NoError) else {
            finish()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        timeoutWork = work
        queue.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func received(flags: DNSServiceFlags, error: DNSServiceErrorType, type: UInt16, data: Data?) {
        guard !done else { return }
        let noError = error == DNSServiceErrorType(kDNSServiceErr_NoError)
        if noError, type == self.type, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, let data {
            records.append(data)
        }
        let more = flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) != 0
        // A CNAME on the way is not the answer; keep waiting for the records behind it.
        if !noError || (!more && type == self.type) { finish() }
    }

    private func finish() {
        guard !done else { return }
        done = true
        timeoutWork?.cancel()
        timeoutWork = nil
        if let reference { DNSServiceRefDeallocate(reference) }
        reference = nil
        continuation?.resume(returning: records)
        continuation = nil
    }
}
