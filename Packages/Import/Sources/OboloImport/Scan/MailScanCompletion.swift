import Foundation
import FoundationModels
import OSLog

extension MailScan {
    // MARK: Dive into older mail

    /// One dive per suggestion (never a dismissed merchant): its series is the billing clusters
    /// its non-`.other` evidence came from, its senders their plain addresses, and each sender
    /// carries the invariant subject keywords of its billing clusters so unrelated newsletters
    /// and marketing from the same sender are never listed or header-fetched.
    func planDives(_ source: Source) {
        guard source.listOlder != nil || source.listOlderWithSubjects != nil else {
            diveSupported = false
            dives = []
            return
        }
        var clusterOf = [String: Int]()
        for (index, cluster) in clusters.enumerated() { for header in cluster.headers { clusterOf[header.id] = index } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var planned = [Dive]()
        let billingKinds: Set<MailEvidence.Kind> = [.charge, .upcomingCharge, .started]
        for candidate in result.candidates {
            let billingEvidence = candidate.evidence.filter { billingKinds.contains($0.kind) }
            guard !billingEvidence.isEmpty else { continue }
            let indices = Set(billingEvidence.compactMap { clusterOf[$0.messageID] }).sorted()
            let members = indices.flatMap { clusters[$0].headers }
            // Per sender: the earliest member and invariant subject keywords of each of its billing clusters.
            var senders = [String]()
            var starts = [String: [Date]]()
            var keywordsBySender = [String: [[String]]]()
            for index in indices {
                for (address, headers) in Dictionary(grouping: clusters[index].headers, by: { MerchantResolver.parseSender($0.sender)?.address ?? "" })
                where !address.isEmpty {
                    if !senders.contains(address) { senders.append(address) }
                    if let earliest = headers.map(\.date).min() { starts[address, default: []].append(earliest) }
                    let words = Self.diveSubjectKeywords(for: headers)
                    if !words.isEmpty { keywordsBySender[address, default: []].append(words) }
                }
            }
            var periods = [DateInterval]()
            var used = [String]()
            var subjectGroups = [[[String]]]()
            for address in senders {
                guard let dates = starts[address], let earliest = dates.min(), let latest = dates.max(),
                      let start = calendar.date(byAdding: .year, value: -Self.diveYears, to: earliest), start < latest else { continue }
                used.append(address)
                periods.append(DateInterval(start: start, end: latest))
                subjectGroups.append(keywordsBySender[address] ?? [])
            }
            guard !used.isEmpty else { continue }
            planned.append(Dive(candidateID: candidate.id, merchant: candidate.merchant.name, members: members.map(\.id),
                                senders: used, periods: periods, subjectGroups: subjectGroups))
        }
        dives = planned
    }

    /// Up to two longest invariant, non-stopword letter tokens shared across all headers of a cluster,
    /// used to constrain Gmail's older-mail dive query without overfitting to any language or merchant.
    /// Preserves original spelling (accents intact) and prefers pure-ASCII tokens so Gmail `subject:`
    /// search matches reliably across all supported languages.
    static func diveSubjectKeywords(for headers: [Header]) -> [String] {
        let stopwords: Set<String> = [
            "your", "from", "with", "that", "this", "have", "been", "will", "for", "the", "and", "you", "are",
            "della", "delle", "degli", "dello", "nella", "nelle", "sulla", "per", "con", "tuo", "tua", "tuoi", "tue", "vostro", "vostra",
            "votre", "pour", "avec", "dans", "vous", "nous", "cette", "sont", "une", "les", "des",
            "ihre", "ihren", "ihrer", "deine", "deinen", "fuer", "fur", "von", "mit", "und", "der", "die", "das", "den", "dem", "ein", "eine",
            "para", "con", "por", "tus", "sus", "del", "los", "las", "una", "este", "esta",
            "voor", "van", "met", "het", "een", "jouw", "deze", "over", "naar",
            "seu", "sua", "seus", "suas", "com", "dos", "das", "uma", "pelo", "pela",
        ]
        let trimChars = CharacterSet.punctuationCharacters.union(.symbols)
        var shared: Set<String>?
        for header in headers {
            // Keep original lowercase spelling (no diacritic stripping) while filtering numbers/months via pattern().
            let patternTokens = Set(MailTriage.pattern(of: header.subject).tokens)
            let tokens = Set(header.subject.split(whereSeparator: \.isWhitespace).compactMap { raw -> String? in
                let word = raw.trimmingCharacters(in: trimChars).lowercased()
                let folded = word.folding(options: .diacriticInsensitive, locale: nil)
                guard word.count >= 4, word.allSatisfy(\.isLetter),
                      patternTokens.contains(folded), !stopwords.contains(folded) else { return nil }
                return word
            })
            shared = shared?.intersection(tokens) ?? tokens
        }
        guard let shared, !shared.isEmpty else { return [] }
        let ascii = shared.filter { $0.allSatisfy(\.isASCII) }
        let pool = ascii.isEmpty ? shared : ascii
        return Array(pool.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }.prefix(2))
    }

    func dive(_ source: Source) async throws {
        guard source.listOlder != nil || source.listOlderWithSubjects != nil, let count = dives?.count, count > 0 else { return }
        let started = SuspendingClock.now
        defer { timings.diveSeconds = (timings.diveSeconds ?? 0) + Self.seconds(started.duration(to: .now)) }
        for index in 0..<count where dives?[index].done == false {
            try await dive(index, source)
        }
    }

