import Foundation

/// Header-first triage. Messages from one sender with one subject pattern form a series.
/// A sample of each series is read in full; the rest is inferred from the sample or skipped.
enum MailTriage {
    typealias Header = MailMessageHeader

    struct Cluster: Sendable {
        let key: String
        /// Newest first.
        let headers: [Header]
    }

    enum Resolution: Sendable {
        /// The sample did not settle the cluster. Read these, then resolve again.
        case readMore([Header])
        /// Inferred evidence for the unread rest (may be empty).
        case settled([MailEvidence])
    }

    /// Clusters up to this size are read completely.
    static let readAllUpTo = 3
    /// The newest messages carry the current price, plan and state.
    static let newestSampled = 2
    /// Clusters larger than this add an interior midpoint between newest and oldest.
    static let midSampleAbove = 12
    /// Above this size two messages between newest and oldest are sampled instead of one.
    static let wideSeries = 24
    /// Most messages a second round reads in one cluster.
    static let readMoreCap = 40
    /// The second-round cap for an intermediary address that proved transactional. Its
    /// receipts name a different merchant each and the parser reads them without the model,
    /// so reading them costs quota but no model time.
    static let transactionalReadMoreCap = 200
    /// Only these kinds are propagated to unread siblings. Every date of a charge or a
    /// reminder matters to cadence and recency. Terminal or one-time kinds (cancelled,
    /// ended, refund, failure, start, mandate, price change) are only ever stated: the
    /// newest message is always read, so the current state of a series is never inferred.
    static let inferableKinds: Set<MailEvidence.Kind> = [.charge, .upcomingCharge]

    // MARK: Clustering

    static func clusters(_ headers: [Header]) -> [Cluster] {
        struct Pattern {
            let tokens: [String]
            var maskable = Set<Int>()
            var headers: [Header] = []
        }
        struct Bucket {
            var patterns: [String: Pattern] = [:]
            var intermediary = false
        }
        var buckets: [String: Bucket] = [:]
        var seen = Set<String>()
        for header in headers where seen.insert(header.id).inserted {
            let subject = pattern(of: header.subject)
            let bucketKey = senderKey(header.sender) + "\u{1F}" + subject.classes
            let patternKey = subject.tokens.joined(separator: " ")
            var bucket = buckets[bucketKey] ?? Bucket()
            var entry = bucket.patterns[patternKey] ?? Pattern(tokens: subject.tokens)
            entry.maskable.formUnion(subject.variable)
            entry.headers.append(header)
            bucket.patterns[patternKey] = entry
            bucket.intermediary = bucket.intermediary || isIntermediary(header.sender)
            buckets[bucketKey] = bucket
        }

        var result = [Cluster]()
        for (bucketKey, bucket) in buckets {
            let keys = bucket.patterns.keys.sorted()
            var parent = Array(keys.indices)
            func root(_ index: Int) -> Int {
                var index = index
                while parent[index] != index {
                    parent[index] = parent[parent[index]]
                    index = parent[index]
                }
                return index
            }
            // An intermediary's subjects differ by the merchant they name, so only identical
            // patterns join. A merchant's own subjects may differ in one or two capitalised
            // tokens (a name), provided most of the subject is shared.
            if !bucket.intermediary {
                var firstWithMask: [String: Int] = [:]
                for (index, key) in keys.enumerated() {
                    let entry = bucket.patterns[key]!
                    for mask in masks(entry.tokens, variable: entry.maskable) {
                        if let other = firstWithMask[mask] {
                            let (lhs, rhs) = (root(index), root(other))
                            if lhs != rhs { parent[max(lhs, rhs)] = min(lhs, rhs) }
                        } else {
                            firstWithMask[mask] = index
                        }
                    }
                }
            }
            var groups: [Int: [Header]] = [:]
            for (index, key) in keys.enumerated() { groups[root(index), default: []] += bucket.patterns[key]!.headers }
            for (representative, members) in groups {
                let sorted = members.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
                result.append(Cluster(key: bucketKey + "\u{1F}" + keys[representative], headers: sorted))
            }
        }
        return result.sorted { $0.key < $1.key }
    }

