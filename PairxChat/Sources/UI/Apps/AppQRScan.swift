@preconcurrency import AVFoundation
import PairxApps
import UIKit

/// Bridge `qr.scan`: Zeyt's own camera reads one QR code for an official app
/// and gives it only the code's text. The page never gets the camera: the person sees
/// Zeyt's screen with the app's name, and closing it answers `null`. Independent of the study scanner (AppScanner).
@MainActor
final class AppQRScanController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
    private let hint: String
    private let appName: String?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "org.zeyt.apps.qr-scan")
    private var preview: AVCaptureVideoPreviewLayer?
    private var finish: ((String?) -> Void)?
    private let frame = UIView()
    private let words = UILabel()
    /// The recovery code was shown: said once while it stays in view.
    private var refusedAt: Date?

    private init(hint: String, appName: String?, finish: @escaping (String?) -> Void) {
        self.hint = hint
        self.appName = appName
        self.finish = finish
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Opens the camera over `host` and waits: the code's text, or nil when the person closed it. Throws `forbidden` when
    /// the camera is not allowed, `unsupported` when there is none.
    static func scan(from host: UIViewController, hint: String, appName: String? = nil) async throws -> String? {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { throw AppBridgeError("forbidden", Strings.Bridge.qrNoCamera) }
        default:
            await showSettings(from: host)
            throw AppBridgeError("forbidden", Strings.Bridge.qrNoCamera)
        }
        guard AVCaptureDevice.default(for: .video) != nil else { throw AppBridgeError("unsupported", Strings.Bridge.qrUnavailable) }
        return await withCheckedContinuation { continuation in
            let scanner = AppQRScanController(hint: hint, appName: appName) { continuation.resume(returning: $0) }
            host.present(scanner, animated: true)
        }
    }

    private static func showSettings(from host: UIViewController) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: Strings.Bridge.qrNoCamera, message: Strings.Bridge.qrNoCameraNote, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in done.resume() })
            alert.addAction(UIAlertAction(title: Strings.Common.openSettings, style: .default) { _ in
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                done.resume()
            })
            host.present(alert, animated: true)
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else { return done(nil) }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return done(nil) }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer

        frame.layer.borderColor = UIColor.white.cgColor
        frame.layer.borderWidth = 3
        frame.layer.cornerRadius = 24
        frame.layer.cornerCurve = .continuous
        frame.isAccessibilityElement = false
        view.addSubview(frame)

        let title = words
        title.text = hint
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        title.textAlignment = .center
        title.numberOfLines = 0
        let owner = UILabel()
        owner.text = appName.map { Strings.Bridge.qrFor($0) } ?? ""
        owner.isHidden = appName == nil
        owner.font = .systemFont(ofSize: 13)
        owner.textColor = UIColor.white.withAlphaComponent(0.7)
        owner.textAlignment = .center
        owner.numberOfLines = 0
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        close.tintColor = .white
        close.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        close.layer.cornerRadius = 22
        close.accessibilityLabel = Strings.Common.close
        close.addAction(UIAction { [weak self] _ in self?.done(nil) }, for: .touchUpInside)
        for item in [title, owner, close] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            close.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            title.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 32),
            title.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -32),
            title.bottomAnchor.constraint(equalTo: owner.topAnchor, constant: -6),
            owner.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            owner.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            owner.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -40),
        ])
        let session = session
        queue.async { session.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        let side = min(view.bounds.width, view.bounds.height) * 0.68
        frame.frame = CGRect(x: (view.bounds.width - side) / 2, y: (view.bounds.height - side) / 2 - 24, width: side, height: side)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard finish != nil,
              let code = objects.lazy.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first(where: { $0.type == .qr }),
              let text = code.stringValue, !text.isEmpty else { return }
        // The account's recovery code is for nobody's eyes, an app's either: it gets nothing.
        if RecoveryQR.isRecovery(text) {
            if refusedAt.map({ Date().timeIntervalSince($0) > 3 }) ?? true {
                words.text = Strings.RecoveryCode.showNobody
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                UIAccessibility.post(notification: .announcement, argument: Strings.RecoveryCode.showNobody)
            }
            refusedAt = Date()
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        done(String(text.prefix(4096)))
    }

    /// Answers the page once and closes the camera; a second code or a late tap changes nothing.
    private func done(_ text: String?) {
        guard let finish else { return }
        self.finish = nil
        let session = session
        queue.async { session.stopRunning() }
        guard presentingViewController != nil else { return finish(text) }
        dismiss(animated: true) { finish(text) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Closed some other way (the app was closed, a swipe): the page still gets its answer.
        done(nil)
    }
}
