#if os(iOS)
import AVFoundation
import Foundation

/// Streams smoothed poses from one camera. Frames are analyzed in memory and dropped; no video is written.
///
/// Analyzed images are upright and never mirrored, also from the front camera: a mirrored golfer would have left
/// and right exchanged.
public final class CameraCapture: NSObject, @unchecked Sendable {
    public enum Event: Sendable {
        /// Smoothed for display, and as detected for measuring.
        case pose(PoseFrame, raw: PoseFrame)
        /// A frame was analyzed and nobody was visible.
        case nobody
        /// The camera at this position is connected to the session.
        case ready(AVCaptureDevice.Position)
        /// With the reason, for the golfer.
        case interrupted(String)
        case resumed
        case failed(String)
    }

    /// For the preview layer.
    public let session = AVCaptureSession()
    public let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private let detector = PoseDetector()
    // Confined to `queue`.
    private let queue = DispatchQueue(label: "swingwright.camera", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private var smoother = PoseSmoother()
    private var position: AVCaptureDevice.Position?
    private var rotation: CGFloat = 0
    private var isWanted = false
    private var observers: [any NSObjectProtocol] = []

    /// nil in the simulator.
    public static func device(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    public override init() {
        (events, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(120))
        super.init()
        let center = NotificationCenter.default
        let continuation = continuation
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { note in
                let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                    .flatMap(AVCaptureSession.InterruptionReason.init)
                continuation.yield(.interrupted(Self.text(reason)))
            },
            // An interruption does not always announce its end.
            center.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: session, queue: nil) { _ in
                continuation.yield(.resumed)
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { _ in
                continuation.yield(.resumed)
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
                if error?.code == .mediaServicesWereReset { self?.restart() } else {
                    continuation.yield(.failed(error?.localizedDescription ?? "The camera stopped."))
                }
            },
        ]
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        continuation.finish()
    }

    /// Starts, or switches to another camera while running.
    public func start(_ position: AVCaptureDevice.Position) {
        queue.async { [self] in
            isWanted = true
            if self.position != position {
                do { try configure(position) } catch {
                    continuation.yield(.failed(error.localizedDescription))
                    return
                }
                continuation.yield(.ready(position))
            }
            if !session.isRunning {
                smoother.reset()
                session.startRunning()
            }
        }
    }

    public func stop() {
        queue.async { [self] in
            isWanted = false
            if session.isRunning { session.stopRunning() }
        }
    }

    /// Keeps analyzed images upright; `angle` comes from the preview's rotation coordinator.
    public func setRotation(_ angle: CGFloat) {
        queue.async { [self] in
            rotation = angle
            applyRotation()
        }
    }

    private func applyRotation() {
        guard let connection = output.connection(with: .video), connection.videoRotationAngle != rotation,
              connection.isVideoRotationAngleSupported(rotation) else { return }
        connection.videoRotationAngle = rotation
        smoother.reset()
    }

    private func restart() {
        queue.async { [self] in if isWanted, !session.isRunning { session.startRunning() } }
    }

    private static func text(_ reason: AVCaptureSession.InterruptionReason?) -> String {
        switch reason {
        case .videoDeviceInUseByAnotherClient: "Another app is using the camera"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "The camera needs Swingwright to fill the screen"
        case .videoDeviceNotAvailableDueToSystemPressure: "The iPhone is too warm for the camera. Let it cool down"
        default: "The camera is paused"
        }
    }

    private struct ConfigurationError: LocalizedError {
        var errorDescription: String? { "The camera could not be set up." }
    }

    private func configure(_ position: AVCaptureDevice.Position) throws {
        guard let device = Self.device(position) else { throw ConfigurationError() }
        let input = try AVCaptureDeviceInput(device: device)
        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            let previous = session.inputs
            previous.forEach(session.removeInput)
            session.sessionPreset = .high // every camera supports it
            guard session.canAddInput(input) else {
                previous.forEach(session.addInput)
                throw ConfigurationError()
            }
            session.addInput(input)
            // 720p is more than the pose model's input resolution and keeps the phone cool.
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            if session.outputs.isEmpty {
                guard session.canAddOutput(output) else { throw ConfigurationError() }
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: queue)
                session.addOutput(output)
            }
            // A new input makes a new connection with default settings.
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            applyRotation()
        }
        // After the commit, which would otherwise reset the frame rate. A downswing lasts about a quarter second, so use 60 fps where the format allows it.
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 60 }),
           (try? device.lockForConfiguration()) != nil {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
            device.unlockForConfiguration()
        }
        self.position = position
        smoother.reset()
    }
}

extension CameraCapture: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        // A frame Vision cannot process is skipped like a frame without a golfer.
        // The queue may not drain its own pool for a long time at 60 frames per second.
        let frame = autoreleasepool { try? detector.detect(in: image, timestamp: time) }
        if let frame {
            continuation.yield(.pose(smoother.smooth(frame), raw: frame))
        } else {
            continuation.yield(.nobody)
        }
    }
}
#endif
