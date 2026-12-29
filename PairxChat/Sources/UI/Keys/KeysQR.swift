@preconcurrency import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI

/// A QR code of end-to-end encryption (a new device's link, a safety number): black on white whatever the theme, so every
/// camera reads it, with the quiet zone QR needs.
struct KeysQRImage: View {
    let text: String
    var side: CGFloat = 240
    var body: some View {
        Group {
            if let image = Self.render(text) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Color.clear
            }
        }
        .frame(width: side, height: side)
        .padding(16)
        .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityLabel(Strings.Keys.qrLabel)
    }
    private static let context = CIContext()
    private static func render(_ text: String) -> UIImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(text.utf8)
        code.correctionLevel = "M"
        guard let output = code.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// Zeyt's camera for the QR codes of end-to-end encryption, over everything. It answers the first code's text once;
/// what the text means is the caller's check (a link QR, a safety number). Independent of Pairx's scanner (AppScanner),
/// which stays as it is.
struct KeysScanView: View {
    let title: String
    let hint: String
    let found: (String) -> Void
    let close: () -> Void
    /// What is wrong with a code, said in place of the hint while the camera goes on looking; nil takes it.
    var refuse: ((String) -> String?)?
    /// «Выбрать PDF»: the saved sheet is on this very phone, where the camera does not see it.
    var files = false
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var refusal: String?
    @State private var choosing = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch access {
            case .authorized:
                KeysCamera(take: take).ignoresSafeArea()
                RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(.white, lineWidth: 3)
                    .frame(width: 250, height: 250).offset(y: -24).accessibilityHidden(true)
            case .notDetermined:
                ProgressView().tint(.white)
            default:
                VStack(spacing: 14) {
                    Image(systemName: "camera.fill").font(.system(size: 44)).foregroundStyle(.white.opacity(0.8)).accessibilityHidden(true)
                    Text(Strings.Keys.cameraOff).font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
                    Button(Strings.Common.openSettings) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }.appButton(prominent: true)
                }.padding(32)
            }
            VStack(spacing: 6) {
                HStack { AuthBackButton(icon: "xmark", action: close).environment(\.colorScheme, .dark); Spacer() }.padding(.horizontal, 16).padding(.top, 4)
                Spacer()
                Text(title).font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
                if let refusal {
                    Label(refusal, systemImage: "exclamationmark.circle").font(.subheadline.weight(.medium)).foregroundStyle(.white).multilineTextAlignment(.center)
                } else {
                    Text(hint).font(.subheadline).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                }
                if files { Button(Strings.RecoveryCode.pickPdf) { choosing = true }.appButton().padding(.top, 14) }
            }.padding(.horizontal, 32).padding(.bottom, 36)
        }
        .recoverySheetPicker($choosing, take: take) { say($0) }
        .preferredColorScheme(.dark)
        .task {
            guard access == .notDetermined else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    private func take(_ text: String) -> Bool {
        if let wrong = refuse?(text) { say(wrong); return false }
        found(text)
        return true
    }
    private func say(_ text: String) {
        refusal = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

private struct KeysCamera: UIViewRepresentable {
    /// False: not this code, the camera goes on.
    let take: (String) -> Bool
    func makeCoordinator() -> Coordinator { Coordinator(take: take) }
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        context.coordinator.attach(to: view)
        return view
    }
    func updateUIView(_ view: PreviewView, context: Context) {}
    static func dismantleUIView(_ view: PreviewView, coordinator: Coordinator) { coordinator.stop() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "org.zeyt.keys.qr-scan")
        private var take: ((String) -> Bool)?
        /// The code just refused: it stays in view, and is not refused again at every frame.
        private var refused: (text: String, at: Date)?
        init(take: @escaping (String) -> Bool) { self.take = take }

        func attach(to view: PreviewView) {
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []
            view.preview.session = session
            view.preview.videoGravity = .resizeAspectFill
            let session = session
            queue.async { session.startRunning() }
        }
        func stop() {
            take = nil
            let session = session
            queue.async { session.stopRunning() }
        }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let take, let code = objects.lazy.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first(where: { $0.type == .qr }),
                  let text = code.stringValue, !text.isEmpty else { return }
            if let refused, refused.text == text, Date().timeIntervalSince(refused.at) < 3 { return }
            // Answered once: a frame that comes while the screen closes changes nothing.
            self.take = nil
            guard take(String(text.prefix(1024))) else {
                self.take = take
                refused = (text, Date())
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            stop()
        }
    }
}