    /// The pattern with one, or two, of its variable positions replaced by `*`.
    private static func masks(_ tokens: [String], variable: Set<Int>) -> [String] {
        let positions = variable.sorted()
        func masked(_ hidden: [Int]) -> String {
            var tokens = tokens
            for index in hidden { tokens[index] = "*" }
            return tokens.joined(separator: " ")
        }
        var result = [String]()
        // Shared tokens must outnumber the differing ones.
        if tokens.count >= 3 { result += positions.map { masked([$0]) } }
        if tokens.count >= 5 {
            for (offset, first) in positions.enumerated() {
                for second in positions.dropFirst(offset + 1) { result.append(masked([first, second])) }
            }
        }
        return result
    }

    static func isIntermediary(_ sender: String) -> Bool {
        MerchantResolver.channel(forSender: sender) != .direct
    }

    /// Lowercased address without a `+tag`, digits collapsed: bounce and per-account
    /// addresses of one sender stay one sender.
    static func senderKey(_ sender: String) -> String {
        guard let parsed = MerchantResolver.parseSender(sender) else {
            return sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        // The full host, not the registrable domain: shop-1.example.com and shop-2.example.com differ.
        let host = parsed.address.split(separator: "@").last.map(String.init) ?? parsed.domain
        var local = ""
        for character in parsed.address.prefix(while: { $0 != "@" && $0 != "+" }) {
            if character.isNumber {
                if local.last != "#" { local.append("#") }
            } else {
                local.append(character)
            }
        }
        return local + "@" + host
    }

    /// Subject tokens with numbers, dates, month names and amounts replaced by `#`, the
    /// positions of capitalised words that may vary, and the notice classes the subject names.
    static func pattern(of subject: String) -> (tokens: [String], variable: Set<Int>, classes: String) {
        var text = Substring(subject.trimmingCharacters(in: .whitespacesAndNewlines))
        stripping: while true {
            for prefix in replyPrefixes where text.lowercased().hasPrefix(prefix) {
                text = text.dropFirst(prefix.count).drop { $0.isWhitespace }
                continue stripping
            }
            break
        }
        var tokens = [String]()
        var variable = Set<Int>()
        var classes = Set<String>()
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let trimmed = raw.trimmingCharacters(in: edgeCharacters)
            guard !trimmed.isEmpty else { continue }
            let folded = trimmed.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            if let stems = noticeStems[String(folded.prefix(3))] {
                for (stem, name) in stems where folded.hasPrefix(stem) { classes.insert(name) }
            }
            if trimmed.contains(where: \.isNumber) || monthNames.contains(folded) || currencyCodes.contains(folded) {
                if tokens.last != "#" { tokens.append("#") }
                continue
            }
            if trimmed.first?.isUppercase == true { variable.insert(tokens.count) }
            tokens.append(folded)
        }
        return (tokens, variable, classes.sorted().joined(separator: ","))
    }

    private static let replyPrefixes = ["re:", "fwd:", "fw:", "aw:", "wg:", "tr:", "rv:", "r:", "i:"]
    private static let edgeCharacters = CharacterSet.punctuationCharacters.union(.symbols)
    private static let currencyCodes: Set<String> = ["eur", "usd", "gbp", "chf", "sek", "nok", "dkk", "pln", "czk", "huf", "brl", "cad", "aud"]
    // English, Italian, French, German, Spanish, Dutch and Portuguese, folded. Abbreviations
    // that are also common words ("set", "out", "ago") are left out.
    private static let monthNames: Set<String> = Set("""
        january february march april may june july august september october november december \
        jan feb mar apr jun jul aug sep sept oct nov dec \
        gennaio febbraio marzo aprile maggio giugno luglio agosto settembre ottobre novembre dicembre gen mag giu lug ott dic \
        janvier fevrier mars avril mai juin juillet aout septembre octobre decembre janv fevr avr juil \
        januar februar marz juni juli oktober dezember mrz okt dez \
        enero febrero abril mayo junio julio septiembre setiembre octubre noviembre diciembre ene abr \
        januari februari maart mei augustus mrt \
        janeiro fevereiro marco maio junho julho setembro outubro novembro dezembro fev
        """.split(separator: " ").map(String.init))

