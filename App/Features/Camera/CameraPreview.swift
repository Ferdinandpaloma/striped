import AVFoundation
import SwiftUI
import SwingCamera

/// Aspect-fit preview, so the golfer sees exactly the frame that is analyzed.
struct CameraPreview: UIViewRepresentable {
    let capture: CameraCapture

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = capture.session
        view.previewLayer.videoGravity = .resizeAspect
        if let device = CameraCapture.device { view.trackRotation(of: device, capture: capture) }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?
        private weak var capture: CameraCapture?

        func trackRotation(of device: AVCaptureDevice, capture: CameraCapture) {
            self.capture = capture
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            self.coordinator = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview) { @Sendable [weak self] _, _ in
                Task { @MainActor in self?.applyRotation() }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyRotation()
        }

        /// Preview and analysis use the same angle, which keeps the skeleton on the picture.
        private func applyRotation() {
            guard let angle = coordinator?.videoRotationAngleForHorizonLevelPreview else { return }
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            capture?.setRotation(angle)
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
