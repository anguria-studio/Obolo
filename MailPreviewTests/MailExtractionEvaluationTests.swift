import Foundation
import FoundationModels
import OboloCore
import Testing
@testable import OboloImport

// The full evaluation takes several minutes and runs only on request:
//
//   TEST_RUNNER_OBOLO_MODEL_EVAL=1 xcodebuild -project OboloMailPreview.xcodeproj -scheme "Obolo Mail Preview" \
//     -derivedDataPath build/dd -destination 'platform=macOS' test CODE_SIGNING_ALLOWED=NO \
//     -only-testing:MailPreviewTests/MailExtractionEvaluationTests
//
// xcodebuild passes TEST_RUNNER_-prefixed variables to the test process without the prefix. Reports are
// printed as "EVAL" lines and written to $TMPDIR/obolo-extraction-eval-<set>.txt. The smoke test below runs
// on every test run where the on-device model is available.

private let modelEvaluationRequested = ProcessInfo.processInfo.environment["OBOLO_MODEL_EVAL"] == "1"

/// Runs the synthetic fixtures through the on-device model and verification and prints
/// per-field accuracy. Skips when the model is unavailable in this process.
@Suite(.serialized)
struct MailExtractionEvaluationTests {
    private struct Score {
        var hits = 0
        var total = 0
        mutating func add(_ ok: Bool) { total += 1; if ok { hits += 1 } }
        var text: String { total == 0 ? "–" : String(format: "%3.0f%% (%d/%d)", Double(hits) / Double(total) * 100, hits, total) }
        var ratio: Double { total == 0 ? 1 : Double(hits) / Double(total) }
    }

    private static func matches(_ evidence: MailEvidence, _ names: [String]) -> Bool {
        let produced = MailExtraction.compact(evidence.merchant.name)
        return names.contains { name in
            let wanted = MailExtraction.compact(name)
            return produced == wanted || (produced.count >= 3 && (produced.contains(wanted) || wanted.contains(produced)))
        }
    }

    /// Three mails through the model on every run where it is available: the call works and its answer survives verification.
    @Test(.timeLimit(.minutes(5)))
    func onDeviceExtractionSmoke() async throws {
        guard #available(macOS 26.0, *) else { return }
        guard case .available = SystemLanguageModel.default.availability else { return }
        let picked = [ExtractionFixtures.english.first { $0.name == "saas-receipt" },
                      ExtractionFixtures.italian.first { $0.name == "telecom-due" },
                      ExtractionFixtures.german.first { $0.name == "cancellation" }].compactMap { $0 }
        #expect(picked.count == 3)
        var right = 0
        for fixture in picked {
            let message = BillingMessage(subject: fixture.subject, sender: fixture.sender, body: fixture.body, source: "")
            let document = MailExtraction.Document(message, date: ExtractionFixture.messageDate, messageID: fixture.name)
            let found = MailExtraction.evidence(for: document, proposed: try await MailExtraction.modelEvents(for: document))
            #expect(!found.isEmpty, "\(fixture.name)")
            if let first = found.first, first.kind == fixture.expected[0].kind, Self.matches(first, fixture.expected[0].merchants) { right += 1 }
        }
        #expect(right >= 2)
    }