    // Subjects naming one of these notices never share a cluster with ordinary receipts.
    // Stems are folded prefixes; a false positive only splits a cluster.
    private static let noticeStems: [String: [(String, String)]] = {
        let classes = [
            "cancelled": "cancel annul geannul disdett disdic resili kundig gekundig storn opzeg opgezeg beeindig",
            "ended": "ended ending expir scadut terminat termine terminad beendet abgelaufen caducad verlopen encerrad paus gepauzeerd sospes sospens suspend suspens gesperrt opgeschort deactivat disattiv desactiv deaktiv",
            "refund": "refund rimbors rembours erstatt ruckerstatt reembols terugbetal gutschrift",
            "failed": "fail declin unsuccessful unpaid overdue rifiut insolut fallit echec echou impaye fehlgeschlag abgelehnt rechaz fallid mislukt geweigerd recusad falh mahnung sollecit achterstal",
            "price": "price pricing prezz prix tarif preis precio prijs preco reajust aument augment erhoh",
            "trial": "trial prova essai testphase testzeit probe prueba proef teste",
            "started": "welcome benvenut bienvenu bienvenid willkommen welkom bem-vind activated attivat activad aktiviert geactiveerd ativad reactivat riattiv reactiv resumed",
        ]
        var index: [String: [(String, String)]] = [:]
        for (name, stems) in classes {
            for stem in stems.split(separator: " ").map(String.init) { index[String(stem.prefix(3)), default: []].append((stem, name)) }
        }
        return index
    }()

    // MARK: Sampling

    /// The messages of a cluster to read in full first, newest first. Small clusters are read
    /// completely. Medium clusters (4–12): the newest two and oldest. Larger ones add one (two above 24) between.
    static func sample(_ cluster: Cluster) -> [Header] {
        let headers = cluster.headers
        guard headers.count > readAllUpTo else { return headers }
        var picks = Set(0..<newestSampled)
        picks.insert(headers.count - 1)
        let spread = headers.count > wideSeries ? 2 : (headers.count > midSampleAbove ? 1 : 0)
        if spread > 0 {
            let span = headers.count - 1 - newestSampled
            for step in 1...spread { picks.insert(newestSampled + span * step / (spread + 1)) }
        }
        return picks.sorted().map { headers[$0] }
    }

    // MARK: Resolution

    private struct Series {
        let merchant: MerchantIdentity
        let channel: MailEvidence.Channel
        let kind: MailEvidence.Kind
        let product: String?
    }

    private enum Verdict { case series(Series), noBilling, statedOnly, mixed }

