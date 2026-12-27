import AVFoundation
import Observation
import SwiftUI
import SwingAudio
import SwingCamera
import SwingCore

/// State of camera mode: permission, live pose, a timed take, then review. Nothing is written to disk.
@MainActor @Observable
final class CameraModel {
    enum Stage: Equatable { case checking, needsPermission, denied, unavailable, live, countdown(Int), recording, measuring, review }

    /// Seconds to walk into position after tapping record.
    static let countdownSeconds = 5
    static let takeSeconds = 14.0
    /// Standing tall at the start of a take sets the scale in inches.
    static let tallSeconds = 3.0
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
    /// True once the golfer has stood tall for long enough to set the scale.
    private(set) var isReadyToSwing = false
    /// Every swing measured since camera mode was opened, oldest first.
    private(set) var sways: [CameraSway] = []
    /// How the take under review went. nil without a height.
    private(set) var latestSway: Result<CameraSway, SwayProblem>?
    private(set) var heightInches: Double?
    private(set) var handedness = Handedness.right
    var message: String?

    @ObservationIgnored let capture = CameraCapture()
    @ObservationIgnored private let cues = CountdownCues()
    @ObservationIgnored private var wantedPosition = AVCaptureDevice.Position.back
    @ObservationIgnored private var recorded: [PoseFrame] = []
    /// The same frames as detected, because smoothing lags behind fast hips.
    @ObservationIgnored private var unsmoothed: [PoseFrame] = []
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

    /// Swings measured with another height or for the other hand no longer compare.
    func configure(heightInches: Double?, handedness: Handedness) {
        guard heightInches != self.heightInches || handedness != self.handedness else { return }
        self.heightInches = heightInches
        self.handedness = handedness
        clearSways()
    }

    func removeSway(id: UUID) {
        sways.removeAll { $0.id == id }
        if case .success(let sway) = latestSway, sway.id == id { latestSway = nil }
    }

    private func clearSways() {
        sways = []
        latestSway = nil
    }

    func switchCamera() {
        guard stage == .live else { return }
        wantedPosition = position == .front ? .back : .front
        pose = nil
        clearSways()
        capture.start(wantedPosition)
    }

    func appear() {
        listen()
        #if DEBUG
        if LaunchOptions.has("-cameraReview"), take == nil, sways.isEmpty {
            take = CameraFixtures.take
            sways = CameraFixtures.sways
            latestSway = sways.last.map { .success($0) }
            stage = .review
            return
        }
        #endif
        // Control Center or a notification only made the app inactive for a moment.
        if stage == .recording || stage == .measuring { return }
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
            unsmoothed = []
            isReadyToSwing = false
            stage = .recording
            cues.play(.start, volume: Self.cueVolume)
            // Speaks after the tone, not over it.
            let toneSeconds = 0.5
            try? await Task.sleep(for: .seconds(toneSeconds))
            if Task.isCancelled { return }
            cues.say("Stand up tall", volume: Self.cueVolume)
            try? await Task.sleep(for: .seconds(Self.tallSeconds - toneSeconds))
            if Task.isCancelled { return }
            isReadyToSwing = true
            cues.say("Swing when ready", volume: Self.cueVolume)
            try? await Task.sleep(for: .seconds(Self.takeSeconds - Self.tallSeconds))
            if Task.isCancelled { return }
            finishTake()
        }
    }

    /// Ends a running take early, or cancels the countdown.
    func stopTake() {
        // The frames are already in; an interruption now changes nothing.
        guard stage != .measuring else { return }
        let wasRecording = stage == .recording
        takeTask?.cancel()
        cues.stopSpeaking()
        if wasRecording { finishTake() } else if case .countdown = stage { stage = .live }
    }

    func discardTake() {
        take = nil
        latestSway = nil
        goLive()
    }

    private func cancelTake() {
        takeTask?.cancel()
        takeTask = nil
        cues.stopSpeaking()
        recorded = []
        unsmoothed = []
        if stage != .review { stage = .checking }
    }

    private func finishTake() {
        takeTask = nil
        cues.play(.end, volume: Self.cueVolume)
        let result = PoseTake(frames: recorded), frames = unsmoothed
        recorded = []
        unsmoothed = []
        latestSway = nil
        guard result.metrics.count(where: { $0.torsoLean != nil }) >= 10 else {
            message = "Your body was not visible for long enough. Place the phone so it sees you from head to feet, in good light."
            stage = .live
            return
        }
        capture.stop()
        guard let height = heightInches else {
            take = result
            stage = .review
            return
        }
        stage = .measuring
        let hand = handedness
        takeTask = Task {
            let sway = await Task.detached(priority: .userInitiated) {
                SwayAnalyzer.analyze(frames, heightInches: height, handedness: hand)
            }.value
            // Camera mode was left in the meantime.
            guard !Task.isCancelled, stage == .measuring else { return }
            takeTask = nil
            latestSway = sway
            if case .success(let measured) = sway { sways.append(measured) }
            take = result
            stage = .review
        }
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
        case .pose(let frame, raw: let raw):
            pose = frame
            if stage == .recording {
                recorded.append(frame)
                unsmoothed.append(raw)
            }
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
