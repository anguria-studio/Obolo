import Observation

/// The library's writes, one at a time, in the order they were asked for: each waits for the
/// one before it to end, so that the file is only ever read and written by one of them. A
/// write that comes while another runs waits its turn; none is dropped.
@MainActor
@Observable
final class WriteTurns {
    /// Whether a write has the library, including during a handoff.
    private(set) var isBusy = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Runs `work` once every write asked for before it has ended.
    func run<T>(_ work: () async throws -> T) async rethrows -> T {
        if !isBusy {
            isBusy = true
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
        defer { next() }
        return try await work()
    }

    /// The next write in line has the library at once: nothing can come between.
    private func next() {
        guard !waiting.isEmpty else {
            isBusy = false
            return
        }
        waiting.removeFirst().resume()
    }
}
