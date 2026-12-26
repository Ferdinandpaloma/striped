import Foundation
import SwingCore
import Testing
@testable import SwingSensors
@testable import WatchLogic

/// Both halves of the watch link in virtual time, joined by a link that drops messages and disconnects.
///
/// The decisions are the app's own (`SessionMachine`, `CommandQueue`, `OutboxLedger`, `WatchSessionCoordinator`,
/// `WatchStreamProcessor`). Only the thin glue around them, which needs WatchConnectivity, is rebuilt here.
private struct World {
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    }
    enum Action { case toPhone(LinkMessage), toWatch(LinkMessage), batch(MotionBatch), reply(OutboxLedger.Key, Bool?), failed(LinkMessage), didStart(UUID), didStop(UUID), bundle(WatchSessionConfig, [MotionBatch]) }

    var random: Random
    var now: TimeInterval = 100
    var isReachable = true
    var loss = 0.0
    var pending: [(due: TimeInterval, order: Int, action: Action)] = []
    var order = 0
    var lastToPhone = 0.0, lastToWatch = 0.0

    // Watch
    var machine = SessionMachine()
    var commands = CommandQueue()
    var ledger = OutboxLedger()
    var stored: [OutboxLedger.Key: MotionBatch] = [:]
    var retryAt: TimeInterval?
    var nextBatch = 0.0, nextHeartbeat = 0.0
    var sequences: [UUID: Int] = [:]
    var configs: [UUID: WatchSessionConfig] = [:]
    var recorded: [UUID: Set<Int>] = [:]
    static let watchClock = 5_000.0

    // iPhone
    var phone = WatchSessionCoordinator()
    var processors: [UUID: WatchStreamProcessor] = [:]
    var received: [UUID: [Int]] = [:]
    var log: [String] = []

    init(seed: UInt64) { random = Random(state: seed) }

    var date: Date { Date(timeIntervalSinceReferenceDate: now) }

    mutating func schedule(_ action: Action, after delay: TimeInterval) {
        order += 1
        pending.append((now + delay, order, action))
    }

    // MARK: Link. Messages stay in order in each direction, as WatchConnectivity keeps them.

    mutating func delay(_ last: inout TimeInterval) -> TimeInterval {
        last = max(last, now + Double.random(in: 0.01...0.3, using: &random))
        return last - now
    }
    mutating func watchSends(_ message: LinkMessage) {
        guard isReachable else { return keepForLater(message) }
        if random.chance(loss) { return schedule(.failed(message), after: 1) }
        var last = lastToPhone
        schedule(.toPhone(message), after: delay(&last))
        lastToPhone = last
    }
    mutating func phoneSends(_ messages: [LinkMessage]) {
        for message in messages where isReachable && !random.chance(loss) {
            var last = lastToWatch
            schedule(.toWatch(message), after: delay(&last))
            lastToWatch = last
        }
    }
    mutating func keepForLater(_ message: LinkMessage) {
        commands.add(message)
        if retryAt == nil, !commands.commands.isEmpty { retryAt = now + 3 }
    }
    mutating func setReachable(_ value: Bool) {
        guard value != isReachable else { return }
        isReachable = value
        log.append(String(format: "%.1f reachable %@", now, "\(value)"))
        guard value else { return }
        for command in commands.drain() { watchSends(command) }
        sendStatus()
        ledger.connectionRestored()
        phoneSends(phone.reconcile(now: now, force: true))
    }

    // MARK: Watch

    mutating func sendStatus() {
        watchSends(.status(WatchStatus(phase: machine.linkPhase, sessionID: machine.linkSessionID, club: machine.config?.club)))
    }
    mutating func watch(_ event: SessionMachine.Event) {
        for effect in machine.handle(event) {
            switch effect {
            case .begin(let config):
                configs[config.sessionID] = config
                schedule(.didStart(config.sessionID), after: Double.random(in: 0.1...3, using: &random))
            case .finish:
                let id = machine.config!.sessionID
                schedule(.didStop(id), after: Double.random(in: 0.3...5, using: &random))
            case .send(let message): watchSends(message)
            case .sendStatus: sendStatus()
            case .pauseRecording, .resumeRecording, .changeClub: break
            }
        }
    }
    mutating func record() {
        guard machine.phase == .recording, let id = machine.config?.sessionID else { return }
        let sequence = sequences[id, default: 0]
        sequences[id] = sequence + 1
        let start = now + Self.watchClock
        let batch = MotionBatch(sessionID: id, source: .watch, sequence: sequence, samples: (0..<10).map {
            MotionSample(timestamp: start - 0.5 + Double($0) * 0.05, attitude: .identity, rotationRate: .zero, userAcceleration: .zero, gravity: Vector3(0, 0, -1))
        }, wallClockOffset: nil)
        recorded[id, default: []].insert(sequence)
        let key = OutboxLedger.Key(sessionID: id, sequence: sequence)
        stored[key] = batch
        ledger.add(key, at: date)
    }
    mutating func pump() {
        if isReachable {
            for key in ledger.nextToSend(at: date) {
                if random.chance(loss) { schedule(.reply(key, nil), after: 1); continue }
                var last = lastToPhone
                schedule(.batch(stored[key]!), after: delay(&last))
                lastToPhone = last
            }
        }
        if ledger.shouldBundle(at: date) { for id in Set(stored.keys.map(\.sessionID)) { bundle(id) } }
    }
    /// File transfers survive disconnections and always arrive in the end.
    mutating func bundle(_ id: UUID) {
        let batches = ledger.take(session: id).sorted().compactMap { stored.removeValue(forKey: $0) }
        guard !batches.isEmpty, let config = configs[id] else { return }
        schedule(.bundle(config, batches), after: Double.random(in: 1...20, using: &random))
    }

    // MARK: iPhone

    mutating func phoneStart(_ config: WatchSessionConfig) {
        if processors[config.sessionID] == nil {
            processors[config.sessionID] = WatchStreamProcessor(link: WatchLinkRecord(config: config, phoneWallOffset: 0))
        }
        phoneSends(phone.start(config, now: now))
    }
    mutating func phoneReceives(_ message: LinkMessage) {
        switch phone.receive(message) {
        case .start(let config): phoneStart(config)
        case .pause: phoneSends(phone.setPhase(.paused, now: now))
        case .resume: phoneSends(phone.setPhase(.recording, now: now))
        case .stop: phoneSends(phone.stop(now: now))
        case nil: break
        }
    }
    mutating func collect(_ output: WatchStreamProcessor.Output) {
        for batch in output.live + output.late { received[batch.sessionID, default: []].append(batch.sequence) }
    }
    mutating func phoneReceives(_ batch: MotionBatch) -> Bool {
        let id = batch.sessionID
        guard processors[id] != nil else { return false }
        phone.receivedBatch(sessionID: id)
        var clock = ClockSynchronizer()
        clock.addRoundTrip(sent: now - 0.02, received: now, deviceTime: now - 0.01 + Self.watchClock)
        collect(processors[id]!.updateClock(clock, now: now))
        collect(processors[id]!.receive(batch, now: now))
        return true
    }

    // MARK: Time

    mutating func run(for duration: TimeInterval) {
        let end = now + duration
        while now < end {
            now += 0.05
            for item in pending.filter({ $0.due <= now }).sorted(by: { ($0.due, $0.order) < ($1.due, $1.order) }) {
                pending.removeAll { $0.order == item.order }
                perform(item.action)
            }
            if now >= nextBatch { nextBatch = now + 0.5; record(); pump() }
            if let at = retryAt, now >= at {
                retryAt = nil
                if isReachable { for command in commands.drain() { watchSends(command) } }
            }
            if now >= nextHeartbeat {
                nextHeartbeat = now + 10
                if machine.config != nil { sendStatus() }
            }
            if isReachable { phoneSends(phone.reconcile(now: now)) }
            for id in processors.keys { collect(processors[id]!.tick(now: now)) }
        }
    }
    mutating func perform(_ action: Action) {
        switch action {
        case .toPhone(let message): note("→ phone", message); phoneReceives(message)
        case .toWatch(let message):
            note("→ watch", message)
            switch message {
            case .start(let config): watch(.start(config, .remote))
            case .pause(let id): watch(.pause(id, .remote))
            case .resume(let id): watch(.resume(id, .remote))
            case .stop(let id): watch(.stop(id, .remote))
            case .club(let id, let club): watch(.changeClub(id, club))
            default: break
            }
        case .failed(let message): note("lost", message); keepForLater(message)
        case .batch(let batch):
            let key = OutboxLedger.Key(sessionID: batch.sessionID, sequence: batch.sequence)
            let accepted = phoneReceives(batch)
            // The answer can be lost although the batch arrived.
            schedule(.reply(key, random.chance(loss) ? nil : accepted), after: 0.05)
        case .reply(let key, let accepted):
            switch accepted {
            case true?: ledger.acknowledge(key, at: date); stored[key] = nil
            case false?: ledger.refuse(key, at: date)
            case nil: ledger.fail(key, at: date)
            }
            pump()
        case .didStart: watch(.didStart)
        case .didStop(let id): bundle(id); watch(.didStop)
        case .bundle(let config, let batches):
            if processors[config.sessionID] == nil {
                processors[config.sessionID] = WatchStreamProcessor(link: WatchLinkRecord(config: config, phoneWallOffset: 0))
            }
            for batch in processors[config.sessionID]!.importing(batches) { received[batch.sessionID, default: []].append(batch.sequence) }
        }
    }

    mutating func note(_ direction: String, _ message: LinkMessage) {
        func short(_ id: UUID?) -> String { id.map { String($0.uuidString.prefix(4)) } ?? "none" }
        let text = switch message {
        case .start(let c): "start \(short(c.sessionID))"
        case .pause(let id): "pause \(short(id))"
        case .resume(let id): "resume \(short(id))"
        case .stop(let id): "stop \(short(id))"
        case .club(let id, let club): "club \(short(id)) \(club)"
        case .status(let s): "status \(s.phase) \(short(s.sessionID))"
        default: "other"
        }
        log.append(String(format: "%.1f %@ %@", now, direction, text))
    }

    // MARK: Golfer

    mutating func act() {
        let config = WatchSessionConfig(sessionID: UUID(), startDate: date, club: .iron, settings: UserSettings())
        let choice = Int.random(in: 0..<9, using: &random)
        log.append(String(format: "%.1f action %d", now, choice))
        switch choice {
        case 0: if phone.desired == nil { phoneStart(config) }
        case 1: if machine.phase == .idle { watch(.start(config, .local)) }
        case 2: phoneSends(phone.setPhase(.paused, now: now))
        case 3: phoneSends(phone.setPhase(.recording, now: now))
        case 4: phoneSends(phone.stop(now: now))
        case 5: watch(.pause(nil, .local))
        case 6: watch(.resume(nil, .local))
        case 7: watch(.stop(nil, .local))
        default: phoneSends(phone.changeClub(Club.allCases.randomElement(using: &random)!, now: now))
        }
    }

    var disagreement: String? {
        let desired = phone.desired
        if desired?.config.sessionID != machine.config?.sessionID { return "session" }
        if let desired, desired.phase != machine.linkPhase { return "phase" }
        if let desired, desired.config.club != machine.config?.club { return "club" }
        return nil
    }
}