    /// `read` maps message id → the evidence extraction produced for it (empty array = nothing found).
    /// The whole sample is read before anything is decided. `readMore` beyond the sample only when
    /// the sample disagrees on merchant or kind, or mixes evidence with nothing. After that second
    /// round the result is always `settled`.
    ///
    /// `finalRound` says whether that second round already happened. By default it is judged from
    /// the reads (more of the cluster read than its sample); a caller whose cluster may hold reads
    /// made for another reason (an intermediary address probe) states it.
    static func resolve(_ cluster: Cluster, read: [String: [MailEvidence]], readMoreCap: Int = readMoreCap,
                        finalRound: Bool? = nil) -> Resolution {
        let done = cluster.headers.filter { read[$0.id] != nil }
        let unread = cluster.headers.filter { read[$0.id] == nil }
        guard !unread.isEmpty else { return .settled([]) }
        let sampled = sample(cluster)
        let finalRound = finalRound ?? (done.count > sampled.count)
        if !finalRound {
            let missing = sampled.filter { read[$0.id] == nil }
            if !missing.isEmpty { return .readMore(missing) }
        }
        let results = done.map { read[$0.id] ?? [] }
        switch verdict(results) {
        case .series(let series): return .settled(infer(series, for: unread))
        // A unanimous series of one stated-only kind (per-ride authorisations, repeated
        // notices) would only repeat itself: reading more of it adds nothing.
        case .noBilling, .statedOnly: return .settled([])
        case .mixed:
            if !finalRound { return .readMore(Array(unread.prefix(readMoreCap))) }
            // After the second round, a series is still inferred when at least two thirds of what was
            // read agree and the rest yielded nothing. Otherwise the unread rest is skipped.
            let found = results.filter { !$0.isEmpty }
            if found.count * 3 >= results.count * 2, case .series(let series) = verdict(found) {
                return .settled(infer(series, for: unread))
            }
            return .settled([])
        }
    }

    // MARK: Intermediary addresses

    /// What the mail of one intermediary address has shown so far. An intermediary writes
    /// receipts from one address and marketing from others; only the receipts name a merchant
    /// per message. Each address is probed first and read message by message only once a read
    /// found billing evidence. A transactional address also sends notices (sign-ins, policy
    /// updates), so the probe looks where receipts are: billing-worded subjects.
    enum AddressState: Equatable, Sendable {
        /// A read found billing evidence: its clusters are read as intermediary mail always was.
        case transactional
        /// The probe was read and found nothing: the address's mail is settled unread.
        case nothingFound
        /// Read these first.
        case probe([String])
    }

    /// Billing-worded subject clusters of an address that get one read each before the address
    /// is given up, newest clusters first.
    static let wordedClustersChecked = 8

    /// The address an intermediary's mail is sampled by, or nil for a direct sender.
    static func intermediaryAddress(_ sender: String) -> String? {
        isIntermediary(sender) ? senderKey(sender) : nil
    }

    /// `headers`: all mail of one address that can still be read (failed reads left out).
    /// Recomputed from the reads alone, so it never sticks: a read with billing evidence turns
    /// the address transactional whenever it was made, and a resumed scan decides the same.
    ///
    /// The probe, in order:
    /// 1. A sample of the billing-worded mail (all of it when no subject is billing-worded).
    /// 2. The newest message of each of the newest `wordedClustersChecked` billing-worded
    ///    subject clusters that has no read yet.
    static func addressState(_ headers: [Header], read: [String: [MailEvidence]]) -> AddressState {
        if headers.contains(where: { read[$0.id].map(hasBillingEvidence) == true }) { return .transactional }
        let newestFirst = headers.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        let worded = newestFirst.filter { hasBillingWording($0.subject) }
        let pool = worded.isEmpty ? newestFirst : worded
        let sampled = sample(Cluster(key: "", headers: pool)).map(\.id).filter { read[$0] == nil }
        if !sampled.isEmpty { return .probe(sampled) }
        let wordedClusters = clusters(worded).sorted { lhs, rhs in
            let left = lhs.headers[0].date, right = rhs.headers[0].date
            return left != right ? left > right : lhs.key < rhs.key
        }
        let unprobed = wordedClusters.prefix(wordedClustersChecked).filter { cluster in
            !cluster.headers.contains { read[$0.id] != nil }
        }
        let newest = unprobed.map(\.headers[0].id)
        return newest.isEmpty ? .nothingFound : .probe(newest)
    }

    /// Full reads the probe of an address takes when it finds nothing.
    static func probeReads(_ headers: [Header]) -> Int {
        var read = [String: [MailEvidence]]()
        while case .probe(let ids) = addressState(headers, read: read) {
            for id in ids { read[id] = [] }
        }
        return read.count
    }

    /// Evidence of anything but marketing.
    static func hasBillingEvidence(_ evidence: [MailEvidence]) -> Bool {
        evidence.contains { $0.kind != .other }
    }

