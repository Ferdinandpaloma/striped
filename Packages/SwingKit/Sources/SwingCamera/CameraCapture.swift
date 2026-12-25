#if os(iOS)
import AVFoundation
import Foundation

/// Streams smoothed poses from the back camera. Frames are analyzed in memory and dropped; no video is written.
public final class CameraCapture: NSObject, @unchecked Sendable {
    public enum Event: Sendable {
        case pose(PoseFrame)
        /// A frame was analyzed and nobody was visible.
        case nobody
        case interrupted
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
    private var isConfigured = false
    private var observers: [any NSObjectProtocol] = []

    /// nil in the simulator.
    public static var device: AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    public override init() {
        (events, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(120))
        super.init()
        let center = NotificationCenter.default
        let continuation = continuation
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { _ in
                continuation.yield(.interrupted)
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { _ in
                continuation.yield(.resumed)
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
                continuation.yield(.failed(error?.localizedDescription ?? "The camera stopped."))
            },
        ]
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    public func start() {
        queue.async { [self] in
            if !isConfigured {
                do { try configure() } catch {
                    continuation.yield(.failed(error.localizedDescription))
                    return
                }
            }
            smoother.reset()
            if !session.isRunning { session.startRunning() }
        }
    }

    public func stop() {
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }

    /// Keeps analyzed images upright; `angle` comes from the preview's rotation coordinator.
    public func setRotation(_ angle: CGFloat) {
        queue.async { [self] in
            guard let connection = output.connection(with: .video), connection.videoRotationAngle != angle,
                  connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
            smoother.reset()
        }
    }

    private struct ConfigurationError: LocalizedError {
        var errorDescription: String? { "The camera could not be set up." }
    }

    private func configure() throws {
        guard let device = Self.device else {
            throw ConfigurationError()
        }
        let input = try AVCaptureDeviceInput(device: device)
        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard session.canAddInput(input), session.canAddOutput(output) else { throw ConfigurationError() }
            session.addInput(input)
            // 720p is more than the pose model's input resolution and keeps the phone cool.
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(output)
        }
        // After the commit, which would otherwise reset the frame rate. A downswing lasts about a quarter second, so use 60 fps where the format allows it.
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 60 }),
           (try? device.lockForConfiguration()) != nil {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
            device.unlockForConfiguration()
        }
        isConfigured = true
    }
}

extension CameraCapture: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        // A frame Vision cannot process is skipped like a frame without a golfer.
        if let frame = try? detector.detect(in: image, timestamp: time) {
            continuation.yield(.pose(smoother.smooth(frame)))
        } else {
            continuation.yield(.nobody)
        }
    }
}
#endif
