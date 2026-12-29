import AVFoundation
import SwiftUI
import UIKit

/// My own picture with both cameras on, laid over the plain one (`CallVideo`): the front camera mirrored, as people know themselves,
/// and the rear one as it is, while the other side gets neither mirrored. The SDK's view mirrors a whole track or none of it.
struct CallDualSelf: View {
    @ObservedObject var model: CallScreenModel
    var compact = false
    var body: some View {
        #if canImport(LiveKit)
        if let media = model.media as? LiveKitCallMedia {
            CallDualSelfPicture(dual: media.dual)
        } else if let large = model.store.dualLarge {
            CallDualDemo(large: large, person: model.store.local, compact: compact)
        }
        #else
        if let large = model.store.dualLarge { CallDualDemo(large: large, person: model.store.local, compact: compact) }
        #endif
    }
}

#if canImport(LiveKit)
private struct CallDualSelfPicture: View {
    @ObservedObject var dual: CallDualCamera
    var body: some View { if dual.showing { CallDualSelfLayer(mixer: dual.mixer) } }
}

private struct CallDualSelfLayer: UIViewRepresentable {
    let mixer: CallDualMixer
    func makeUIView(context: Context) -> CallDualSelfView {
        let view = CallDualSelfView()
        mixer.add(view.screen)
        return view
    }
    func updateUIView(_ view: CallDualSelfView, context: Context) {}
}

/// Frames on a sample buffer layer, which takes them with the app in the background too, for the system's picture in picture.
/// They come on the camera's queue.
final class CallDualScreen: @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    private let lock = NSLock()
    private var turn = 0
    private let turned: @Sendable () -> Void

    init(turned: @escaping @Sendable () -> Void) {
        self.turned = turned
        layer.videoGravity = .resizeAspectFill
    }
    /// Degrees clockwise the frames are to be shown turned by.
    var rotation: Int { lock.lock(); defer { lock.unlock() }; return turn }

    func show(_ sample: CMSampleBuffer, rotation: Int) {
        lock.lock()
        defer { lock.unlock() }
        if rotation != turn { turn = rotation; turned() }
        // Back from the background the layer may want to start over.
        if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }
        layer.enqueue(sample)
    }
}

private final class CallDualSelfView: UIView {
    private(set) lazy var screen = CallDualScreen { [weak self] in DispatchQueue.main.async { self?.setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(screen.layer)
        clipsToBounds = true
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let picture = screen.layer, turn = screen.rotation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(turn) * .pi / 180))
        picture.bounds = CGRect(origin: .zero, size: turn % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width))
        picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }
}
#endif

/// The demo has no cameras: two drawn pictures laid out as the real one, which fills its place as a 9:16 picture does.
struct CallDualDemo: View {
    let large: CallCameraSide
    let person: CallParticipant
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        GeometryReader { geometry in
            let scale = max(geometry.size.width / 9, geometry.size.height / 16)
            let size = CGSize(width: 9 * scale, height: 16 * scale)
            ZStack(alignment: .topLeading) {
                camera(.rear, size)
                camera(.front, size)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            .animation(still ? nil : .easeInOut(duration: CallDualStage.grow), value: large)
        }
        .clipped()
    }

    private func camera(_ side: CallCameraSide, _ size: CGSize) -> some View {
        let small = side != large
        let place = small ? CallDualLayout.small(in: size) : CGRect(origin: .zero, size: size)
        // Drawn at one size and scaled: the avatar shrinks with the picture, as a face would.
        let scale = max(place.width / 150, 0.01)
        return Group {
            if side == .front { DemoVideo(participant: person, compact: true) } else { DemoRearCamera() }
        }
        .frame(width: 150, height: place.height / scale)
        .scaleEffect(scale)
        .frame(width: place.width, height: place.height)
        .clipShape(RoundedRectangle(cornerRadius: small ? CallDualLayout.radius(in: size, growth: 0) : 0, style: .continuous))
        .offset(x: place.minX, y: place.minY)
        .zIndex(small ? 1 : 0)
    }
}

/// What the demo's rear camera looks at: hills under an evening sky.
private struct DemoRearCamera: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                    Gradient(colors: [.indigo, .orange, .yellow]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height * 0.75)))
                let sun = size.width * 0.22
                canvas.fill(Path(ellipseIn: CGRect(x: size.width * 0.62, y: size.height * 0.34 + sin(time / 4) * 4, width: sun, height: sun)), with: .color(.white.opacity(0.9)))
                for (index, colour) in [Color.purple, .teal, .black].enumerated() {
                    let top = size.height * (0.52 + 0.13 * Double(index)), step = max(size.width / 24, 1)
                    var hill = Path()
                    hill.move(to: CGPoint(x: 0, y: size.height))
                    for x in stride(from: 0, through: size.width + step, by: step) {
                        let phase = x / max(size.width, 1) * (3 + Double(index)) + Double(index) * 2 + time * 0.06 * Double(index + 1)
                        hill.addLine(to: CGPoint(x: x, y: top + sin(phase) * size.height * 0.05))
                    }
                    hill.addLine(to: CGPoint(x: size.width, y: size.height))
                    canvas.fill(hill, with: .color(colour.opacity(0.75)))
                }
            }
        }
    }
}
