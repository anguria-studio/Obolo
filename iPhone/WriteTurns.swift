import Observation

/// The library's writes, one at a time, in the order they were asked for: each waits for the
/// one before it to end, so that the file is only ever read and written by one of them. A
/// write that comes while another runs waits its turn; none is dropped.
@MainActor
@Observable
final class WriteTurns {
    /// What a write is, for the one rule that tells them apart: a form's Save is refused
    /// while another write the user asked for runs, and waits for rates and sync.
    enum Kind: Equatable {
        /// A change the user or the app asked for, a read of the library, a restore.
        case write
        /// Downloaded rates folded in.
        case rates
        /// What came from iCloud, merged in.
        case merge
    }

    /// The write that has the library, or has just been handed it; `nil` while none has.
    private(set) var running: Kind?
    @ObservationIgnored private var waiting: [(kind: Kind, turn: CheckedContinuation<Void, Never>)] = []

    var isBusy: Bool { running != nil }

    /// Runs `work` once every write asked for before it has ended.
    func run<T>(_ kind: Kind, _ work: () async throws -> T) async rethrows -> T {
        if running == nil {
            running = kind
        } else {
            // Handed the library by the write before it, in `next()`.
            await withCheckedContinuation { waiting.append((kind, $0)) }
        }
        defer { next() }
        return try await work()
    }

    /// The next write in line has the library at once: nothing can come between.
    private func next() {
        guard !waiting.isEmpty else {
            running = nil
            return
        }
        let next = waiting.removeFirst()
        running = next.kind
        next.turn.resume()
    }
}
