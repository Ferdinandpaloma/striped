import AVFoundation
import SwiftUI
import SwingCamera

/// Aspect-fit preview, so the golfer sees exactly the frame that is analyzed.
struct CameraPreview: UIViewRepresentable {
    let model: CameraModel
    /// Passed separately so that a change updates the view.
    let position: AVCaptureDevice.Position?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.model = model
        view.previewLayer.session = model.capture.session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    /// The camera's connection exists only once its position is known.
    func updateUIView(_ view: PreviewView, context: Context) {
        if let device = position.flatMap(CameraCapture.device) { view.trackRotation(of: device) }
    }

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observations: [NSKeyValueObservation] = []
        weak var model: CameraModel?

        func trackRotation(of device: AVCaptureDevice) {
            guard coordinator?.device != device else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            self.coordinator = coordinator
            observations = [\AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelPreview,
                            \.videoRotationAngleForHorizonLevelCapture].map { angle in
                coordinator.observe(angle) { @Sendable [weak self] _, _ in Task { @MainActor in self?.applyRotation() } }
            }
            // Not now: this runs inside a view update, which must not change the model.
            Task { applyRotation() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            Task { applyRotation() }
        }

        /// The analyzed image is upright whichever way the screen is turned.
        private func applyRotation() {
            guard let coordinator, let model else { return }
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            let upright = coordinator.videoRotationAngleForHorizonLevelCapture
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            model.capture.setRotation(upright)
            if model.previewRotation != angle - upright { model.previewRotation = angle - upright }
        }
    }
}

struct SkeletonView: View {
    let frame: PoseFrame
    private let minimumConfidence = PoseConfiguration().minimumConfidence

    var body: some View {
        Canvas { context, size in
            func point(_ joint: PoseJoint) -> CGPoint? {
                frame.viewPoint(joint, in: (size.width, size.height), minimumConfidence: minimumConfidence)
                    .map { CGPoint(x: $0.x, y: $0.y) }
            }
            for (a, b) in PoseJoint.bones {
                guard let from = point(a), let to = point(b) else { continue }
                var path = Path()
                path.move(to: from)
                path.addLine(to: to)
                // The dark edge keeps lines visible on grass and sky.
                context.stroke(path, with: .color(.black.opacity(0.5)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                context.stroke(path, with: .color(.mint), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            for joint in PoseJoint.allCases {
                guard let p = point(joint) else { continue }
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.white))
            }
        }
        .accessibilityHidden(true)
    }
}