    func dive(_ index: Int, _ source: Source) async throws {
        do {
            try await listDive(index, source)
        } catch {
            // A failed listing or header fetch ends this dive only, when the source counts the error
            // as one that loses a message rather than the scan (Apple Mail timing out on a large
            // folder). Cancellation and scan-stopping errors (Gmail quota, sign-in) still stop it.
            guard !Task.isCancelled, !(error is CancellationError), source.isMessageLevel(error) else { throw error }
            dives?[index].failure = Self.diveFailureReason(error)
            dives?[index].done = true
            Self.log.notice("Dive \(index, privacy: .public) ended early: \(Self.skipReason(error), privacy: .public)")
            onUpdate(self, false)
            return
        }
        keepDive(index, source)
    }

    /// The reason a dive ended early, for the report: short and free of message content.
    static func diveFailureReason(_ error: Error) -> String {
        "Listing older mail failed: " + skipReason(error)
    }

    private func listDive(_ index: Int, _ source: Source) async throws {
        // Listing, sender by sender, page by page, up to the cap.
        while let current = dives?[index], current.senderIndex < current.senders.count, !current.listCapReached {
            try Task.checkCancellation()
            onUpdate(self, false)
            let started = SuspendingClock.now
            let sender = current.senders[current.senderIndex]
            let period = current.periods[current.senderIndex]
            let groups = current.subjectGroups.indices.contains(current.senderIndex) ? current.subjectGroups[current.senderIndex] : []
            let page: Page
            if let filtered = source.listOlderWithSubjects {
                page = try await filtered(sender, period, groups, current.pageToken)
            } else if let plain = source.listOlder {
                page = try await plain(sender, period, current.pageToken)
            } else {
                return
            }
            timings.listRequestSeconds += Self.seconds(started.duration(to: .now))
            var item = current
            let known = Set(item.listed)
            let fresh = page.ids.filter { foundBy[$0] == nil && !dived.contains($0) && !known.contains($0) }
            for header in page.headers where headers[header.id] == nil { headers[header.id] = header }
            let room = Self.diveListCap - item.listed.count
            item.listed += fresh.prefix(room)
            if fresh.count > room { item.listCapReached = true }
            if let next = page.nextToken, next != item.pageToken, !item.listCapReached {
                item.pageToken = next
            } else {
                item.senderIndex += 1
                item.pageToken = nil
            }
            dives?[index] = item
        }
        // Headers of what was listed, fetched concurrently within the pacer window.
        if let current = dives?[index], current.headerIndex < current.listed.count {
            let remaining = Array(current.listed[current.headerIndex...])
            try await fetchHeaders(remaining, source) {
                while let item = dives?[index], item.headerIndex < item.listed.count,
                      headers[item.listed[item.headerIndex]] != nil || failureReasons[item.listed[item.headerIndex]] != nil {
                    dives?[index].headerIndex += 1
                }
                onUpdate(self, false)
            }
            let count = dives?[index].listed.count ?? 0
            dives?[index].headerIndex = count
        }
    }

