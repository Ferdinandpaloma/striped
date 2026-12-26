/// Lets one piece of work through at a time, in the order they arrive. Work that starts while the gate is free
/// begins at once, without giving up the main actor first. Not reentrant.
@MainActor
final class Gate {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ work: @MainActor () async throws -> T) async rethrows -> T {
        if isBusy { await withCheckedContinuation { waiting.append($0) } } else { isBusy = true }
        // Handed over still busy, so nobody can slip in between.
        defer { if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() } }
        return try await work()
    }
}
