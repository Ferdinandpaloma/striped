import Foundation
import SwingCore

public enum FaceCall: String, Sendable, CaseIterable { case open, square, closed }

/// A guess at the club face from forearm rotation at impact. The watch cannot see the club, so there is a call only when
/// it is at least 80% likely, and never an angle.
public struct FaceEstimate: Sendable, Hashable {
    public enum Doubt: Sendable, Hashable {
        /// The possible error reaches across a boundary between two calls.
        case tooClose
        /// Marked shots do not follow the golfer's forearm rotation.
        case marksDisagree
    }
    /// nil means "Not sure".
    public var call: FaceCall?
    public var doubt: Doubt?
    /// Rests on the golfer's own marked shots.
    public var isCalibrated: Bool
}

/// The golfer's own square, learned from shots whose starting direction they marked. The start mostly follows the face.
public struct FaceCalibration: Sendable, Hashable {
    /// Clubs that share a calibration.
    public enum Family: String, Sendable, CaseIterable {
        case woods, irons
        public init?(_ club: Club) {
            switch club {
            case .driver, .fairwayWood: self = .woods
            case .hybrid, .iron, .wedge: self = .irons
            case .chip, .pitch, .putter: return nil
            }
        }
    }
    public enum State: Sendable, Hashable { case needsMarks, disagrees, ready }

    public static let shotsNeeded = 10, straightNeeded = 4, sideNeeded = 2
    /// Newest marks count, because a grip changes over time.
    static let shotsUsed = 40
    static let certainty = 0.8
    /// Seconds. Spread of the impact time on simulated 100 Hz swings with a strike; not yet checked on a real watch.
    static let timingError = 0.006
    /// Degrees per second, for swings analyzed before their own speed was kept: the tour mean in `swing-targets.md`.
    static let usualForearmSpeed = 1569.0
    /// Assumptions used until there are marks, in degrees: how far from square still counts as square, and how far a
    /// golfer's square may lie from the address position through grip, wrist angle and shaft lean.
    static let assumedZone = 5.0, assumedOffset = 10.0

    public let state: State
    /// Marks that count.
    public let shots: Int
    public let straight: Int
    /// Marks to the side with more of them.
    public let side: Int
    private let baseline: Double, baselineError: Double, openLimit: Double, closedLimit: Double, scatter: Double

    /// Pass swings of one family, in any order.
    public init(_ swings: [SwingRecord], handedness: Handedness) {
        let marked = swings.filter { $0.startLine != nil && !$0.isPracticeSwing && $0.value(.wristRotationAtImpact)?.isFinite == true }
            .sorted { $0.date > $1.date }.prefix(Self.shotsUsed)
        // −1 for a ball that started on the open side, 1 on the closed side. A face to the right is open for a right-hander.
        let points = marked.map { swing -> (side: Double, roll: Double) in
            let right: Double = switch swing.startLine! { case .left: -1; case .straight: 0; case .right: 1 }
            return (-handedness.mirror * right, swing.value(.wristRotationAtImpact)!)
        }
        func rolls(_ side: Double) -> [Double] { points.filter { $0.side == side }.map(\.roll) }
        func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(max(1, x.count)) }
        let square = rolls(0), open = rolls(-1), closed = rolls(1)
        shots = points.count; straight = square.count; side = max(open.count, closed.count)
        guard shots >= Self.shotsNeeded, straight >= Self.straightNeeded, side >= Self.sideNeeded else {
            state = .needsMarks
            (baseline, baselineError, openLimit, closedLimit, scatter) = (0, Self.assumedOffset, -Self.assumedZone, Self.assumedZone, 0)
            return
        }
        // Rotation has to follow the starting direction by clearly more than chance: a line through the marks.
        let x = mean(points.map(\.side)), y = mean(points.map(\.roll))
        let sxx = points.reduce(0) { $0 + pow($1.side - x, 2) }
        let slope = points.reduce(0) { $0 + ($1.side - x) * ($1.roll - y) } / sxx
        let residual = points.reduce(0) { $0 + pow($1.roll - y - slope * ($1.side - x), 2) } / Double(shots - 2)
        let groups = [square, open, closed].filter { !$0.isEmpty }
        let within = groups.reduce(0) { sum, group in sum + group.reduce(0) { $0 + pow($1 - mean(group), 2) } }
        scatter = (within / Double(shots - groups.count)).squareRoot()
        baseline = mean(square)
        baselineError = scatter / Double(square.count).squareRoot()
        // Each limit lies halfway from straight to that side. A side with too few marks, or on the wrong side, copies the other.
        func half(_ rolls: [Double], _ direction: Double) -> Double? {
            guard rolls.count >= Self.sideNeeded else { return nil }
            let half = direction * (mean(rolls) - mean(square)) / 2
            return half > 0 ? half : nil
        }
        let toOpen = half(open, -1), toClosed = half(closed, 1)
        guard slope > 2 * (residual / sxx).squareRoot(), let either = toOpen ?? toClosed else {
            state = .disagrees
            (openLimit, closedLimit) = (0, 0)
            return
        }
        state = .ready
        openLimit = baseline - (toOpen ?? either)
        closedLimit = baseline + (toClosed ?? either)
    }

    /// The face of one swing, or of the average of several. nil when none of them has a forearm rotation at impact.
    public func estimate(_ swings: [SwingRecord]) -> FaceEstimate? {
        let rolls = swings.compactMap { $0.value(.wristRotationAtImpact) }.filter(\.isFinite)
        guard !rolls.isEmpty else { return nil }
        guard state != .disagrees else { return FaceEstimate(doubt: .marksDisagree, isCalibrated: false) }
        let count = Double(rolls.count), roll = rolls.reduce(0, +) / count
        let speeds = swings.compactMap { $0.value(.forearmSpeedAtImpact) }.filter(\.isFinite)
        let speed = speeds.isEmpty ? Self.usualForearmSpeed : speeds.reduce(0, +) / Double(speeds.count)
        let error = (pow(max(scatter, speed * Self.timingError), 2) / count + baselineError * baselineError).squareRoot()
        /// Chance that the true rotation is below a limit.
        func below(_ limit: Double) -> Double { 0.5 * erfc((roll - limit) / (error * 2.0.squareRoot())) }
        let open = below(openLimit), closed = 1 - below(closedLimit)
        let call: FaceCall? = open >= Self.certainty ? .open : closed >= Self.certainty ? .closed
            : 1 - open - closed >= Self.certainty ? .square : nil
        return FaceEstimate(call: call, doubt: call == nil ? .tooClose : nil, isCalibrated: state == .ready)
    }
}