    private func keepDive(_ index: Int, _ source: Source) {
        guard var item = dives?[index] else { return }
        // Only the series itself: listed messages that cluster with its known members.
        let members = Set(item.members)
        var clusterByHeader = [String: Int]()
        for (clusterIdx, cluster) in clusters.enumerated() {
            for header in cluster.headers { clusterByHeader[header.id] = clusterIdx }
        }
        let grouped = MailTriage.clusters(item.members.compactMap { headers[$0] } + item.listed.compactMap { headers[$0] })
        var kept = [Header]()
        var keptByCluster = [Int?: [Header]]()
        for group in grouped {
            guard let memberID = group.headers.first(where: { members.contains($0.id) })?.id else { continue }
            let origin = clusterByHeader[memberID]
            for header in group.headers where !members.contains(header.id) && !dived.contains(header.id) && foundBy[header.id] == nil {
                kept.append(header)
                keptByCluster[origin, default: []].append(header)
                if let origin { diveClusters[header.id] = origin }
            }
        }
        kept.sort { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
        item.kept = kept.map(\.id)
        item.done = true
        dives?[index] = item
        for header in kept {
            dived.insert(header.id)
            ids.append(header.id)
        }
        // Like any unread series member, built by the same function triage uses: merchant, channel and
        // kind of its own cluster's newest stated payment (falling back to the series), no amount,
        // and no product: nothing read speaks for these older messages, and the plan may have changed since.
        if let candidate = result.candidates.first(where: { $0.id == item.candidateID }) {
            let stated = candidate.evidence.filter { $0.certainty != .inferred && MailTriage.inferableKinds.contains($0.kind) }
            let fallbackTemplate = stated.max(by: { $0.date < $1.date })
            for (origin, groupHeaders) in keptByCluster {
                let clusterTemplate = origin.flatMap { idx in
                    stated.filter { clusterByHeader[$0.messageID] == idx }.max(by: { $0.date < $1.date })
                } ?? fallbackTemplate
                if let template = clusterTemplate {
                    let ordered = groupHeaders.sorted { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
                    inferred += MailTriage.inferred(for: ordered, merchant: template.merchant, channel: template.channel,
                                                    kind: template.kind, product: nil).map { link($0, source) }
                }
            }
        }
    }

    // MARK: Completion

    /// Fixes the completion pass from the first-pass result: for each suggestion (never a dismissed
    /// merchant), its inferred messages, oldest first, capped per suggestion. Raises the plan.
    func planCompletion() {
        var queue = [String](), queued = Set<String>()
        var touched = 0
        var clusterOf = diveClusters
        for (index, cluster) in clusters.enumerated() {
            for header in cluster.headers { clusterOf[header.id] = index }
        }
        for candidate in result.candidates {
            let stated = candidate.evidence.filter { $0.certainty != .inferred && MailTriage.inferableKinds.contains($0.kind) }
            var templateByCluster = [Int: MailEvidence]()
            for item in stated {
                guard let cluster = clusterOf[item.messageID] else { continue }
                if let existing = templateByCluster[cluster], existing.date >= item.date { continue }
                templateByCluster[cluster] = item
            }
            var dates = [String: Date]()
            var kinds = [String: MailEvidence.Kind]()
            for item in candidate.evidence where item.certainty == .inferred {
                let id = item.messageID
                guard read[id] == nil, failureReasons[id] == nil else { continue }
                dates[id] = min(dates[id] ?? item.date, headers[id]?.date ?? item.date)
                kinds[id] = item.kind
            }
            // Older members the dive found: the earliest of them gives the first payment.
            for dive in dives ?? [] where dive.candidateID == candidate.id {
                for id in dive.kept where read[id] == nil && failureReasons[id] == nil {
                    if let date = headers[id]?.date {
                        dates[id] = date
                        if kinds[id] == nil {
                            kinds[id] = clusterOf[id].flatMap { templateByCluster[$0]?.kind }
                        }
                    }
                }
            }
            var ids = dates.keys.sorted { dates[$0]! != dates[$1]! ? dates[$0]! < dates[$1]! : $0 < $1 }
            // Skip duplicate upcoming-charge reminders from the same cluster within 10 days of an
            // already-read or kept reminder (e.g. insurers sending 6 reminders for one yearly renewal).
            let readNoticeDates: [Int: [Date]] = Dictionary(grouping: candidate.evidence.filter {
                $0.certainty != .inferred && $0.kind == .upcomingCharge && clusterOf[$0.messageID] != nil
            }, by: { clusterOf[$0.messageID]! }).mapValues { $0.map(\.date) }
            var keptNoticeDates = readNoticeDates
            ids = ids.filter { id in
                guard kinds[id] == .upcomingCharge, let cluster = clusterOf[id], let date = dates[id] else { return true }
                let near = keptNoticeDates[cluster, default: []].contains { abs($0.timeIntervalSince(date)) <= 10 * 86_400 }
                if near { return false }
                keptNoticeDates[cluster, default: []].append(date)
                return true
            }
            guard !ids.isEmpty else { continue }
            touched += 1
            let fallbackTemplate = stated.max(by: { $0.date < $1.date })
            let cap = Self.completionCapPerSuggestion
            let picked = ids.count > cap ? Array(ids.prefix(Self.completionEarliest) + ids.suffix(cap - Self.completionEarliest)) : ids
            for id in picked where queued.insert(id).inserted {
                queue.append(id)
                if let template = clusterOf[id].flatMap({ templateByCluster[$0] }) ?? fallbackTemplate {
                    completionTemplates[id] = template
                }
            }
        }
        completion = queue
        completionSuggestions = touched
        plannedReads = max(plannedReads, fullReads + failedReads) + queue.count
    }

    /// Reads what is left of the completion pass through the normal read path. Resumable: what
    /// was read or skipped is not read again.
    func complete(_ source: Source) async throws {
        let remaining = (completion ?? []).filter { read[$0] == nil && failureReasons[$0] == nil }
        guard !remaining.isEmpty else { return }
        let started = SuspendingClock.now
        defer { timings.completionSeconds = (timings.completionSeconds ?? 0) + Self.seconds(started.duration(to: .now)) }
        try Task.checkCancellation()
        try await readRound(remaining, source)
    }

    func settle(_ cluster: MailTriage.Cluster, _ source: Source) async throws {
        let address = cluster.headers.first.flatMap { MailTriage.intermediaryAddress($0.sender) }
        while true {
            if pending == nil {
                // An intermediary address is read message by message only once its probe found billing.
                if let address {
                    switch probe(address) {
                    case .nothingFound: return
                    case .probe(let ids):
                        pending = ids
                        clusterRounds[clusterIndex, default: []].append(ids)
                    case .transactional: break
                    }
                }
            }
            if pending == nil {
                // A message that failed is left out, so triage neither waits for it nor infers onto it.
                let live = MailTriage.Cluster(key: cluster.key, headers: cluster.headers.filter { failureReasons[$0.id] == nil })
                let resolution = address == nil
                    ? MailTriage.resolve(live, read: read)
                    : MailTriage.resolve(live, read: read, readMoreCap: MailTriage.transactionalReadMoreCap, finalRound: beyondSample)
                switch resolution {
                case .settled(let evidence):
                    inferred += evidence.map { link($0, source) }
                    return
                case .readMore(let more):
                    let fresh = more.map(\.id).filter { read[$0] == nil && failureReasons[$0] == nil }
                    guard !fresh.isEmpty, rounds < Self.maxRounds else { return }
                    let sampled = Set(MailTriage.sample(live).map(\.id))
                    if fresh.contains(where: { !sampled.contains($0) }) { beyondSample = true }
                    if rounds > 0 { plannedReads += fresh.count }
                    rounds += 1
                    pending = fresh
                    clusterRounds[clusterIndex, default: []].append(fresh)
                }
            }
            try Task.checkCancellation()
            let batch = (pending ?? []).filter { read[$0] == nil && failureReasons[$0] == nil }
            let lookAhead = upcomingSampleIDs(excluding: Set(batch),
                                              limit: source.fetchMessages != nil ? Self.batchFetchSize : Self.fetchAhead)
            try await readRound(batch, source, lookAhead: lookAhead)
            pending = nil
        }
    }

    /// Up to `limit` unread, un-prefetched sample IDs from the next non-intermediary clusters so
    /// single-message clusters overlap network fetches with the current cluster's extraction.
    private func upcomingSampleIDs(excluding current: Set<String>, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var picked = [String]()
        var seen = current
        for index in (clusterIndex + 1)..<clusters.count {
            let cluster = clusters[index]
            if cluster.headers.first.flatMap({ MailTriage.intermediaryAddress($0.sender) }) != nil { continue }
            for header in MailTriage.sample(cluster) {
                let id = header.id
                guard read[id] == nil, prefetched[id] == nil, failureReasons[id] == nil, seen.insert(id).inserted else { continue }
                picked.append(id)
                if picked.count >= limit { return picked }
            }
        }
        return picked
    }

    /// The state of an intermediary address, recomputed from the reads each time so it never
    /// sticks, and recorded for the report. Turning transactional adds the samples of its
    /// clusters to the plan, in place of the probe planned for it.
    private func probe(_ address: String) -> MailTriage.AddressState {
        let live = (addressMail[address] ?? []).filter { failureReasons[$0] == nil }.compactMap { headers[$0] }
        let state = MailTriage.addressState(live, read: read)
        switch state {
        case .probe: break
        case .nothingFound: addressStates[address] = state
        case .transactional:
            if addressStates[address] != .transactional {
                let own = clusters.filter { $0.headers.first.flatMap { MailTriage.intermediaryAddress($0.sender) } == address }
                plannedReads += max(0, own.reduce(0) { $0 + MailTriage.sample($1).count } - MailTriage.probeReads(live))
            }
            addressStates[address] = state
        }
        return state
    }

    private struct Fetch: Sendable {
        let id: String
        let result: Result<Fetched, Error>
        let seconds: Double
    }

    /// Reads a round in order of completion, fetching up to `fetchAhead` messages while one is
    /// extracted (filling spare slots from `lookAhead` so single-message clusters overlap fetch with
    /// extraction). A fetched message is kept in `prefetched` until its evidence is committed, so an
    /// interruption at any point repeats neither a fetch that finished nor an extraction that did.
    private func readRound(_ queue: [String], _ source: Source, lookAhead: [String] = []) async throws {
        guard !queue.isEmpty else { return }
        if let fetchBatch = source.fetchMessages {
            try await readRoundBatched(queue, source, fetchBatch: fetchBatch, lookAhead: lookAhead)
            return
        }
        let fetch = source.message
        // Fetched by an interrupted run or prior look-ahead; nothing else adds to it for these ids until fetched here.
        let kept = queue.map { prefetched[$0] }
        let pdfs = queue.map { readsAllPDFs($0) }
        let aheadIDs = lookAhead.filter { prefetched[$0] == nil && read[$0] == nil && failureReasons[$0] == nil }
        let aheadPDFs = aheadIDs.map { readsAllPDFs($0) }
        let queueSet = Set(queue)
        var next = 0
        var nextAhead = 0
        var remaining = queue.count
        var inFlight = 0
        try await withThrowingTaskGroup(of: Fetch.self) { group in
            func launch() {
                if next < queue.count {
                    let id = queue[next], cached = kept[next], readPDFs = pdfs[next]
                    next += 1
                    inFlight += 1
                    group.addTask {
                        if let cached { return Fetch(id: id, result: .success(cached), seconds: 0) }
                        let started = SuspendingClock.now
                        do {
                            let (message, date) = try await fetch(id, readPDFs)
                            return Fetch(id: id, result: .success(Fetched(message: message, date: date)),
                                         seconds: Self.seconds(started.duration(to: .now)))
                        } catch {
                            return Fetch(id: id, result: .failure(error), seconds: Self.seconds(started.duration(to: .now)))
                        }
                    }
                } else if remaining > 0, nextAhead < aheadIDs.count {
                    let id = aheadIDs[nextAhead], readPDFs = aheadPDFs[nextAhead]
                    nextAhead += 1
                    inFlight += 1
                    group.addTask {
                        let started = SuspendingClock.now
                        do {
                            let (message, date) = try await fetch(id, readPDFs)
                            return Fetch(id: id, result: .success(Fetched(message: message, date: date)),
                                         seconds: Self.seconds(started.duration(to: .now)))
                        } catch {
                            return Fetch(id: id, result: .failure(error), seconds: Self.seconds(started.duration(to: .now)))
                        }
                    }
                }
            }
            for _ in 0..<min(Self.fetchAhead, queue.count + aheadIDs.count) { launch() }
            // After a failure the fetches already under way are drained and kept, not lost.
            var failure: Error?
            while true {
                let waited = SuspendingClock.now
                guard let item = try await group.next() else { break }
                inFlight -= 1
                if failure == nil { timings.waitingForMessagesSeconds += Self.seconds(waited.duration(to: .now)) }
                timings.messageRequestSeconds += item.seconds
                let isAhead = !queueSet.contains(item.id)
                switch item.result {
                case .success(let fetched):
                    prefetched[item.id] = fetched
                    // A message kept from an interrupted run reports the time of its real fetch.
                    if item.seconds > 0 { messageTimings[item.id, default: MessageTiming()].fetchSeconds = item.seconds }
                    if isAhead { continue }
                    remaining -= 1
                    guard failure == nil else { continue }
                    if Task.isCancelled { failure = CancellationError(); continue }
                    while inFlight < Self.fetchAhead, (next < queue.count || (remaining > 0 && nextAhead < aheadIDs.count)) {
                        launch()
                    }
                    do {
                        try await extract(item.id, fetched, source)
                    } catch {
                        failure = error
                        group.cancelAll()
                    }
                case .failure(let error):
                    if !isAhead { remaining -= 1 }
                    if isAhead {
                        // Look-ahead prefetch failures on unreached clusters must not mark the message skipped.
                        if !Task.isCancelled && !(error is CancellationError) && !source.isMessageLevel(error) && failure == nil {
                            failure = error
                            group.cancelAll()
                        }
                        continue
                    }
                    if !Task.isCancelled && !(error is CancellationError) && source.isMessageLevel(error) {
                        messageTimings[item.id, default: MessageTiming()].fetchSeconds = item.seconds
                        failedReads += 1
                        skip(item.id, error)
                        if failure == nil {
                            while inFlight < Self.fetchAhead, (next < queue.count || (remaining > 0 && nextAhead < aheadIDs.count)) {
                                launch()
                            }
                        }
                        continue
                    }
                    if failure == nil {
                        failure = error
                        group.cancelAll()
                    }
                }
            }
            if let failure { throw failure }
        }
    }

    /// Cancels any cross-cluster background prefetch task cleanly before diving, finishing, or aborting.
    func cancelPendingBatchFetch() async {
        guard let pending = pendingBatchFetch else { return }
        pendingBatchFetch = nil
        pending.task.cancel()
        _ = try? await pending.task.value
    }

    /// Batched fetch path for IMAP: fetches up to `batchFetchSize` un-prefetched messages in
    /// grouped IMAP round-trips while keeping a single background prefetch task alive across
    /// clusters so network I/O overlaps seamlessly with on-device extraction.
    private func readRoundBatched(
        _ queue: [String],
        _ source: Source,
        fetchBatch: @escaping @MainActor (_ requests: [(id: String, readAllPDFs: Bool)]) async throws -> [String: Result<(BillingMessage, Date), Error>],
        lookAhead: [String]
    ) async throws {
        let queueSet = Set(queue)
        let alreadyInFlight = pendingBatchFetch?.ids ?? []
        let needed = queue.filter { prefetched[$0] == nil && !alreadyInFlight.contains($0) }
        let aheadIDs = lookAhead.filter {
            prefetched[$0] == nil && read[$0] == nil && failureReasons[$0] == nil && !queueSet.contains($0) && !alreadyInFlight.contains($0)
        }
        var batches = [[String]]()
        var cursor = 0
        while cursor < needed.count {
            let end = min(cursor + Self.batchFetchSize, needed.count)
            batches.append(Array(needed[cursor..<end]))
            cursor = end
        }
        if !aheadIDs.isEmpty {
            if let lastCount = batches.last?.count, lastCount < Self.batchFetchSize {
                let room = Self.batchFetchSize - lastCount
                batches[batches.count - 1].append(contentsOf: aheadIDs.prefix(room))
                let leftover = Array(aheadIDs.dropFirst(room))
                if !leftover.isEmpty { batches.append(leftover) }
            } else {
                batches.append(Array(aheadIDs.prefix(Self.batchFetchSize)))
            }
        }
        var nextBatchIndex = 0
        func startNextBatch() {
            guard pendingBatchFetch == nil, nextBatchIndex < batches.count else { return }
            let ids = batches[nextBatchIndex].filter { prefetched[$0] == nil && read[$0] == nil && failureReasons[$0] == nil }
            nextBatchIndex += 1
            guard !ids.isEmpty else {
                startNextBatch()
                return
            }
            let requests = ids.map { ($0, readsAllPDFs($0)) }
            let task = Task { @MainActor in
                let started = SuspendingClock.now
                let map = try await fetchBatch(requests)
                return (map, Self.seconds(started.duration(to: .now)))
            }
            pendingBatchFetch = PendingBatchFetch(ids: Set(ids), task: task)
        }
        func drainPending() async throws -> [String: Error] {
            guard let active = pendingBatchFetch else { return [:] }
            pendingBatchFetch = nil
            let waited = SuspendingClock.now
            let (map, seconds) = try await active.task.value
            timings.waitingForMessagesSeconds += Self.seconds(waited.duration(to: .now))
            timings.messageRequestSeconds += seconds
            let perMessage = map.isEmpty ? 0 : seconds / Double(map.count)
            var messageErrors = [String: Error]()
            for (id, result) in map {
                switch result {
                case .success(let pair):
                    prefetched[id] = Fetched(message: pair.0, date: pair.1)
                    if perMessage > 0 { messageTimings[id, default: MessageTiming()].fetchSeconds = perMessage }
                case .failure(let error):
                    if queueSet.contains(id) {
                        messageErrors[id] = error
                        if perMessage > 0 { messageTimings[id, default: MessageTiming()].fetchSeconds = perMessage }
                    } else if !Task.isCancelled && !(error is CancellationError) && !source.isMessageLevel(error) {
                        throw error
                    }
                }
            }
            return messageErrors
        }
        startNextBatch()
        var batchErrors = [String: Error]()
        for id in queue {
            try Task.checkCancellation()
            while prefetched[id] == nil && batchErrors[id] == nil {
                if pendingBatchFetch == nil { startNextBatch() }
                guard pendingBatchFetch != nil else { break }
                let errors = try await drainPending()
                batchErrors.merge(errors) { _, new in new }
                startNextBatch()
            }
            // Keep the next batch running in the background while extracting this message.
            startNextBatch()
            if let error = batchErrors[id] {
                if !Task.isCancelled && !(error is CancellationError) && source.isMessageLevel(error) {
                    failedReads += 1
                    skip(id, error)
                    continue
                }
                throw error
            }
            guard let fetched = prefetched[id] else { continue }
            try await extract(id, fetched, source)
        }
        // Leave any look-ahead batch running in `pendingBatchFetch` for the next cluster instead
        // of blocking here. `readMessages` cancels it cleanly before diving, finishing, or aborting.
    }

    /// Extracts one fetched message and commits its evidence. Throws only on cancellation.
    private func extract(_ id: String, _ fetched: Fetched, _ source: Source) async throws {
        onUpdate(self, false)
        let started = SuspendingClock.now
        let countersBefore = source.extractionStats()
        var cancelled = false
        defer {
            if !cancelled && !Task.isCancelled {
                let seconds = Self.seconds(started.duration(to: .now))
                timings.extractionSeconds += seconds
                timings.extractionCalls += 1
                if ![.payPal, .googlePlay, .appStore].contains(MerchantResolver.channel(forSender: fetched.message.sender)) {
                    timings.modelRouteExtractionCalls += 1
                    timings.modelRouteBodyCharacters += fetched.message.body.count
                }
                var timing = messageTimings[id] ?? MessageTiming()
                timing.extractSeconds = seconds
                timing.bodyCharacters = fetched.message.body.count
                timing.pdfCount = fetched.message.pdfCount
                timing.pdfCharacters = fetched.message.pdfCharacters
                let priority = completion != nil ? "completion" :
                    priorities.indices.contains(clusterIndex) ? "\(priorities[clusterIndex])" : "unknown"
                var share = timings.byPriority?[priority] ?? PriorityTiming()
                share.reads += 1
                share.extractionSeconds += seconds
                // Extraction runs one message at a time, so what the counters gained over this call is this message's.
                if let countersBefore, let countersAfter = source.extractionStats() {
                    let gained = MailExtraction.Route.allCases.filter {
                        countersAfter.routes[$0, default: 0] > countersBefore.routes[$0, default: 0]
                    }
                    timing.route = gained.isEmpty ? nil : gained.map(\.rawValue).joined(separator: "+")
                    let calledModel = gained.contains { [.model, .modelRetry, .fallbackAfterRefusal].contains($0) }
                    timings.modelCalledBodyCharacters = (timings.modelCalledBodyCharacters ?? 0) + (calledModel ? fetched.message.body.count : 0)
                    share.modelSeconds = (share.modelSeconds ?? 0) + (countersAfter.modelSeconds - countersBefore.modelSeconds)
                    share.modelCalls = (share.modelCalls ?? 0) + (countersAfter.modelCalls - countersBefore.modelCalls)
                }
                messageTimings[id] = timing
                timings.byPriority = (timings.byPriority ?? [:]).merging([priority: share]) { $1 }
            }
        }
        do {
            let found: [MailEvidence]
            let template: MailEvidence? = completion != nil
                ? completionTemplates[id]
                : clusterSiblingTemplate(for: id)
            if let template, let fastExtract = source.extractCompletion {
                found = try await fastExtract(fetched.message, fetched.date, id, template)
            } else if completion == nil,
                      priorities.indices.contains(clusterIndex),
                      priorities[clusterIndex] == .oneOff,
                      let oneOffExtract = source.extractOneOff {
                found = try await oneOffExtract(fetched.message, fetched.date, id, asOf)
            } else {
                found = try await source.extract(fetched.message, fetched.date, id)
            }
            read[id] = attributed(found, sender: headers[id]?.sender ?? fetched.message.sender).map { link($0, source) }
            prefetched[id] = nil
        } catch {
            if Task.isCancelled || error is CancellationError {
                cancelled = true
                throw error
            }
            prefetched[id] = nil
            failedReads += 1
            skip(id, error)
        }
    }

    /// During triage, once an earlier message in the same cluster has cleanly settled a single
    /// inferable billing event (known merchant, `.charge` or `.upcomingCharge`), later sample
    /// siblings of that same cluster can try the deterministic sibling fast path (which falls back
    /// to full extraction on any status change, currency mismatch, or sharp price divergence).
    private func clusterSiblingTemplate(for id: String) -> MailEvidence? {
        guard clusters.indices.contains(clusterIndex) else { return nil }
        let cluster = clusters[clusterIndex]
        guard cluster.headers.contains(where: { $0.id == id }) else { return nil }
        var template: MailEvidence?
        for header in cluster.headers where header.id != id {
            guard let items = read[header.id] else { continue }
            guard items.count == 1, let only = items.first,
                  MailTriage.inferableKinds.contains(only.kind),
                  !MerchantResolver.isUnknown(only.merchant) else { return nil }
            if let existing = template {
                guard MerchantResolver.isSame(existing.merchant, only.merchant),
                      existing.channel == only.channel else { return nil }
            } else {
                template = only
            }
        }
        return template
    }

    /// Evidence that names the mailbox owner as the merchant (a receipt addressed "Dear Ana Lima"
    /// read as "Ana Lima") is the sender's, or nobody's when the owner wrote it.
    private func attributed(_ evidence: [MailEvidence], sender header: String) -> [MailEvidence] {
        guard let owner else { return evidence }
        return evidence.compactMap { item in
            guard owner.isOwnerName(item.merchant.name) else { return item }
            let sender = item.sender.isEmpty ? header : item.sender
            let identity = MerchantResolver.identity(named: nil, sender: sender)
            if owner.isOwnerAddress(sender) || owner.isOwnerName(identity.name) {
                ownerDropped += 1
                return nil
            }
            ownerReattributed += 1
            return item.with(merchant: identity)
        }
    }

    /// Every piece of evidence links to its own message, inferred evidence included.
    private func link(_ evidence: MailEvidence, _ source: Source) -> MailEvidence {
        var linked = evidence
        linked.sourceURL = source.sourceURL(evidence.messageID)
        return linked
    }

    func skip(_ id: String, _ error: Error) {
        let reason = Self.skipReason(error)
        failureReasons[id] = reason
        skipReasons[reason, default: 0] += 1
        onSkip(error)
    }

    func publish(force: Bool) {
        let now = SuspendingClock.now
        if !force, let lastPublish, lastPublish.duration(to: now) < Self.publishInterval { return }
        lastPublish = now
        published = true
        result = SubscriptionLedger.build(from: evidence, asOf: asOf)
        onUpdate(self, true)
    }

    // MARK: Reporting

    static func skipReason(_ error: Error) -> String {
        #if compiler(>=6.4)
        if #available(macOS 27.0, iOS 27.0, *), let failure = error as? LanguageModelError {
            switch failure {
            case .guardrailViolation, .refusal: return "Declined by the model"
            case .contextSizeExceeded: return "Too long for the model"
            case .unsupportedLanguageOrLocale: return "Language unsupported by the model"
            case .rateLimited: return "Model temporarily busy"
            case .timeout: return "Model timed out"
            default: break
            }
        }
        #endif
        if #available(macOS 26.0, iOS 26.0, *) {
            switch error {
            case LanguageModelSession.GenerationError.exceededContextWindowSize: return "Too long for the model"
            case LanguageModelSession.GenerationError.unsupportedLanguageOrLocale: return "Language unsupported by the model"
            case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: return "Declined by the model"
            case LanguageModelSession.GenerationError.rateLimited: return "Model temporarily busy"
            case LanguageModelSession.GenerationError.decodingFailure: return "Model response could not be read"
            case LanguageModelSession.GenerationError.assetsUnavailable: return "On-device model unavailable"
            default: break
            }
        }
        return "Processing error"
    }

    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "MailScan")

    /// Counts only. Scope names, reasons and dismissal reasons are the app's own labels.
    func logSummary(outcome: String, quotaUnits: Int? = nil) {
        var perScope: [(String, Int)] = []
        for (index, scope) in scopes.enumerated() {
            if let at = perScope.firstIndex(where: { $0.0 == scope.logName }) {
                perScope[at].1 += listedPerScope[index]
            } else {
                perScope.append((scope.logName, listedPerScope[index]))
            }
        }
        let listed = perScope.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        let implausible = implausibleScopes.map { "\(scopes[$0].logName) #\($0)" }.joined(separator: ", ")
        let skips = skipReasons.keys.sorted().map { "\($0): \(skipReasons[$0]!)" }.joined(separator: ", ")
        let dismissals = Dictionary(grouping: result.dismissed, by: \.reason.rawValue).mapValues(\.count)
        let dismissed = dismissals.keys.sorted().map { "\($0) \(dismissals[$0]!)" }.joined(separator: ", ")
        let classes = Dictionary(grouping: priorities, by: { $0 }).mapValues(\.count)
        let order = MailTriage.Priority.allCases.map { "\($0) \(classes[$0, default: 0])" }.joined(separator: ", ")
        let seconds = elapsed.components.seconds
        let units = quotaUnits.map(String.init) ?? "n/a"
        let t = timings
        func s(_ value: Double) -> String { String(Int(value.rounded())) }
        func n(_ value: Int?) -> String { value.map(String.init) ?? "n/a" }
        let byPriority = MailTriage.Priority.allCases.compactMap { priority -> String? in
            guard let share = t.byPriority?["\(priority)"] else { return nil }
            return "\(priority) \(share.reads) reads \(s(share.extractionSeconds))s (model \(share.modelSeconds.map { s($0) } ?? "n/a")s)"
        }.joined(separator: ", ")
        Self.log.notice("Scan \(outcome, privacy: .public). Phase: \(self.phase.rawValue, privacy: .public). Listed per scope: \(listed, privacy: .public). Unique ids: \(self.found, privacy: .public). Implausible scopes skipped: \(self.implausibleScopes.count, privacy: .public) [\(implausible, privacy: .public)].")
        Self.log.notice("Headers read: \(self.headersRead, privacy: .public). Outside scope: \(self.outsideScope, privacy: .public). Clusters: \(self.clusters.count, privacy: .public) (\(self.clusterIndex, privacy: .public) settled; \(order, privacy: .public)). Full reads: \(self.fullReads, privacy: .public) of ~\(self.plannedReads, privacy: .public) planned. Inferred messages: \(self.inferredMessages, privacy: .public). Dives: \(self.dives?.count ?? 0, privacy: .public), listed \(self.dives?.reduce(0) { $0 + $1.listed.count } ?? 0, privacy: .public), kept \(self.dived.count, privacy: .public) in \(Int((self.timings.diveSeconds ?? 0).rounded()), privacy: .public) s. Completion pass: \(self.completionAttempted, privacy: .public) of \(self.completion?.count ?? 0, privacy: .public) read for \(self.completionSuggestions, privacy: .public) suggestions in \(Int((self.timings.completionSeconds ?? 0).rounded()), privacy: .public) s. Owner evidence re-attributed: \(self.ownerReattributed, privacy: .public), dropped: \(self.ownerDropped, privacy: .public).")
        Self.log.notice("Skipped messages: \(self.skipped, privacy: .public) [\(skips, privacy: .public)]. Quota units: \(units, privacy: .public). Evidence: \(self.read.values.reduce(0) { $0 + $1.count } + self.inferred.count, privacy: .public). Candidates: \(self.result.candidates.count, privacy: .public). Dismissed: \(self.result.dismissed.count, privacy: .public) [\(dismissed, privacy: .public)]. Elapsed seconds: \(seconds, privacy: .public).")
        Self.log.notice("Seconds · listing \(s(t.listingSeconds), privacy: .public), headers \(s(t.headersSeconds), privacy: .public), messages \(s(t.messagesSeconds), privacy: .public). Requests · list \(s(t.listRequestSeconds), privacy: .public), header \(s(t.headerRequestSeconds), privacy: .public), message \(s(t.messageRequestSeconds), privacy: .public), waited for messages \(s(t.waitingForMessagesSeconds), privacy: .public). Extraction \(s(t.extractionSeconds), privacy: .public) over \(t.extractionCalls, privacy: .public) calls, \(t.modelRouteExtractionCalls, privacy: .public) on the model route (\(t.modelRouteBodyCharacters, privacy: .public) body characters; \(n(t.modelCalledBodyCharacters), privacy: .public) in messages that called the model). Routes · parser \(n(t.routeParser), privacy: .public), noModelOther \(n(t.routeNoModelOther), privacy: .public), noModelReceipt \(n(t.routeNoModelReceipt), privacy: .public), model \(n(t.routeModel), privacy: .public), modelRetry \(n(t.routeModelRetry), privacy: .public), fallbackAfterRefusal \(n(t.routeFallbackAfterRefusal), privacy: .public). Model calls \(n(t.modelCalls), privacy: .public), model seconds \(t.modelSeconds.map { s($0) } ?? "n/a", privacy: .public), tokens in \(n(t.inputTokens), privacy: .public) (cached \(n(t.cachedInputTokens), privacy: .public)), out \(n(t.outputTokens), privacy: .public). By priority: \(byPriority, privacy: .public).")
    }
}