    @Test(.enabled(if: modelEvaluationRequested, "set TEST_RUNNER_OBOLO_MODEL_EVAL=1 to run the model evaluation"),
          .timeLimit(.minutes(30)), arguments: ["tuning", "held-out", "held-out-2", "held-out-3", "held-out-4", "held-out-5", "held-out-6", "held-out-7", "held-out-8", "held-out-9", "long"])
    func onDeviceExtractionEvaluation(set: String) async throws {
        // OBOLO_EVAL_SETS="long,tuning" limits a run to some sets.
        if let only = ProcessInfo.processInfo.environment["OBOLO_EVAL_SETS"], !only.split(separator: ",").contains(Substring(set)) { return }
        let fixtures = ExtractionFixtures.set(named: set)
        guard #available(macOS 26.0, *) else { return }
        let availability = SystemLanguageModel.default.availability
        guard case .available = availability else {
            print("EVAL skipped: on-device model unavailable in this process (\(availability))")
            return
        }
        var merchant = Score(), kind = Score(), amount = Score(), currency = Score(), cycle = Score(), spurious = Score(), intro = Score(), next = Score()
        var byLanguage = [String: (merchant: Score, kind: Score, amount: Score)]()
        var confusion = [String: Int]()
        var seconds = [Double]()
        var refusals = 0
        var lines = [String]()
        // The same fixtures as a scan routes them: the gate's answer where it skips the model.
        var gated = (merchant: Score(), kind: Score(), amount: Score(), cycle: Score())
        var skipped = 0
        var characters = [Int]()
        var routedSeconds = [Double]()
        MailExtraction.resetStats()
        for fixture in fixtures {
            let message = BillingMessage(subject: fixture.subject, sender: fixture.sender, body: fixture.body, source: "")
            let document = MailExtraction.Document(message, date: ExtractionFixture.messageDate, messageID: fixture.name)
            let clock = SuspendingClock()
            let start = clock.now
            let proposed = try await MailExtraction.modelEvents(for: document)
            let found = MailExtraction.evidence(for: document, proposed: proposed)
            let elapsed = clock.now - start
            seconds.append(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
            if proposed == nil { refusals += 1 }
            characters.append(MailExtraction.prompt(for: document, budget: 3200).count)
            var routed = found
            var usedModel = true
            switch MailExtraction.gate(document) {
            case .model: break
            case .other(let evidence), .receipt(let evidence): routed = evidence; skipped += 1; usedModel = false
            }
            routedSeconds.append(usedModel ? seconds.last ?? 0 : 0)
            for expected in fixture.expected {
                let accepted = [expected.kind] + expected.alsoKinds
                let named = routed.filter { Self.matches($0, expected.merchants) }
                let pick = named.first { accepted.contains($0.kind) } ?? named.first ?? (fixture.expected.count == 1 ? routed.first : nil)
                if expected.kind == .other {
                    gated.kind.add(routed.allSatisfy { accepted.contains($0.kind) })
                    continue
                }
                gated.kind.add(pick.map { accepted.contains($0.kind) } == true)
                gated.merchant.add(pick.map { Self.matches($0, expected.merchants) } == true)
                if let wanted = expected.amount { gated.amount.add(pick?.amount == wanted) }
                if expected.scoresCycle { gated.cycle.add(pick?.statedCycle == expected.cycle) }
            }
            var stats = byLanguage[fixture.language] ?? (Score(), Score(), Score())
            for expected in fixture.expected {
                let named = found.filter { Self.matches($0, expected.merchants) }
                let accepted = [expected.kind] + expected.alsoKinds
                let pick = named.first { accepted.contains($0.kind) } ?? named.first ??
                    (fixture.expected.count == 1 ? found.first : nil)
                let noise = expected.kind == .other
                let kindOK = noise ? found.allSatisfy { accepted.contains($0.kind) } : pick.map { accepted.contains($0.kind) } == true
                kind.add(kindOK)
                stats.kind.add(kindOK)
                let produced = noise ? (found.first { $0.kind != .other }?.kind.rawValue ?? "other") : (pick?.kind.rawValue ?? "nothing")
                confusion["\(expected.kind.rawValue) → \(produced)", default: 0] += 1
                var notes = [String]()
                if !kindOK { notes.append("kind \(produced)") }
                if !noise {
                    let merchantOK = pick.map { Self.matches($0, expected.merchants) } == true
                    merchant.add(merchantOK)
                    stats.merchant.add(merchantOK)
                    if !merchantOK { notes.append("merchant \(pick?.merchant.name ?? "nothing")") }
                    if expected.scoresCycle {
                        let cycleOK = pick?.statedCycle == expected.cycle
                        cycle.add(cycleOK)
                        if !cycleOK { notes.append("cycle \(pick?.statedCycle.map { "\($0)" } ?? "nil")") }
                    }
                    if let wanted = expected.nextCharge {
                        let format = Date.ISO8601FormatStyle().year().month().day()
                        let produced = pick?.nextChargeDate.map { $0.formatted(format) }
                        next.add(produced == wanted)
                        if produced != wanted { notes.append("next \(produced ?? "nil")") }
                    }
                    if let wanted = expected.introductory {
                        let introOK = pick?.isIntroductoryAmount == wanted
                        intro.add(introOK)
                        if !introOK { notes.append("introductory \(pick?.isIntroductoryAmount == true)") }
                    }
                    if let wanted = expected.amount {
                        let amountOK = pick?.amount == wanted
                        amount.add(amountOK)
                        stats.amount.add(amountOK)
                        currency.add(pick?.currency == expected.currency)
                        if !amountOK || pick?.currency != expected.currency {
                            notes.append("amount \(pick?.amount.map { "\($0)" } ?? "nil") \(pick?.currency ?? "")")
                        }
                    } else {
                        spurious.add(pick?.amount == nil)
                        if pick?.amount != nil { notes.append("unexpected amount \(pick!.amount!)") }
                    }
                }
                if !notes.isEmpty {
                    let raw = proposed.map { $0.map { "\($0.merchant)|\($0.product ?? "-")|\($0.kind)|\($0.amount ?? "-")|\($0.cycle.map { "\($0)" } ?? "-")" }.joined(separator: "; ") } ?? "no model answer"
                    lines.append("EVAL miss \(fixture.language)/\(fixture.name): \(notes.joined(separator: ", ")) · model: \(raw)")
                }
            }
            byLanguage[fixture.language] = stats
        }
        let sorted = seconds.sorted()
        lines = lines.map { $0.replacingOccurrences(of: "EVAL ", with: "EVAL [\(set)] ") }
        lines.append("EVAL [\(set)] fixtures \(fixtures.count), events \(kind.total), no usable model answer \(refusals)")
        lines.append("EVAL [\(set)] merchant \(merchant.text) · kind \(kind.text) · amount \(amount.text) · currency \(currency.text) · cycle \(cycle.text) · no invented amount \(spurious.text) · introductory \(intro.text) · next charge \(next.text)")
        for language in ["en", "it", "fr", "de", "es", "nl", "pt"] {
            guard let stats = byLanguage[language] else { continue }
            lines.append("EVAL [\(set)] \(language): merchant \(stats.merchant.text) · kind \(stats.kind.text) · amount \(stats.amount.text)")
        }
        lines.append(String(format: "EVAL [\(set)] seconds per message: median %.2f, p90 %.2f, max %.2f", sorted[sorted.count / 2],
                            sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))], sorted.last ?? 0))
        let routedSorted = routedSeconds.sorted()
        lines.append(String(format: "EVAL [\(set)] seconds per message as routed (gate, then the model): median %.2f, p90 %.2f, total %.1f of %.1f",
                            routedSorted[routedSorted.count / 2], routedSorted[min(routedSorted.count - 1, Int(Double(routedSorted.count) * 0.9))],
                            routedSeconds.reduce(0, +), seconds.reduce(0, +)))
        let stats = MailExtraction.stats
        let calls = max(1, stats.modelCalls)
        lines.append("EVAL [\(set)] per call: prompt \(characters.reduce(0, +) / max(1, characters.count)) characters, " +
                     "\(stats.inputTokens / calls) input tokens (\(stats.cachedInputTokens / calls) cached), \(stats.outputTokens / calls) output tokens, " +
                     String(format: "%.2f s", stats.modelSeconds / Double(calls)))
        lines.append("EVAL [\(set)] with the gate: \(skipped)/\(fixtures.count) without the model · merchant \(gated.merchant.text) · " +
                     "kind \(gated.kind.text) · amount \(gated.amount.text) · cycle \(gated.cycle.text)")
        lines.append("EVAL [\(set)] kind confusion (expected → produced): " +
                     confusion.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
        let report = lines.joined(separator: "\n")
        print(report)
        try? report.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("obolo-extraction-eval-\(set).txt"),
                          atomically: true, encoding: .utf8)
        // A floor against regressions, below the target the prompt was tuned to.
        if set == "tuning" { #expect(merchant.ratio >= 0.8 && kind.ratio >= 0.8 && amount.ratio >= 0.85) }
    }

    /// Where the time of a call goes: each long mail at a short and a full slice, same schema and instructions.
    /// Run with OBOLO_EVAL_SETS=probe.
    @Test(.enabled(if: modelEvaluationRequested && ProcessInfo.processInfo.environment["OBOLO_EVAL_SETS"] == "probe"),
          .timeLimit(.minutes(20)))
    func modelCallCostProbe() async throws {
        guard #available(macOS 26.0, *) else { return }
        guard case .available = SystemLanguageModel.default.availability else { return }
        for fixture in ExtractionFixtures.long + ExtractionFixtures.heldOut.prefix(6) {
            let message = BillingMessage(subject: fixture.subject, sender: fixture.sender, body: fixture.body, source: "")
            let document = MailExtraction.Document(message, date: ExtractionFixture.messageDate, messageID: fixture.name)
            for budget in [700, 3200] {
                MailExtraction.resetStats()
                _ = try await MailExtraction.modelEvents(for: document, budgets: [budget])
                let stats = MailExtraction.stats
                print(String(format: "PROBE %@ budget %d: input %d output %d seconds %.2f", fixture.name, budget,
                             stats.inputTokens, stats.outputTokens, stats.modelSeconds))
            }
        }
    }
}
