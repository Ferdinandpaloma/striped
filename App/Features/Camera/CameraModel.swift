import AVFoundation
import Observation
import SwiftUI
import SwingAudio
import SwingCamera

/// State of camera mode: permission, live pose, a timed take, then review. Nothing is written to disk.
@MainActor @Observable
final class CameraModel {
    enum Stage: Equatable { case checking, needsPermission, denied, unavailable, live, countdown(Int), recording, review }

    /// Seconds to walk into position after tapping record.
    static let countdownSeconds = 5
    static let takeSeconds = 8.0
    /// The screen of the back camera faces away from the golfer, so the countdown is also heard.
    private static let cueVolume = 0.8

    private(set) var stage: Stage = .checking
    private(set) var pose: PoseFrame?
    /// Why the camera is paused.
    private(set) var interruption: String?
    /// The camera in use, once it is connected.
    private(set) var position: AVCaptureDevice.Position?
    /// Clockwise degrees from the analyzed upright image to the preview. They differ when the screen is locked in portrait
    /// and the iPhone lies on its side.
    var previewRotation = 0.0
    private(set) var take: PoseTake?
    var message: String?

    @ObservationIgnored let capture = CameraCapture()
    @ObservationIgnored private let cues = CountdownCues()
    @ObservationIgnored private var wantedPosition = AVCaptureDevice.Position.back
    @ObservationIgnored private var recorded: [PoseFrame] = []
    @ObservationIgnored private var takeTask: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?

    var isBodyVisible: Bool {
        guard let pose else { return false }
        return PoseGeometry.metrics(for: pose).torsoLean != nil
    }

    /// The pose as it lies on the preview, which is mirrored for the front camera.
    var overlayPose: PoseFrame? {
        guard let turned = pose?.rotated(clockwise: previewRotation) else { return nil }
        return position == .front ? turned.mirrored() : turned
    }

    var canSwitchCamera: Bool { CameraCapture.device(.front) != nil && CameraCapture.device(.back) != nil }

    func switchCamera() {
        guard stage == .live else { return }
        wantedPosition = position == .front ? .back : .front
        pose = nil
        capture.start(wantedPosition)
    }

    func appear() {
        listen()
        // Control Center or a notification only made the app inactive for a moment.
        if stage == .recording { return }
        if case .countdown = stage { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: goLive()
        case .notDetermined: stage = CameraCapture.device(.back) == nil ? .unavailable : .needsPermission
        default: stage = .denied
        }
    }

    func disappear() {
        cancelTake()
        capture.stop()
    }

    func requestPermission() async {
        if await AVCaptureDevice.requestAccess(for: .video) { goLive() } else { stage = .denied }
    }

    func startTake() {
        guard stage == .live else { return }
        takeTask = Task {
            for remaining in stride(from: Self.countdownSeconds, to: 0, by: -1) {
                stage = .countdown(remaining)
                UIAccessibility.post(notification: .announcement, argument: "\(remaining)")
                cues.play(.tick, volume: Self.cueVolume)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            recorded = []
            stage = .recording
            cues.play(.start, volume: Self.cueVolume)
            try? await Task.sleep(for: .seconds(Self.takeSeconds))
            if Task.isCancelled { return }
            finishTake()
        }
    }

    /// Ends a running take early, or cancels the countdown.
    func stopTake() {
        let wasRecording = stage == .recording
        takeTask?.cancel()
        if wasRecording { finishTake() } else if case .countdown = stage { stage = .live }
    }

    func discardTake() {
        take = nil
        goLive()
    }

    private func cancelTake() {
        takeTask?.cancel()
        takeTask = nil
        recorded = []
        if stage != .review { stage = .checking }
    }

    private func finishTake() {
        takeTask = nil
        cues.play(.end, volume: Self.cueVolume)
        let result = PoseTake(frames: recorded)
        recorded = []
        guard result.metrics.count(where: { $0.torsoLean != nil }) >= 10 else {
            message = "Your body was not visible for long enough. Place the phone so it sees you from head to feet, in good light."
            stage = .live
            return
        }
        take = result
        stage = .review
        capture.stop()
    }

    private func goLive() {
        guard take == nil else { stage = .review; return }
        guard CameraCapture.device(wantedPosition) != nil else { stage = .unavailable; return }
        stage = .live
        capture.start(wantedPosition)
    }

    private func listen() {
        guard listener == nil else { return }
        listener = Task { [weak self, events = capture.events] in for await event in events { self?.handle(event) } }
    }

    private func handle(_ event: CameraCapture.Event) {
        switch event {
        case .pose(let frame):
            pose = frame
            if stage == .recording { recorded.append(frame) }
        case .nobody:
            pose = nil
        case .ready(let position):
            self.position = position
            pose = nil
        case .interrupted(let reason):
            interruption = reason
            pose = nil
            stopTake()
        case .resumed:
            interruption = nil
        case .failed(let text):
            message = text
            stopTake()
        }
    }
}