@Suite struct LinkTests {
    /// Both sides press buttons while the link misbehaves. Once it recovers they agree, and all motion arrived once.
    @Test(arguments: [0.0, 0.15, 0.4]) func sidesAgreeAfterTrouble(loss: Double) {
        for seed in 0..<200 {
            var world = World(seed: UInt64(seed) &* 7919 &+ UInt64(loss * 100))
            world.loss = loss
            for _ in 0..<14 {
                world.act()
                if loss > 0, world.random.chance(0.35) { world.setReachable(!world.isReachable) }
                world.run(for: Double.random(in: 0.1...12, using: &world.random))
            }
            world.loss = 0
            world.setReachable(true)
            world.run(for: 90)
            let state = "loss \(loss) seed \(seed): phone \(String(describing: world.phone.desired?.phase)) watch \(world.machine.phase)\n\(world.log.joined(separator: "\n"))"
            #expect(world.disagreement == nil, "\(world.disagreement ?? "") \(state)")
            // Ends everything, so that the last recordings are handed over.
            world.watch(.stop(nil, .local))
            world.phoneSends(world.phone.stop(now: world.now))
            world.run(for: 200)
            for id in world.processors.keys { world.collect(world.processors[id]!.flush(now: world.now)) }
            for (id, sequences) in world.recorded {
                let received = world.received[id] ?? []
                #expect(received.count == Set(received).count, "repeated batches, \(state)")
                #expect(Set(received) == sequences, "\(sequences.count - Set(received).count) batches missing, \(state)")
            }
        }
    }
}
