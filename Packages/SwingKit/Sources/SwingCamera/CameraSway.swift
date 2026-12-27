import Foundation
import SwingCore

/// Sideways movement of the hips in one filmed swing. Inches from address, positive toward the target.
/// An estimate: hip joints come from a pose model and the scale from the golfer's height.
public struct CameraSway: Sendable, Hashable, Identifiable {
    public static let pointCount = 32
    public var id = UUID()
    public var top: Double
    /// nil when impact could not be timed.
    public var impact: Double?
    /// Seconds from takeaway to the top, and from there to impact.
    public var backswing: Double
    public var downswing: Double?
    /// `pointCount` values at even time steps from takeaway to impact, or to the top without one.
    public var curve: [Double]

    public init(top: Double, impact: Double?, backswing: Double, downswing: Double?, curve: [Double]) {
        self.top = top; self.impact = impact; self.backswing = backswing; self.downswing = downswing; self.curve = curve
    }

    /// Inches some seconds after takeaway. Holds its last value.
    public func inches(at time: Double) -> Double {
        guard curve.count > 1 else { return curve.first ?? 0 }
        let place = min(1, max(0, time / max(0.1, backswing + (downswing ?? 0)))) * Double(curve.count - 1)
        let i = min(Int(place), curve.count - 2)
        return curve[i] + (curve[i + 1] - curve[i]) * (place - Double(i))
    }
}

/// Why a take gave no sway. The message tells the golfer what to do differently.
public enum SwayProblem: Error, Sendable, Hashable, CaseIterable {
    case notVisible, tooFewFrames, notFacing, noTallStance, noSwing

    public var message: String {
        switch self {
        case .notVisible: "Your hips or feet were out of view. Move the phone back until it sees you from head to feet."
        case .tooFewFrames: "The camera ran too slowly to follow the swing. Try again in better light, or let the iPhone cool down."
        case .notFacing: "The camera has to face your chest. Place it straight in front of the ball, at hip height."
        case .noTallStance: "Stand up straight on your spot until you hear “Swing when ready”. That sets the scale in inches."
        case .noSwing: "No full swing was found. Take your address, hold still for a moment, then swing."
        }
    }
}
