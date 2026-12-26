import Foundation

/// Repeating timer on a caller-supplied queue. Start and stop from any thread.
final class Ticker: @unchecked Sendable {
    private let lock = NSLock()
    private var timer: (any DispatchSourceTimer)?

    deinit { timer?.cancel() }

    func start(every interval: TimeInterval, on queue: DispatchQueue, _ action: @escaping @Sendable () -> Void) {
        let next = DispatchSource.makeTimerSource(queue: queue)
        next.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        next.setEventHandler(handler: action)
        let old = lock.withLock { let old = timer; timer = next; return old }
        old?.cancel()
        next.resume()
    }

    var isRunning: Bool { lock.withLock { timer != nil } }

    func stop() {
        let old = lock.withLock { let old = timer; timer = nil; return old }
        old?.cancel()
    }
}
