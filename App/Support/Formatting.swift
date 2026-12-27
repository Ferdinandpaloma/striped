import Foundation
import SwiftUI
import SwingCore

enum Format {
    static func clock(_ seconds: TimeInterval) -> String {
        let duration = Duration.seconds(max(0, seconds))
        return seconds >= 3600 ? duration.formatted(.time(pattern: .hourMinuteSecond)) : duration.formatted(.time(pattern: .minuteSecond))
    }
    static func ratio(_ value: Double) -> String { String(format: "%.1f : 1", value) }
    static func seconds(_ value: Double) -> String { String(format: "%.2f s", value) }
    static func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }
    static func spokenRatio(_ value: Double) -> String { String(format: "%.1f to 1", value) }
    static func swings(_ count: Int) -> String { count == 1 ? "1 swing" : "\(count) swings" }
}

extension SensorSource {
    var symbol: String {
        switch self {
        case .watch: "applewatch"
        case .headphones: "airpodspro"
        case .phone: "iphone"
        case .externalLeadArm, .externalTrailArm: "sensor.tag.radiowaves.forward"
        }
    }
    /// What the golfer loses without this sensor.
    var purpose: String {
        switch self {
        case .watch: "Swing detection, tempo and wrist motion"
        case .headphones: "Head rotation from AirPods or Beats with motion sensors"
        case .phone: "Hip turn, with your iPhone in a pocket or on your belt"
        case .externalLeadArm: "Lead arm motion"
        case .externalTrailArm: "Trail arm motion"
        }
    }
}

extension SensorSource {
    /// What to do about a sensor that is not ready. nil when it is.
    func nextStep(_ status: DeviceStatus?) -> String? {
        guard status?.state.isUsable != true else { return nil }
        if let detail = status?.detail { return detail }
        switch status?.state {
        case .needsPermission: return "Tap to allow access."
        case .permissionDenied: return "Turn on access for Swingwright in iOS Settings."
        case .reconnecting: return "Keep it close. It reconnects by itself."
        case .failed(let message): return message
        case .unsupported:
            return switch self {
            case .headphones: "Use AirPods or Beats that support head tracking."
            case .watch: "Pair an Apple Watch with this iPhone."
            default: "This device has no usable motion sensor."
            }
        default:
            return switch self {
            case .watch: "Open Swingwright on your watch."
            case .headphones: "Put them in and connect them to this iPhone."
            case .phone: "Tap to check motion access."
            case .externalLeadArm, .externalTrailArm: "Switch it on and hold it close to this iPhone."
            }
        }
    }
}

extension ConnectionState {
    var tone: StatusChip.Tone {
        switch self {
        case .ready, .streaming: .good
        case .needsPermission, .reconnecting: .caution
        case .permissionDenied, .failed: .bad
        case .unsupported, .disconnected: .neutral
        }
    }
    var symbol: String {
        switch self {
        case .ready: "checkmark"
        case .streaming: "record.circle"
        case .needsPermission: "hand.raised"
        case .permissionDenied: "lock"
        case .reconnecting: "arrow.triangle.2.circlepath"
        case .failed: "exclamationmark.triangle"
        case .unsupported: "nosign"
        case .disconnected: "circle.dashed"
        }
    }
}

extension MetricGroup {
    var title: String {
        switch self {
        case .tempo: "Tempo"
        case .wrist: "Wrist"
        case .head: "Head"
        case .hip: "Hips"
        case .sequence: "Sequence"
        }
    }
    /// Any one of each inner set satisfies the group.
    var requiredSources: [[SensorSource]] {
        let arm: [SensorSource] = [.watch, .externalLeadArm, .externalTrailArm]
        return switch self {
        case .tempo: [arm + [.phone]]
        case .wrist: [arm]
        case .head: [[.headphones]]
        case .hip: [[.phone]]
        case .sequence: [arm, [.phone]]
        }
    }

    /// Why a group is empty for this swing.
    func missingExplanation(for swing: SwingRecord) -> String {
        let recorded = Set(swing.quality.map(\.source))
        let missing = requiredSources.filter { recorded.isDisjoint(with: $0) }.map { $0[0] }
        guard !missing.isEmpty else {
            return "The sensors were recording, but the data for this swing was not clean enough to use."
        }
        return missing.map { source in
            switch source {
            case .watch: "Your Apple Watch sent no motion during this swing. Wear it and keep Swingwright open on your wrist."
            case .headphones: "Your headphones sent no motion during this swing. Wear AirPods or Beats that support head tracking."
            case .phone: "Your iPhone recorded no motion during this swing. Keep it in a front pocket or on your belt while you hit."
            default: "The \(source.displayName.lowercased()) sent no motion during this swing."
            }
        }.joined(separator: " ")
    }
}