    /// Full reads the sampling plan expects: each cluster's sample, except that an intermediary
    /// address is planned at its probe until it proves transactional.
    static func plannedReads(_ clusters: [Cluster]) -> Int {
        var addresses: [String: [Header]] = [:]
        var reads = 0
        for cluster in clusters {
            if let first = cluster.headers.first, let address = intermediaryAddress(first.sender) {
                addresses[address, default: []] += cluster.headers
            } else {
                reads += sample(cluster).count
            }
        }
        return reads + addresses.values.reduce(0) { $0 + probeReads($1) }
    }

    private static func verdict(_ results: [[MailEvidence]]) -> Verdict {
        if results.allSatisfy(\.isEmpty) { return .noBilling }
        guard results.allSatisfy({ !$0.isEmpty }) else { return .mixed }
        // A receipt may also carry a marketing note. `other` counts only when it is all there is.
        let kindSets = results.map { items in
            let kinds = Set(items.map(\.kind))
            return kinds == [.other] ? kinds : kinds.subtracting([.other])
        }
        guard let kinds = kindSets.first, kindSets.allSatisfy({ $0 == kinds }) else { return .mixed }
        // No billing meaning, whoever sent it.
        if kinds == [.other] { return .noBilling }
        let all = results.flatMap { $0 }
        let reference = all[0]
        // An unnamed merchant behind an intermediary may be a different one in every message:
        // never infer across such evidence. Billing kinds are read message by message (capped);
        // a unanimous stated-only kind settles like any other.
        if all.contains(where: { MerchantResolver.isUnknown($0.merchant) }) {
            return kinds.isSubset(of: inferableKinds) ? .mixed : .statedOnly
        }
        guard all.allSatisfy({ MerchantResolver.isSame($0.merchant, reference.merchant) && $0.channel == reference.channel })
        else { return .mixed }
        guard kinds.isSubset(of: inferableKinds) else { return .statedOnly }
        let kind: MailEvidence.Kind = kinds.contains(.charge) ? .charge : .upcomingCharge
        let products = Set(all.filter { $0.kind == kind }.map { $0.product ?? "" })
        let product = products.count == 1 ? products.first.flatMap { $0.isEmpty ? nil : $0 } : nil
        return .series(Series(merchant: reference.merchant, channel: reference.channel, kind: kind, product: product))
    }

    private static func infer(_ series: Series, for headers: [Header]) -> [MailEvidence] {
        inferred(for: headers, merchant: series.merchant, channel: series.channel, kind: series.kind, product: series.product)
    }

    /// Placeholder evidence for unread messages of a series: kind and merchant, never an amount.
    /// `product` only when what was read agrees on one; nil when nothing read speaks for these messages.
    static func inferred(for headers: [Header], merchant: MerchantIdentity, channel: MailEvidence.Channel,
                         kind: MailEvidence.Kind, product: String?) -> [MailEvidence] {
        headers.map { header in
            MailEvidence(messageID: header.id, date: header.date, channel: channel, merchant: merchant,
                         product: product, kind: kind, certainty: .inferred,
                         subject: header.subject, sender: header.sender)
        }
    }

    // MARK: Order

    /// How likely a cluster is to be a subscription, judged from its headers alone. Clusters
    /// are read in this order, so the likely subscriptions are settled and shown first and a
    /// scan stopped in the tail has lost only the least likely mail.
    enum Priority: Int, Sendable, Comparable, CaseIterable {
        /// Dated at a regular four-weekly, monthly, quarterly or yearly spacing.
        case regular
        /// A subject with receipt, renewal, subscription, invoice or lifecycle wording.
        case billingWording
        case other
        /// A single message from a direct sender that wrote nothing else: mostly one-off receipts.
        case oneOff

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Four-weekly and monthly, quarterly and yearly cycle lengths in days, with the spread a
    /// real billing date shows around them. Weekly is left out: it is the newsletter rhythm.
    private static let cadences: [ClosedRange<Double>] = [26...35, 85...97, 350...380]

