// Adapted from Oplexx Views/Chat/VideoMessageRecordingView.swift; upstream provenance: native/PairxChat/Upstream/manifest.json
import AVFoundation
import UIKit

/// The screen shown while a round video message is recorded, laid out and animated:
/// the chat blurs, a large camera circle rises from the bottom, a ring inside its edge fills over a minute,
/// and the composer row turns into a timer with «Влево — отмена» and a lock above the record button.
final class VideoMessageRecordingView: UIView {
    var onCancel: (() -> Void)?
    var onFlipCamera: (() -> Void)?
    /// The send button of the hands-free mode.
    var onLockedStop: (() -> Void)?

    private static let maxPreviewSide: CGFloat = 369
    private static let ringWidth: CGFloat = 4

    private let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let previewContainer = UIView()
    private var mainPreviewLayer: AVCaptureVideoPreviewLayer?
    private var additionalPreviewLayer: AVCaptureVideoPreviewLayer?
    private let ringLayer = CAShapeLayer()
    private let controls = UIView()
    private let dot = UIView()
    private let timer = UILabel()
    private let slideHint = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let recordButton = UIView()
    private let recordIcon = UIImageView()
    /// The lock over the record button is glass, as the flip button beside it.
    private let lock = PairxGlass.backing()
    private let lockIcon = UIImageView()
    private let flipButton = UIButton(type: .system)