/// The mailbox owner: their addresses and the names mail addresses them by. Merchants named
/// after the owner come from a salutation or a "billed to" line, never from who charged.
struct MailOwner: Codable, Equatable, Sendable {
    var addresses: [String]
    var names: [String]

    /// The account address, the name the account states, and the display name most often
    /// attached to the account address in To headers.
    static func derive(address: String?, name: String?, headers: [MailTriage.Header]) -> MailOwner? {
        derive(accounts: [MailScan.Source.Owner(address: address, name: name)], headers: headers)
    }

    /// Every account's address and stated name, and for each address the display name most
    /// often attached to it in To headers: one owner for a scan that reads several accounts.
    static func derive(accounts: [MailScan.Source.Owner], headers: [MailTriage.Header]) -> MailOwner? {
        var addresses = [String]()
        var names = [String]()
        func addName(_ name: String) {
            guard !tokens(name).isEmpty, !names.contains(where: { tokens($0) == tokens(name) }) else { return }
            names.append(name)
        }
        for account in accounts {
            if let name = account.name?.trimmingCharacters(in: .whitespacesAndNewlines) { addName(name) }
            if let own = account.address.flatMap({ MerchantResolver.parseSender($0)?.address }), !addresses.contains(own) {
                addresses.append(own)
            }
        }
        for own in addresses {
            var counts: [String: Int] = [:]
            for header in headers {
                for recipient in recipients(header.to) {
                    guard let parsed = MerchantResolver.parseSender(recipient), parsed.address == own,
                          let display = parsed.name, !tokens(display).isEmpty else { continue }
                    counts[display, default: 0] += 1
                }
            }
            if let common = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key {
                addName(common)
            }
        }
        guard !addresses.isEmpty || !names.isEmpty else { return nil }
        return MailOwner(addresses: addresses, names: names)
    }