    static func priority(of cluster: Cluster, sendersInMailbox: [String: Int]) -> Priority {
        let dates = cluster.headers.map(\.date).sorted()
        let gaps = zip(dates, dates.dropFirst()).map { $1.timeIntervalSince($0) / 86_400 }
        if let band = cadences.max(by: { lhs, rhs in gaps.filter(lhs.contains).count < gaps.filter(rhs.contains).count }) {
            let regular = gaps.filter(band.contains).count
            // Two messages a cycle apart (a yearly plan renewed once), or two thirds of the gaps of a longer series.
            if regular >= 1 && (gaps.count == 1 || (regular >= 2 && regular * 3 >= gaps.count * 2)) { return .regular }
        }
        if cluster.headers.count == 1, let header = cluster.headers.first, !isIntermediary(header.sender),
           sendersInMailbox[senderKey(header.sender), default: 0] <= 1 {
            return .oneOff
        }
        if cluster.headers.contains(where: { hasBillingWording($0.subject) }) { return .billingWording }
        return .other
    }

    /// Clusters by `priority`, newest series first within a priority, then by key.
    static func ordered(_ clusters: [Cluster]) -> [(cluster: Cluster, priority: Priority)] {
        var senders: [String: Int] = [:]
        for cluster in clusters {
            for header in cluster.headers { senders[senderKey(header.sender), default: 0] += 1 }
        }
        return clusters.map { ($0, priority(of: $0, sendersInMailbox: senders)) }.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            let left = lhs.cluster.headers.first?.date ?? .distantPast, right = rhs.cluster.headers.first?.date ?? .distantPast
            return left != right ? left > right : lhs.cluster.key < rhs.cluster.key
        }
    }

    /// Receipt, renewal, subscription, invoice or lifecycle wording in a subject, in the
    /// languages the searches cover.
    static func hasBillingWording(_ subject: String) -> Bool {
        MailHeader.isBillingSubject(subject) || !pattern(of: subject).classes.isEmpty ||
            subject.regexRange(extraBillingTerms) != nil
    }

    private static let extraBillingTerms = #"(?i)\b(quittung|beleg|abbuchung|verlänger|mitgliedschaft|recibo|factura|pago|cobro|suscrip|renova|membresía|betaling|factuur|verlenging|fatura|assinatura|cobrança|mensalidade)\w*"#

    // MARK: Cost

    struct Cost: Sendable, Equatable {
        var listRequests = 0
        var headerReads = 0
        /// Full reads of every sample.
        var fullReads = 0
        /// Full reads if every sample disagrees and the second round reads up to its cap.
        var worstCaseFullReads = 0

        var units: Int { units(fullReads: fullReads) }
        var worstCaseUnits: Int { units(fullReads: worstCaseFullReads) }
        /// Every header read in full, as the scan did before triage.
        var untriagedUnits: Int { listRequests * MailReadCost.list + headerReads * MailReadCost.fullRead }
        /// Time the request pacer needs for `units`. Analysis and attachments come on top.
        var minutes: Double { Double(units * MailReadCost.millisecondsPerUnit) / 60_000 }

        private func units(fullReads: Int) -> Int {
            listRequests * MailReadCost.list + headerReads * MailReadCost.headerRead + fullReads * MailReadCost.fullRead
        }
    }

    /// Quota for reading every header of `clusters` and then their samples. Attachment
    /// downloads (20 units each) are not included.
    static func cost(_ clusters: [Cluster], listRequests: Int = 0) -> Cost {
        var cost = Cost(listRequests: listRequests)
        for cluster in clusters {
            let sampled = sample(cluster).count
            cost.headerReads += cluster.headers.count
            cost.fullReads += sampled
            cost.worstCaseFullReads += min(cluster.headers.count, sampled + readMoreCap)
        }
        return cost
    }
}