    private var displayLink: CADisplayLink?
    private var cameraChangeObserver: NSObjectProtocol?
    private(set) var isLocked = false
    private var appeared = false
    /// Where the composer row sits; the controls take its place.
    var panelFrame = CGRect.zero { didSet { if panelFrame != oldValue { setNeedsLayout() } } }
    /// Seconds recorded so far, read on every frame for the ring and the timer.
    var elapsed: () -> TimeInterval = { 0 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backdrop.alpha = 0
        addSubview(backdrop)
        previewContainer.clipsToBounds = true
        previewContainer.backgroundColor = .black
        addSubview(previewContainer)
        ringLayer.fillColor = UIColor.clear.cgColor
        ringLayer.strokeColor = UIColor.white.cgColor
        ringLayer.lineWidth = Self.ringWidth
        ringLayer.lineCap = .round
        ringLayer.strokeEnd = 0
        previewContainer.layer.addSublayer(ringLayer)

        addSubview(controls)
        dot.backgroundColor = UIColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
        dot.layer.cornerRadius = 5
        timer.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        timer.textColor = .white
        timer.text = "0:00,0"
        slideHint.text = Strings.Composer.slideCancel
        slideHint.font = .systemFont(ofSize: 16)
        slideHint.textColor = UIColor(white: 1, alpha: 0.7)
        slideHint.textAlignment = .center
        var cancel = UIButton.Configuration.plain()
        cancel.title = Strings.Common.cancel
        cancel.baseForegroundColor = .pairxAccent
        cancelButton.configuration = cancel
        cancelButton.alpha = 0; cancelButton.isUserInteractionEnabled = false
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        recordButton.backgroundColor = .pairxAccentFill
        recordIcon.image = UIImage(systemName: "video.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .medium))
        recordIcon.tintColor = .pairxOnAccentFill; recordIcon.contentMode = .center
        recordButton.addSubview(recordIcon)
        recordButton.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(sendTapped)))
        lock.clipsToBounds = true
        lock.layer.cornerCurve = .continuous
        lockIcon.image = UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        lockIcon.tintColor = .white; lockIcon.contentMode = .center
        lock.contentView.addSubview(lockIcon)
        var flip = PairxGlass.control()
        flip.image = UIImage(systemName: "arrow.triangle.2.circlepath.camera", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        flipButton.configuration = flip
        flipButton.accessibilityLabel = Strings.VideoRecord.flip
        flipButton.addAction(UIAction { [weak self] _ in self?.onFlipCamera?() }, for: .touchUpInside)
        for view in [dot, timer, slideHint, cancelButton, lock, recordButton, flipButton] { controls.addSubview(view) }
        isAccessibilityElement = false
        accessibilityViewIsModal = true
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    /// The camera circle in this view's coordinates.
    var previewFrame: CGRect {
        let side = min(Self.maxPreviewSide, bounds.width - 24)
        let available = panelFrame.isEmpty ? bounds.height : panelFrame.minY
        return CGRect(x: (bounds.width - side) / 2, y: max(safeAreaInsets.top + 24, available * 0.4 - side / 2), width: side, height: side)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        controls.frame = bounds
        let preview = previewFrame
        if previewContainer.transform.isIdentity { previewContainer.frame = preview }
        previewContainer.layer.cornerRadius = preview.width / 2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        mainPreviewLayer?.frame = previewContainer.bounds
        additionalPreviewLayer?.frame = previewContainer.bounds
        let inset = Self.ringWidth / 2 + 6
        ringLayer.frame = previewContainer.bounds
        ringLayer.path = UIBezierPath(arcCenter: CGPoint(x: preview.width / 2, y: preview.height / 2), radius: preview.width / 2 - inset,
                                      startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        CATransaction.commit()

        let panel = panelFrame.isEmpty ? CGRect(x: 0, y: bounds.height - safeAreaInsets.bottom - 52, width: bounds.width, height: 52) : panelFrame
        let middle = panel.midY
        dot.frame = CGRect(x: 20, y: middle - 5, width: 10, height: 10)
        timer.sizeToFit()
        timer.frame = CGRect(x: dot.frame.maxX + 8, y: middle - 12, width: max(70, timer.bounds.width + 4), height: 24)
        let side: CGFloat = isLocked ? 44 : 84
        // Over the composer's microphone (ChatInputToolbar: 16 pt margin and a 44 pt button on iOS 26, 8 and 40 before),
        // but never past the screen's edge.
        let micCenter: CGFloat
        if #available(iOS 26.0, *) { micCenter = bounds.width - 16 - 22 } else { micCenter = bounds.width - 8 - 20 }
        let buttonCenter = min(micCenter, bounds.width - 8 - side / 2)
        if recordButton.transform.isIdentity {
            recordButton.frame = CGRect(x: buttonCenter - side / 2, y: middle - side / 2, width: side, height: side)
            recordButton.layer.cornerRadius = side / 2
            recordIcon.frame = recordButton.bounds
        }
        let hintLeft = timer.frame.maxX + 8, hintRight = bounds.width - 100
        if slideHint.transform.isIdentity { slideHint.frame = CGRect(x: hintLeft, y: middle - 12, width: max(0, hintRight - hintLeft), height: 24) }
        cancelButton.frame = CGRect(x: hintLeft, y: middle - 22, width: max(0, hintRight - hintLeft), height: 44)
        if lock.transform.isIdentity {
            lock.frame = CGRect(x: buttonCenter - 20, y: middle - 42 - 96, width: 40, height: 72)
            lock.layer.cornerRadius = 20
            lockIcon.frame = CGRect(x: 0, y: 6, width: 40, height: 32)
        }
        flipButton.frame = CGRect(x: 16, y: panel.minY - 8 - 40, width: 40, height: 40)
    }

    // MARK: Camera

    func attach(camera: VideoCircleCamera) {
        detach()
        let main = camera.mainPreviewLayer
        main.frame = previewContainer.bounds
        previewContainer.layer.insertSublayer(main, below: ringLayer)
        mainPreviewLayer = main
        if let additional = camera.additionalPreviewLayer {
            additional.frame = previewContainer.bounds
            additional.opacity = camera.currentPosition == .front ? 1 : 0
            previewContainer.layer.insertSublayer(additional, below: ringLayer)
            additionalPreviewLayer = additional
        }
        main.opacity = 1
        cameraChangeObserver = NotificationCenter.default.addObserver(forName: .videoCircleCameraDidChange, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?["position"] as? Int, let position = AVCaptureDevice.Position(rawValue: raw), let additional = self?.additionalPreviewLayer else { return }
            // Both cameras are live: the flip is a cross-fade as long as the one baked into the recording.
            CATransaction.begin(); CATransaction.setAnimationDuration(0.2)
            additional.opacity = position == .front ? 1 : 0
            CATransaction.commit()
        }
    }

    /// The simulator has no camera; its stand-in feed is drawn here.
    func showSimulated(_ image: CGImage) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        previewContainer.layer.contents = image
        previewContainer.layer.contentsGravity = .resizeAspectFill
        CATransaction.commit()
    }

    func detach() {
        mainPreviewLayer?.removeFromSuperlayer(); additionalPreviewLayer?.removeFromSuperlayer()
        mainPreviewLayer = nil; additionalPreviewLayer = nil
        previewContainer.layer.contents = nil
        if let observer = cameraChangeObserver { NotificationCenter.default.removeObserver(observer); cameraChangeObserver = nil }
    }

    // MARK: Appearing and leaving

    /// Entrance: the backdrop fades in over 0.4 s while the circle rises from under the screen on a spring.
    func appear() {
        reset()
        layoutIfNeeded()
        appeared = true
        isUserInteractionEnabled = true
        let target = previewFrame
        previewContainer.frame = target
        previewContainer.transform = CGAffineTransform(translationX: 0, y: bounds.height - target.minY)
        controls.alpha = 0.1
        UIView.animate(withDuration: 0.4) { self.backdrop.alpha = 1 }
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.2) { self.previewContainer.transform = .identity }
        UIView.animate(withDuration: 0.25) { self.controls.alpha = 1 }
        recordButton.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0) { self.recordButton.transform = .identity }
        lock.alpha = 0
        UIView.animate(withDuration: 0.2, delay: 0.5) { self.lock.alpha = 1 }
        let blink = CABasicAnimation(keyPath: "opacity")
        blink.fromValue = 1; blink.toValue = 0.2; blink.duration = 0.6; blink.autoreverses = true; blink.repeatCount = .infinity
        dot.layer.add(blink, forKey: "blink")
        displayLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// A cancelled recording fades away: controls in 0.15 s, the circle and the backdrop in 0.25 s.
    func disappear(completion: (() -> Void)? = nil) {
        stopUpdates()
        guard appeared else { completion?(); return }
        appeared = false
        // Fading, it lies over the composer still: the next press is the microphone's.
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.15) { self.controls.alpha = 0 }
        UIView.animate(withDuration: 0.25, animations: {
            self.backdrop.alpha = 0
            self.previewContainer.alpha = 0
            self.previewContainer.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }, completion: { _ in
            // Shown again for the next recording meanwhile: it stays as it is.
            if !self.appeared { self.reset() }
            completion?()
        })
    }

    /// A sent recording leaves as a still circle that the chat then flies to its bubble; everything else fades.
    /// The snapshot is returned in this view's coordinates.
    func disappearForSending(completion: (() -> Void)? = nil) -> UIView? {
        stopUpdates()
        guard appeared else { completion?(); return nil }
        appeared = false
        isUserInteractionEnabled = false
        ringLayer.isHidden = true
        let snapshot = previewContainer.snapshotView(afterScreenUpdates: false)
        ringLayer.isHidden = false
        snapshot?.frame = previewContainer.frame
        snapshot?.layer.cornerRadius = previewContainer.bounds.width / 2
        snapshot?.clipsToBounds = true
        previewContainer.alpha = 0
        UIView.animate(withDuration: 0.15) { self.controls.alpha = 0 }
        UIView.animate(withDuration: 0.25, animations: { self.backdrop.alpha = 0 }, completion: { _ in
            if !self.appeared { self.reset() }
            completion?()
        })
        return snapshot
    }

    private func stopUpdates() { displayLink?.invalidate(); displayLink = nil; dot.layer.removeAnimation(forKey: "blink") }

    private func reset() {
        isLocked = false
        backdrop.alpha = 0
        previewContainer.alpha = 1; previewContainer.transform = .identity
        controls.alpha = 1
        ringLayer.strokeEnd = 0
        timer.text = "0:00,0"
        slideHint.alpha = 1; slideHint.transform = .identity
        cancelButton.alpha = 0; cancelButton.isUserInteractionEnabled = false
        lock.alpha = 1; lock.transform = .identity
        recordButton.transform = .identity
        recordIcon.image = UIImage(systemName: "video.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .medium))
        setNeedsLayout()
    }

    // MARK: Finger feedback

    /// The hint follows the finger to the left and fades; the lock comes down to meet a finger going up.
    func apply(dragOffset: CGPoint) {
        guard !isLocked, appeared else { return }
        let dx = min(0, dragOffset.x), dy = min(0, dragOffset.y)
        let cancel = max(0, min(1, -dx / 100)), locking = max(0, min(1, -dy / 80))
        slideHint.transform = CGAffineTransform(translationX: dx * 0.6, y: 0)
        slideHint.alpha = 1 - cancel
        previewContainer.alpha = 1 - cancel * 0.5
        recordButton.transform = abs(dx) > abs(dy) ? CGAffineTransform(translationX: dx, y: 0) : CGAffineTransform(translationX: 0, y: dy)
        lock.transform = CGAffineTransform(translationX: 0, y: locking * 22).scaledBy(x: 1, y: 1 - locking * 0.12)
    }

    /// Hands-free: the hint becomes «Отмена», the big button shrinks into a send arrow and the lock goes away.
    func enterLockedMode() {
        guard !isLocked else { return }
        isLocked = true
        recordIcon.image = UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
        cancelButton.isUserInteractionEnabled = true
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0) {
            self.previewContainer.alpha = 1
            self.slideHint.alpha = 0; self.slideHint.transform = .identity
            self.cancelButton.alpha = 1
            self.lock.alpha = 0; self.lock.transform = CGAffineTransform(translationX: 0, y: 40).scaledBy(x: 0.6, y: 0.6)
            self.recordButton.transform = .identity
            self.setNeedsLayout(); self.layoutIfNeeded()
        }
        recordButton.accessibilityLabel = Strings.Chat.send
        recordButton.isAccessibilityElement = true; recordButton.accessibilityTraits = .button
    }

    @objc private func sendTapped() { if isLocked { onLockedStop?() } }

    @objc private func tick() {
        let seconds = max(0, elapsed())
        ringLayer.strokeEnd = CGFloat(min(1, seconds / MediaLimits.videoCircleSeconds))
        let whole = Int(seconds)
        timer.text = String(format: "%d:%02d,%d", whole / 60, whole % 60, Int((seconds - Double(whole)) * 10))
    }
}