extension MetricKind {
    /// Tempo leads every list.
    static let displayOrder = [tempoRatio] + allCases.filter { $0 != .tempoRatio }

    var explanation: String {
        switch self {
        case .backswingDuration: "Time from takeaway to the top."
        case .downswingDuration: "Time from the top to estimated impact."
        case .swingDuration: "Time from takeaway to estimated impact."
        case .tempoRatio: "Backswing time divided by downswing time."
        case .peakWristAngularVelocity: "The fastest your wrist turned during the swing, in any direction."
        case .wristRotationBackswing: "How far your forearm rolled between takeaway and the top."
        case .wristRotationDownswing: "How far your forearm rolled between the top and estimated impact."
        case .peakWristSpeed: "Speed of your wrist worked out from acceleration. It is not club head speed."
        case .peakWristAcceleration: "The hardest your wrist accelerated, with gravity removed."
        case .swingPlaneAngle: "Tilt of the plane your hands move through, measured from the ground. It is not club plane."
        case .planeDeviation: "How far your hands strayed from their average plane."
        case .followThroughRotation: "Wrist rotation after estimated impact."
        case .headYawRange: "How much your head turned left and right."
        case .headPitchRange: "How much your head nodded up and down."
        case .headRollRange: "How much your head tilted side to side."
        case .headPeakRotationAtImpact: "How far your head had rotated from address by estimated impact."
        case .headPeakAngularVelocity: "The fastest your head rotated."
        case .headStability: "Higher means your head rotated less. Headphones sense rotation only, so sliding does not show here."
        case .hipTurnBackswing: "How far your hips turned away from the target by the top."
        case .hipTurnDownswing: "How far your hips turned from the top to estimated impact."
        case .hipPeakAngularVelocity: "The fastest your hips turned."
        case .hipTiltRange: "How much your pelvis tilted during the swing."
        case .hipSwayIndicator: "Sideways push at the hips. It shows force, not distance moved."
        case .wristRotationAtImpact: "How far your forearm is rolled at estimated impact, compared with address. Positive is more closed. This is your arm, not the clubface."
        case .forearmSpeedAtImpact: "How fast your forearm is turning at estimated impact. The faster it turns, the more a small timing error matters."
        case .strokeBalance: "How far you rotate through compared with back. 1.0 : 1 is an even stroke."
        case .hipTurnAtImpact: "How far your hips are open toward the target at estimated impact, compared with address."
        case .hipToWristLag: "Time between peak hip speed and peak wrist speed. A positive number means your hips peaked first."
        }
    }
}

extension SwingRecord {
    /// Speech-friendly summary for lists.
    var spokenSummary: String {
        var parts = ["Swing \(index)", club.displayName]
        parts.append(value(.tempoRatio).map { "tempo " + Format.spokenRatio($0) } ?? "no tempo")
        if let label { parts.append(label) }
        if isPracticeSwing { parts.append("practice swing") }
        if isSimulated { parts.append("simulated") }
        return parts.joined(separator: ", ")
    }
}

extension SwingTargets {
    func contains(tempo: Double) -> Bool { abs(tempo - tempoRatio) <= tempoTolerance }
}

extension SessionRecord {
    /// Swings that count towards averages.
    var countedSwings: [SwingRecord] { swings.filter { !$0.isPracticeSwing } }
    /// Tempo varies by club, so callers filter first when mixing clubs matters.
    func swings(with club: Club?) -> [SwingRecord] { club.map { c in countedSwings.filter { $0.club == c } } ?? countedSwings }
}

extension MetricKind {
    /// "1.08" and "s", for setting the unit smaller than the number.
    func split(_ value: Double) -> (number: String, unit: String?) {
        let text = formatted(value)
        guard let space = text.firstIndex(of: " ") else { return (text, nil) }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    /// "0.81–1.25 s" or "25–31°".
    func range(_ low: Double, _ high: Double) -> String {
        let sign = CharacterSet(charactersIn: "°/s%")
        if low < 0 { return "\(split(low).number) to \(formatted(high))" }
        let end = unit == .ratio ? split(high).number : formatted(high)
        return "\(split(low).number.trimmingCharacters(in: sign))–\(end)"
    }
}

extension SessionRecord {
    /// The golfer's own name, or one made from the club.
    var title: String { notes.isEmpty ? "\(club.displayName) practice" : notes }
}
