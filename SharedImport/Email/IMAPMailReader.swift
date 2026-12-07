import Foundation
import IMAPCommands
import NIOCore
import NIOIMAP
import OSLog

// Reads email over IMAP, read-only. Every command goes through `IMAPLink.run`, which refuses
// anything outside `IMAPCommandPolicy`'s allow-list (`IMAPLink.swift`). TLS is implicit and
// always on: app code has no way to open a connection without it.

// MARK: - One account

/// One account's connection, used one command at a time. Reconnects once when the connection
/// drops; signs in again and re-opens the folder it was in.
actor IMAPAccountSession {
    let account: EmailAccount
    let timeouts: IMAPTimeouts
    private var link: IMAPLink?
    private(set) var capabilities: Set<String> = []
    private var examined: (name: [UInt8], uidValidity: UInt32, exists: Int)?
    private var busy = false
    private var nextWaiterID: UInt64 = 0
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, any Error>)] = []
    /// Connections opened, for tests and logs.
    private(set) var connections = 0
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "IMAP")

    init(account: EmailAccount, timeouts: IMAPTimeouts = .standard) {
        self.account = account
        self.timeouts = timeouts
    }

    var isGmail: Bool { capabilities.contains("x-gm-ext-1") }
    var hasExtendedSearch: Bool { capabilities.contains("esearch") }

    /// The configuration for this account: TLS always, never the library's wire tracing.
    nonisolated static func configuration(for account: EmailAccount) -> IMAPConnection.Configuration {
        #if OBOLO_IMAP_TESTING
        if let path = account.localTestSocket {
            return IMAPConnection.Configuration(endpoint: .unixDomainSocket(path: path), useTLS: false, logging: .noLogging)
        }
        #endif
        let port: UInt16 = (1...65535).contains(account.port) ? UInt16(account.port) : 993
        return IMAPConnection.Configuration(hostname: account.host.trimmingCharacters(in: .whitespacesAndNewlines), port: port,
                                            useTLS: true, logging: .noLogging)
    }

    // MARK: Serial use

    private func acquire() async throws {
        try Task.checkCancellation()
        guard busy else { busy = true; return }
        let id = nextWaiterID
        nextWaiterID &+= 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().continuation.resume() }
    }

    /// Runs `body` alone on the connection, connecting first. A connection that was up and then
    /// dropped or stopped answering is reopened once and `body` retried. Failing to connect
    /// (or to sign in) is never retried, so setup hears about an unreachable server at once.
    func exclusive<T: Sendable>(_ body: (IMAPLink) async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        var attempt = 0
        while true {
            attempt += 1
            var established = false
            do {
                let link = try await connected()
                established = true
                return try await body(link)
            } catch let error as EmailError where established && (error == .connectionLost || error == .timedOut) && attempt == 1 {
                dropLink()
                Self.log.notice("IMAP connection dropped; reconnecting once.")
                continue
            } catch let error as EmailError where error == .connectionLost && attempt > 1 {
                dropLink()
                throw EmailError.connectionLost
            } catch {
                if link?.isBroken == true { dropLink() }
                throw error
            }
        }
    }

    private func dropLink() {
        link?.close()
        link = nil
        examined = nil
    }

    /// Ends the session politely (LOGOUT) and closes the connection.
    func close() async {
        do {
            try await acquire()
        } catch {
            dropLink()
            return
        }
        defer { release() }
        if let link, !link.isBroken {
            _ = try? await link.run(.logout, timeout: .seconds(3))
        }
        dropLink()
    }

    // MARK: Sign-in

    private func connected() async throws -> IMAPLink {
        if let link, !link.isBroken { return link }
        dropLink()
        let opened = try await IMAPLink.open(Self.configuration(for: account), timeout: timeouts.connect)
        connections += 1
        do {
            try await signIn(opened)
        } catch {
            opened.close()
            throw error
        }
        link = opened
        return opened
    }

    private func signIn(_ link: IMAPLink) async throws {
        var greetingCapabilities = [Capability]()
        switch link.greeting.status {
        case .ok(let text):
            if case .capability(let list)? = text.code { greetingCapabilities = list }
        case .preauth:
            try await refreshCapabilities(link)
            return
        case .bye(let text), .no(let text), .bad(let text):
            throw EmailError.serverUnavailable(serverText: IMAPFailure.serverText(text.text, password: account.password))
        }
        var names = Set(greetingCapabilities.map { String($0).lowercased() })
        if names.isEmpty {
            let reply = try await link.run(.capability, timeout: timeouts.command)
            names = Self.capabilities(in: reply)
        }
        if names.contains("logindisabled") { throw EmailError.passwordSignInNotAllowed(serverText: nil) }
        let login = try await link.run(.login(username: account.username, password: account.password), timeout: timeouts.command)
        guard login.isOK else { throw IMAPFailure.signIn(login.text, password: account.password) }
        try await refreshCapabilities(link)
    }

    private func refreshCapabilities(_ link: IMAPLink) async throws {
        let reply = try await link.run(.capability, timeout: timeouts.command)
        capabilities = Self.capabilities(in: reply)
    }

    private static func capabilities(in reply: IMAPReply) -> Set<String> {
        var names = Set<String>()
        for payload in reply.untagged {
            if case .capabilityData(let list) = payload { names.formUnion(list.map { String($0).lowercased() }) }
        }
        if case .capability(let list)? = reply.text.code { names.formUnion(list.map { String($0).lowercased() }) }
        return names
    }

    /// Signs in (if not yet) and returns the capabilities.
    func signIn() async throws -> Set<String> {
        try await exclusive { _ in capabilities }
    }

    // MARK: Folders

    /// Every folder. A server that advertises SPECIAL-USE or LIST-EXTENDED is asked for the
    /// special-use flags (`RETURN (SPECIAL-USE)`), which some report only on request; a refusal
    /// falls back to the plain LIST.
    func folders() async throws -> [IMAPFolder] {
        try await exclusive { link in
            let everything = MailboxPatterns.mailbox(ByteBuffer(string: "*"))
            var reply: IMAPReply?
            if capabilities.contains("special-use") || capabilities.contains("list-extended") {
                let flagged = try await link.run(.list(nil, reference: MailboxName(ByteBuffer()), everything, [.specialUse]),
                                                 timeout: timeouts.command)
                if flagged.isOK { reply = flagged }
            }
            if reply == nil {
                reply = try await link.run(.list(nil, reference: MailboxName(ByteBuffer()), everything), timeout: timeouts.command)
            }
            guard let reply, reply.isOK else { throw EmailError.unexpectedServer }
            return reply.untagged.compactMap { payload -> IMAPFolder? in
                guard case .mailboxData(.list(let info)) = payload else { return nil }
                return IMAPFolder(name: info.path.name.bytes, components: info.path.displayStringComponents(),
                                  attributes: Set(info.attributes.map { String($0).lowercased() }))
            }
        }
    }

    /// The folder's message count (EXISTS) and UIDVALIDITY, from EXAMINE or the open folder.
    func status(_ folder: IMAPFolder) async throws -> (exists: Int, uidValidity: UInt32) {
        try await exclusive { link in
            let validity = try await examine(folder, link)
            return (examined?.exists ?? 0, validity)
        }
    }

    /// EXAMINE (read-only) unless the folder is already open. Returns its UIDVALIDITY.
    @discardableResult
    private func examine(_ folder: IMAPFolder, _ link: IMAPLink) async throws -> UInt32 {
        if let examined, examined.name == folder.name { return examined.uidValidity }
        // RFC 3501 §6.3.2: an unsuccessful EXAMINE deselects any previously open mailbox.
        examined = nil
        let reply = try await link.run(.examine(MailboxName(folder.name)), timeout: timeouts.command)
        guard reply.isOK else { throw EmailError.commandRejected }
        var validity: UInt32 = 0
        var exists = 0
        for payload in reply.untagged {
            switch payload {
            case .conditionalState(.ok(let text)):
                if case .uidValidity(let value)? = text.code { validity = UInt32(value) }
            case .mailboxData(.exists(let count)):
                exists = count
            default: break
            }
        }
        examined = (folder.name, validity, exists)
        return validity
    }

    // MARK: Search

    /// Search criteria over whole days: SINCE `days.lowerBound`, BEFORE `days.upperBound`.
    enum Criterion: Sendable {
        case all
        case from(String)
        case gmailRaw(String)
    }

    /// Maximum UIDs one search response may expand to, guarding against hostile ESEARCH ranges.
    static let maxSearchUIDs = 250_000

    /// UIDs in `folder` received on `days` (start inclusive, end exclusive) that match
    /// `criterion`, newest first, with the folder's UIDVALIDITY. A response too large for the
    /// parser is split by halving the days, then by ranges of messages within one day.
    func search(_ folder: IMAPFolder, days: Range<Date>, _ criterion: Criterion,
                calendar: Calendar) async throws -> (uids: [UInt32], uidValidity: UInt32) {
        for attempt in 0..<2 {
            var found = Set<UInt32>()
            var validity: UInt32?
            var pending = [days]
            var restarted = false
            while let range = pending.popLast() {
                try Task.checkCancellation()
                do {
                    let result = try await searchOnce(folder, range, criterion, calendar: calendar, messages: nil)
                    if let validity, validity != result.uidValidity {
                        restarted = true
                        break
                    }
                    validity = result.uidValidity
                    found.formUnion(result.uids)
                } catch EmailError.unreadableResponse {
                    let dayCount = calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day ?? 0
                    if dayCount > 1 {
                        let middle = calendar.date(byAdding: .day, value: dayCount / 2, to: range.lowerBound)!
                        pending.append(range.lowerBound..<middle)
                        pending.append(middle..<range.upperBound)
                    } else {
                        let result = try await searchByMessageRanges(folder, range, criterion, calendar: calendar)
                        if let validity, validity != result.uidValidity {
                            restarted = true
                            break
                        }
                        validity = result.uidValidity
                        found.formUnion(result.uids)
                    }
                }
            }
            if !restarted { return (found.sorted(by: >), validity ?? 0) }
            if attempt == 1 { throw EmailError.messageUnavailable }
        }
        throw EmailError.messageUnavailable
    }

    /// Messages in each search response stay under the parser's 8 KB line limit.
    static let messagesPerSearchChunk = 500

    private func searchByMessageRanges(_ folder: IMAPFolder, _ days: Range<Date>, _ criterion: Criterion,
                                       calendar: Calendar) async throws -> (uids: [UInt32], uidValidity: UInt32) {
        let initial = try await status(folder)
        var found = [UInt32]()
        var validity = initial.uidValidity
        var lower = 1
        while lower <= initial.exists {
            try Task.checkCancellation()
            let upper = min(initial.exists, lower + Self.messagesPerSearchChunk - 1)
            let result = try await searchOnce(folder, days, criterion, calendar: calendar,
                                              messages: UInt32(lower)...UInt32(upper))
            guard result.uidValidity == validity else { throw EmailError.messageUnavailable }
            found += result.uids
            validity = result.uidValidity
            lower = upper + 1
        }
        return (found, validity)
    }

    private func searchOnce(_ folder: IMAPFolder, _ days: Range<Date>, _ criterion: Criterion, calendar: Calendar,
                            messages: ClosedRange<UInt32>?) async throws -> (uids: [UInt32], uidValidity: UInt32) {
        try await exclusive { link in
            let validity = try await examine(folder, link)
            var keys = [SearchKey]()
            if let messages {
                keys.append(.sequenceNumbers(.set(MessageIdentifierSetNonEmpty(range: MessageIdentifierRange(
                    SequenceNumber(rawValue: messages.lowerBound)...SequenceNumber(rawValue: messages.upperBound))))))
            }
            keys.append(.since(Self.day(days.lowerBound, calendar)))
            keys.append(.before(Self.day(days.upperBound, calendar)))
            var charset: CharacterSetName?
            switch criterion {
            case .all: break
            case .from(let address): keys.append(.from(ByteBuffer(string: address)))
            case .gmailRaw(let query):
                keys.append(.gmailRaw(ByteBuffer(string: query)))
                if !query.allSatisfy(\.isASCII) { charset = CharacterSetName("UTF-8") }
            }
            let returnOptions: [SearchReturnOption] = hasExtendedSearch ? [.all] : []
            let reply = try await link.run(.uidSearch(key: .and(keys), charset: charset, returnOptions: returnOptions),
                                           timeout: timeouts.command)
            guard reply.isOK else { throw EmailError.commandRejected }
            var uids = [UInt32]()
            for payload in reply.untagged {
                switch payload {
                case .mailboxData(.search(let ids, _)):
                    guard ids.count <= Self.maxSearchUIDs - uids.count else { throw EmailError.unreadableResponse }
                    uids += ids.map(\.rawValue)
                case .mailboxData(.extendedSearch(let response)):
                    if let set = response.matchedUIDs {
                        for range in set.ranges {
                            let lower = range.lowerBound.rawValue
                            let upper = range.upperBound.rawValue
                            guard upper >= lower else { continue }
                            let count = UInt64(upper) - UInt64(lower) + 1
                            guard count <= UInt64(Self.maxSearchUIDs - uids.count) else {
                                throw EmailError.unreadableResponse
                            }
                            uids.append(contentsOf: lower...upper)
                        }
                    }
                default: break
                }
            }
            return (uids, validity)
        }
    }

    static func day(_ date: Date, _ calendar: Calendar) -> IMAPCalendarDay {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        let year = min(max(parts.year ?? 1970, 1900), 2500)
        return IMAPCalendarDay(year: year, month: parts.month ?? 1, day: parts.day ?? 1)!
    }

    // MARK: Envelopes

    /// Envelopes of `uids` in `folder`. A batch the parser cannot read is split until the
    /// message it chokes on is found; that message is left out (`skipped`).
    func envelopes(_ folder: IMAPFolder, uids: [UInt32], uidValidity: UInt32) async throws -> (envelopes: [IMAPEnvelope], skipped: Int) {
        var result = [IMAPEnvelope]()
        var skipped = 0
        var pending = [uids]
        while let batch = pending.popLast() {
            try Task.checkCancellation()
            guard !batch.isEmpty else { continue }
            do {
                result += try await fetchEnvelopes(folder, batch, uidValidity: uidValidity)
            } catch EmailError.unreadableResponse {
                if batch.count == 1 { skipped += 1; continue }
                pending.append(Array(batch[(batch.count / 2)...]))
                pending.append(Array(batch[..<(batch.count / 2)]))
            }
        }
        let order = Dictionary(uids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return (result.sorted { order[$0.uid, default: 0] < order[$1.uid, default: 0] }, skipped)
    }

    private func fetchEnvelopes(_ folder: IMAPFolder, _ uids: [UInt32], uidValidity: UInt32) async throws -> [IMAPEnvelope] {
        guard let set = Self.uidSet(uids) else { return [] }
        return try await exclusive { link in
            guard try await examine(folder, link) == uidValidity else { throw EmailError.messageUnavailable }
            let reply = try await link.run(.uidFetch(set, [.uid, .internalDate, .envelope, .rfc822Size], []),
                                           timeout: timeouts.command)
            guard reply.isOK else { throw EmailError.commandRejected }
            return Self.mergeMessages(reply.messages).compactMap(Self.envelope)
        }
    }

    /// Merges untagged FETCH lines that describe the same message (RFC 3501 §7.4.2 permits
    /// splitting attributes across multiple FETCH responses for the same UID or sequence number).
    private static func mergeMessages(_ messages: [IMAPReply.Message]) -> [IMAPReply.Message] {
        var merged = [IMAPReply.Message]()
        var byUID = [UInt32: Int]()
        var bySequence = [UInt32: Int]()
        for message in messages {
            if let uid = message.uid, let index = byUID[uid] {
                merged[index].attributes.append(contentsOf: message.attributes)
                merged[index].sections.merge(message.sections) { first, _ in first }
            } else if message.uid == nil, let sequence = message.sequence, let index = bySequence[sequence] {
                merged[index].attributes.append(contentsOf: message.attributes)
                merged[index].sections.merge(message.sections) { first, _ in first }
            } else {
                let index = merged.count
                merged.append(message)
                if let uid = message.uid { byUID[uid] = index }
                if let sequence = message.sequence { bySequence[sequence] = index }
            }
        }
        return merged
    }

    static func uidSet(_ uids: [UInt32]) -> LastCommandSet<UID>? {
        var ranges = [MessageIdentifierRange<UID>]()
        var start: UInt32?
        var previous: UInt32 = 0
        for uid in uids.sorted() {
            if start != nil, uid == previous { continue }
            if start != nil, previous < UInt32.max, uid == previous + 1 {
                previous = uid
                continue
            }
            if let first = start { ranges.append(MessageIdentifierRange(UID(rawValue: first)...UID(rawValue: previous))) }
            start = uid
            previous = uid
        }
        if let first = start { ranges.append(MessageIdentifierRange(UID(rawValue: first)...UID(rawValue: previous))) }
        guard let nonEmpty = MessageIdentifierSetNonEmpty(set: MessageIdentifierSet(ranges)) else { return nil }
        return .set(nonEmpty)
    }

    static func envelope(_ message: IMAPReply.Message) -> IMAPEnvelope? {
        guard let uid = message.uid else { return nil }
        var envelope: Envelope?
        var date: Date?
        var size = 0
        for attribute in message.attributes {
            switch attribute {
            case .envelope(let value): envelope = value
            case .internalDate(let value): date = self.date(value)
            case .rfc822Size(let value): size = value
            default: break
            }
        }
        guard let envelope, let date else { return nil }
        let messageID = envelope.messageID.map { String($0) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n")) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return IMAPEnvelope(uid: uid, date: date, messageID: messageID,
                            subject: envelope.subject.map { EmailMIME.decodeHeader(EmailMIME.headerString(Array($0.readableBytesView))) } ?? "",
                            from: addresses(envelope.from).first ?? "",
                            to: addresses(envelope.to).joined(separator: ", "),
                            size: size,
                            sentDate: envelope.date.map { String($0) })
    }

    static func addresses(_ list: [EmailAddressListElement]) -> [String] {
        func text(_ buffer: ByteBuffer?) -> String? {
            buffer.map { EmailMIME.headerString(Array($0.readableBytesView)) }
        }
        func one(_ address: EmailAddress) -> String? {
            let mailbox = text(address.mailbox) ?? ""
            let host = text(address.host) ?? ""
            let plain = host.isEmpty ? mailbox : "\(mailbox)@\(host)"
            let name = text(address.personName).map(EmailMIME.decodeHeader)
            guard !plain.isEmpty || name != nil else { return nil }
            return EmailMIME.mailbox(name: name, address: plain)
        }
        return list.flatMap { element -> [String] in
            switch element {
            case .singleAddress(let address): one(address).map { [$0] } ?? []
            case .group(let group): group.children.compactMap(one)
            }
        }
    }

    static func date(_ value: ServerMessageDate) -> Date? {
        let parts = value.components
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: parts.zoneMinutes * 60) ?? .gmt
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day,
                                                  hour: parts.hour, minute: parts.minute, second: parts.second))
    }

    // MARK: Messages

    /// A message's structure, its plan and the raw bytes of the planned parts.
    struct Content: Sendable {
        let structure: EmailMIME.Part
        let plan: EmailMIME.Plan
        let texts: [String: Data]
        let pdfs: [String: Data]
    }

    /// Maximum cumulative planned body bytes per grouped `UID FETCH` command so a single large
    /// PDF does not stall smaller sibling messages.
    static let maxBatchFetchBytes = 2_000_000

    /// Reads a batch of messages in the same folder: one `UID FETCH BODYSTRUCTURE` for the whole
    /// batch, then grouped `UID FETCH BODY.PEEK[...]` commands for UIDs sharing the same section
    /// plan. Missing or expunged UIDs are omitted from the returned dictionary; scan-stopping
    /// transport/session errors throw as usual.
    func contents(_ folder: IMAPFolder, requests: [(uid: UInt32, readAllPDFs: Bool)],
                  uidValidity: UInt32) async throws -> [UInt32: Content] {
        guard !requests.isEmpty else { return [:] }
        if requests.count == 1 {
            let only = requests[0]
            do {
                return [only.uid: try await content(folder, uid: only.uid, uidValidity: uidValidity, readAllPDFs: only.readAllPDFs)]
            } catch EmailError.messageUnavailable {
                return [:]
            }
        }
        var readAllByUID = [UInt32: Bool]()
        var orderedUIDs = [UInt32]()
        for request in requests {
            if let existing = readAllByUID[request.uid] {
                readAllByUID[request.uid] = existing || request.readAllPDFs
            } else {
                readAllByUID[request.uid] = request.readAllPDFs
                orderedUIDs.append(request.uid)
            }
        }
        struct Planned {
            let uid: UInt32
            let root: EmailMIME.Part
            let plan: EmailMIME.Plan
            let signature: String
            let attributes: [FetchAttribute]
            let bytes: Int
        }
        do {
            return try await exclusive { link in
                guard try await examine(folder, link) == uidValidity else { return [:] }
                guard let set = Self.uidSet(orderedUIDs) else { return [:] }
                let first = try await link.run(.uidFetch(set, [.uid, .bodyStructure(extensions: true)], []), timeout: timeouts.command)
                guard first.isOK else { throw EmailError.commandRejected }
                var structures = [UInt32: BodyStructure]()
                for message in first.messages {
                    guard let uid = message.uid, structures[uid] == nil else { continue }
                    if let body = message.attributes.lazy.compactMap({ attribute -> BodyStructure? in
                        if case .body(.valid(let body), _) = attribute { return body }
                        return nil
                    }).first {
                        structures[uid] = body
                    }
                }
                var results = [UInt32: Content]()
                var grouped = [String: [Planned]]()
                var groupOrder = [String]()
                for uid in orderedUIDs {
                    guard let structure = structures[uid] else { continue }
                    let root = Self.part(structure, path: [])
                    let plan = EmailMIME.plan(root, readAllPDFs: readAllByUID[uid] ?? false)
                    let wanted = plan.texts.map { ($0, true) } + plan.pdfs.map { ($0, false) }
                    guard !wanted.isEmpty else {
                        results[uid] = Content(structure: root, plan: plan, texts: [:], pdfs: [:])
                        continue
                    }
                    var attributes = [FetchAttribute]([.uid])
                    var signatureParts = [String]()
                    var bytes = 0
                    for (part, isText) in wanted {
                        let section = SectionSpecifier(part: SectionSpecifier.Part(part.section), kind: .complete)
                        if isText && part.size > EmailMIME.maxTextBytes {
                            attributes.append(.bodySection(peek: true, section, 0...UInt32(EmailMIME.maxTextBytes - 1)))
                            signatureParts.append("\(part.sectionText):p\(EmailMIME.maxTextBytes)")
                            bytes += EmailMIME.maxTextBytes
                        } else {
                            attributes.append(.bodySection(peek: true, section, nil))
                            signatureParts.append("\(part.sectionText):f")
                            bytes += part.size
                        }
                    }
                    let signature = signatureParts.joined(separator: ",")
                    if grouped[signature] == nil { groupOrder.append(signature) }
                    grouped[signature, default: []].append(Planned(uid: uid, root: root, plan: plan,
                                                                   signature: signature, attributes: attributes, bytes: bytes))
                }
                for signature in groupOrder {
                    guard let items = grouped[signature], !items.isEmpty else { continue }
                    var chunks = [[Planned]]()
                    var current = [Planned]()
                    var currentBytes = 0
                    for item in items {
                        if !current.isEmpty && currentBytes + item.bytes > Self.maxBatchFetchBytes {
                            chunks.append(current)
                            current = [item]
                            currentBytes = item.bytes
                        } else {
                            current.append(item)
                            currentBytes += item.bytes
                        }
                    }
                    if !current.isEmpty { chunks.append(current) }
                    for chunk in chunks {
                        guard let chunkSet = Self.uidSet(chunk.map(\.uid)) else { continue }
                        let totalBytes = chunk.reduce(0) { $0 + $1.bytes }
                        let timeout = timeouts.command + timeouts.perMegabyte * (totalBytes / 1_000_000 + 1)
                        let reply = try await link.run(.uidFetch(chunkSet, chunk[0].attributes, []), timeout: timeout)
                        guard reply.isOK else { continue }
                        var sectionsByUID = [UInt32: [String: Data]]()
                        let singleUID = chunk.count == 1 ? chunk[0].uid : nil
                        for message in reply.messages {
                            guard let uid = message.uid ?? singleUID else { continue }
                            sectionsByUID[uid, default: [:]].merge(message.sections) { first, _ in first }
                        }
                        for item in chunk {
                            guard let sections = sectionsByUID[item.uid], !sections.isEmpty else { continue }
                            let texts = sections.filter { key, _ in item.plan.texts.contains { $0.sectionText == key } }
                            let pdfs = sections.filter { key, _ in item.plan.pdfs.contains { $0.sectionText == key } }
                            results[item.uid] = Content(structure: item.root, plan: item.plan, texts: texts, pdfs: pdfs)
                        }
                    }
                }
                return results
            }
        } catch EmailError.unreadableResponse, EmailError.commandRejected {
            // Fall back to per-message reads if a server rejected the multi-UID batch.
            var fallback = [UInt32: Content]()
            for uid in orderedUIDs {
                try Task.checkCancellation()
                do {
                    fallback[uid] = try await content(folder, uid: uid, uidValidity: uidValidity,
                                                      readAllPDFs: readAllByUID[uid] ?? false)
                } catch EmailError.messageUnavailable {
                    continue
                }
            }
            return fallback
        }
    }

    /// Reads one message: BODYSTRUCTURE, then BODY.PEEK of the planned parts only.
    func content(_ folder: IMAPFolder, uid: UInt32, uidValidity: UInt32, readAllPDFs: Bool) async throws -> Content {
        do {
            return try await exclusive { link in
                guard try await examine(folder, link) == uidValidity else { throw EmailError.messageUnavailable }
                guard let set = Self.uidSet([uid]) else { throw EmailError.messageUnavailable }
                let first = try await link.run(.uidFetch(set, [.uid, .bodyStructure(extensions: true)], []), timeout: timeouts.command)
                guard first.isOK else { throw EmailError.messageUnavailable }
                let firstAttributes = first.messages.filter { $0.uid == uid }.flatMap(\.attributes)
                guard let structure = firstAttributes.lazy.compactMap({ attribute -> BodyStructure? in
                    if case .body(.valid(let body), _) = attribute { return body }
                    return nil
                }).first else { throw EmailError.messageUnavailable }
                let root = Self.part(structure, path: [])
                let plan = EmailMIME.plan(root, readAllPDFs: readAllPDFs)
                let wanted = plan.texts.map { ($0, true) } + plan.pdfs.map { ($0, false) }
                guard !wanted.isEmpty else { return Content(structure: root, plan: plan, texts: [:], pdfs: [:]) }
                var attributes = [FetchAttribute]([.uid])
                var bytes = 0
                for (part, isText) in wanted {
                    let section = SectionSpecifier(part: SectionSpecifier.Part(part.section), kind: .complete)
                    if isText && part.size > EmailMIME.maxTextBytes {
                        attributes.append(.bodySection(peek: true, section, 0...UInt32(EmailMIME.maxTextBytes - 1)))
                        bytes += EmailMIME.maxTextBytes
                    } else {
                        attributes.append(.bodySection(peek: true, section, nil))
                        bytes += part.size
                    }
                }
                let timeout = timeouts.command + timeouts.perMegabyte * (bytes / 1_000_000 + 1)
                let second = try await link.run(.uidFetch(set, attributes, []), timeout: timeout)
                guard second.isOK else { throw EmailError.messageUnavailable }
                let matched = second.messages.filter { $0.uid == uid || $0.uid == nil }
                var sections = [String: Data]()
                for message in matched {
                    sections.merge(message.sections) { first, _ in first }
                }
                // An expunged message answers OK with no FETCH responses (RFC 3501).
                guard !matched.isEmpty, !sections.isEmpty else { throw EmailError.messageUnavailable }
                let texts = sections.filter { key, _ in plan.texts.contains { $0.sectionText == key } }
                let pdfs = sections.filter { key, _ in plan.pdfs.contains { $0.sectionText == key } }
                return Content(structure: root, plan: plan, texts: texts, pdfs: pdfs)
            }
        } catch EmailError.unreadableResponse, EmailError.commandRejected {
            throw EmailError.messageUnavailable
        }
    }

    /// Deeply nested BODYSTRUCTURE trees stop here so corrupt mail cannot overflow the stack.
    static let maxPartDepth = 32

    /// The library's BODYSTRUCTURE as `EmailMIME.Part`, with IMAP section numbers: a single-part
    /// message's body is [1]; an attached message's parts continue its own number.
    static func part(_ body: BodyStructure, path: [Int], depth: Int = 0) -> EmailMIME.Part {
        switch body {
        case .multipart(let multipart):
            var parameters = [String: String]()
            for (key, value) in multipart.extension?.parameters ?? [:] { parameters[key.lowercased()] = value }
            var node = EmailMIME.Part(section: path, type: "multipart", subtype: String(multipart.mediaSubtype).lowercased(),
                                      parameters: parameters)
            if depth < Self.maxPartDepth {
                node.children = multipart.parts.enumerated().map { part($1, path: path + [$0 + 1], depth: depth + 1) }
            }
            if let disposition = multipart.extension?.dispositionAndLanguage?.disposition {
                node.disposition = disposition.kind.rawValue
            }
            return node
        case .singlepart(let single):
            let section = path.isEmpty ? [1] : path
            var parameters = [String: String]()
            for (key, value) in single.fields.parameters { parameters[key.lowercased()] = value }
            var node = EmailMIME.Part(section: section, type: "", subtype: "", parameters: parameters,
                                      encoding: single.fields.encoding.map { String($0).lowercased() },
                                      size: single.fields.octetCount,
                                      contentDescription: single.fields.contentDescription)
            if let disposition = single.extension?.dispositionAndLanguage?.disposition {
                node.disposition = disposition.kind.rawValue
                for (key, value) in disposition.parameters { node.dispositionParameters[key.lowercased()] = value }
            }
            switch single.kind {
            case .basic(let media):
                node.type = String(media.topLevel).lowercased()
                node.subtype = String(media.sub).lowercased()
            case .text(let text):
                node.type = "text"
                node.subtype = String(text.mediaSubtype).lowercased()
            case .message(let message):
                node.type = "message"
                node.subtype = String(message.message).lowercased()
                if depth < Self.maxPartDepth {
                    if case .multipart = message.body {
                        node.children = [part(message.body, path: section, depth: depth + 1)]
                    } else {
                        node.children = [part(message.body, path: section + [1], depth: depth + 1)]
                    }
                }
            }
            return node
        }
    }
}
