import Foundation
import os
import SwingCore
import WatchConnectivity

enum LinkEvent: Sendable {
    case activated
    case reachability(Bool)
    case message(LinkMessage)
    /// Latest config from the application context; carries preferences and never starts a session.
    case context(WatchSessionConfig)
    case transferFinished(fileName: String, succeeded: Bool)
}

/// WatchConnectivity endpoint. Holds no session state; everything is forwarded as `LinkEvent`.
final class PhoneLink: NSObject, BatchTransport {
    let events: AsyncStream<LinkEvent>
    private let continuation: AsyncStream<LinkEvent>.Continuation
    private let clock: OSAllocatedUnfairLock<MonotonicClock>

    init(clock: MonotonicClock) {
        (events, continuation) = AsyncStream<LinkEvent>.makeStream()
        self.clock = OSAllocatedUnfairLock(initialState: clock)
    }

    /// Clock pongs must use the clock of the motion timestamps.
    func setClock(_ value: MonotonicClock) { clock.withLock { $0 = value } }
    /// Now, on the clock of the motion samples.
    var motionTime: TimeInterval { clock.withLock { $0 }.now() }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    var isReachable: Bool {
        let session = WCSession.default
        return session.activationState == .activated && session.isReachable
    }

    /// `onFailure` runs when the message did not reach the iPhone.
    func send(_ message: LinkMessage, onFailure: (@Sendable () -> Void)? = nil) {
        guard isReachable, let data = try? LinkEnvelope.message(message).encode() else {
            onFailure?()
            return
        }
        WCSession.default.sendMessageData(data, replyHandler: nil) { @Sendable _ in onFailure?() }
    }

    // MARK: BatchTransport

    func send(_ data: Data, completion: @escaping @Sendable (Data?) -> Void) {
        WCSession.default.sendMessageData(data, replyHandler: { @Sendable in completion($0) },
                                          errorHandler: { @Sendable _ in completion(nil) })
    }

    func transfer(_ file: URL, sessionID: UUID, config: Data) -> Bool {
        let session = WCSession.default
        guard session.activationState == .activated, session.isCompanionAppInstalled else { return false }
        session.transferFile(file, metadata: ["sessionID": sessionID.uuidString, "config": config])
        return true
    }

    func transferringFileNames() -> Set<String> {
        Set(WCSession.default.outstandingFileTransfers.map(\.file.fileURL.lastPathComponent))
    }

    // MARK: Receiving

    private func receive(_ data: Data, at times: (uptime: TimeInterval, continuous: TimeInterval),
                         reply: ((Data) -> Void)?) {
        guard case .message(let message)? = try? LinkEnvelope.decode(data) else {
            reply?(Data([0]))
            return
        }
        if case .clockPing(let id, let phoneTime) = message {
            let watchTime = clock.withLock { $0 } == .uptime ? times.uptime : times.continuous
            let pong = LinkMessage.clockPong(id: id, phoneTime: phoneTime, watchTime: watchTime)
            send(pong)
            reply?((try? LinkEnvelope.message(pong).encode()) ?? Data([0]))
            return
        }
        reply?(Outbox.acknowledgement)
        continuation.yield(.message(message))
    }

    private func receiveContext(_ context: [String: Any]) {
        for case let data as Data in context.values {
            if let config = try? JSONDecoder().decode(WatchSessionConfig.self, from: data) {
                continuation.yield(.context(config))
                return
            }
        }
    }
}

extension PhoneLink: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        receiveContext(session.receivedApplicationContext)
        continuation.yield(.activated)
        continuation.yield(.reachability(session.isReachable))
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        continuation.yield(.reachability(session.isReachable))
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        // Read both clocks before anything else: this instant is what clock sync measures.
        let times = (MonotonicClock.uptime.now(), MonotonicClock.continuous.now())
        receive(messageData, at: times, reply: nil)
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data, replyHandler: @escaping (Data) -> Void) {
        let times = (MonotonicClock.uptime.now(), MonotonicClock.continuous.now())
        receive(messageData, at: times, reply: replyHandler)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receiveContext(applicationContext)
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        continuation.yield(.transferFinished(fileName: fileTransfer.file.fileURL.lastPathComponent, succeeded: error == nil))
    }
}