    /// The whole name in any order, or a merchant name that is just the given name or surname.
    func isOwnerName(_ merchant: String) -> Bool {
        let merchantTokens = Self.tokens(merchant)
        guard !merchantTokens.isEmpty else { return false }
        return names.contains { name in
            let owner = Self.tokens(name)
            guard !owner.isEmpty else { return false }
            return merchantTokens == owner || (merchantTokens.count == 1 && owner.isSuperset(of: merchantTokens))
        }
    }

    func isOwnerAddress(_ sender: String) -> Bool {
        guard let address = MerchantResolver.parseSender(sender)?.address else { return false }
        return addresses.contains(address)
    }

    /// Words of two or more letters, case and diacritics folded.
    static func tokens(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return Set(folded.split { !$0.isLetter }.map(String.init).filter { $0.count >= 2 })
    }

    /// The recipients of a To header, split on commas outside quotes and angle brackets.
    static func recipients(_ header: String) -> [String] {
        var parts = [String](), current = "", quoted = false, angled = false
        for character in header {
            switch character {
            case "\"": quoted.toggle(); current.append(character)
            case "<": angled = true; current.append(character)
            case ">": angled = false; current.append(character)
            case "," where !quoted && !angled:
                parts.append(current)
                current = ""
            default: current.append(character)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension MailEvidence {
    /// The same evidence attributed to another merchant.
    func with(merchant: MerchantIdentity) -> MailEvidence {
        MailEvidence(messageID: messageID, date: date, channel: channel, merchant: merchant, product: product, kind: kind,
                     certainty: certainty, amount: amount, isIntroductoryAmount: isIntroductoryAmount, currency: currency,
                     statedCycle: statedCycle, nextChargeDate: nextChargeDate, accessEnds: accessEnds, reference: reference,
                     subscriptionReference: subscriptionReference, paymentMethod: paymentMethod, excerpt: excerpt,
                     subject: subject, sender: sender, sourceURL: sourceURL, file: file)
    }
}
