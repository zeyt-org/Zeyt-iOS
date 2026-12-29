import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The story's 9:16 frame on screen, shared by the camera and the editor so the picture stays put from the shot to the
/// edit: as wide as the screen, under the status bar's safe area, with a strip under it for the camera's controls or
/// «Далее».
enum StoryCanvasFrame {
    static let strip: CGFloat = 56

    /// `safe`: the window's insets, the same for both screens (a screen's own differ with its status bar).
    static func rect(in bounds: CGRect, safe: UIEdgeInsets) -> CGRect {
        var width = bounds.width
        var height = width * 16 / 9
        let room = bounds.height - safe.bottom - strip
        if height > room { height = room; width = height * 9 / 16 }
        let top = max(0, min(safe.top, bounds.height - safe.bottom - strip - height))
        return CGRect(x: (bounds.width - width) / 2, y: top, width: width, height: height)
    }
}

/// The story camera, laid out as the Camera app of iOS 26: the picture takes the whole
/// width of the screen and only a few small glass controls float over it — close and flash at the top, the shutter at its
/// foot, the lens buttons over the shutter only while zooming. The gallery, «Фото · Видео» (the system's segmented
/// control) and the switch of cameras sit in the strip under the frame, off the picture. In «Фото» a tap takes a photo
/// and holding records; in «Видео» a tap starts and stops the recording (up to 60 s). Flash, pinch to zoom, tap to focus,
/// a double tap switches cameras, a swipe across the frame switches the mode. A camera of its own: the attendance scanner
/// is separate and untouched. Without camera access (or in the simulator) the gallery still works.
@MainActor final class StoryCameraController: UIViewController, PHPickerViewControllerDelegate {
    private enum Mode { case photo, video }

    private let kit: StoriesKit
    private weak var session: ChatSession?
    private var flash = false
    private var mode: Mode = .photo
    private let preview = CameraPreviewView()
    private lazy var rig = CameraRig(preview: preview.layerPreview)
    /// Under the controls at the frame's foot: a shade, so white glass reads over a bright picture.
    private let shade = CAGradientLayer()
    private let shutter = StoryShutterButton()
    // Glass circles over the picture, as in the system Camera.
    private let close = PairxGlass.circle("xmark", label: Strings.Common.close)
    private let flip = PairxGlass.circle("arrow.triangle.2.circlepath", label: Strings.Story.switchCamera)
    private let flashButton = PairxGlass.circle("bolt.slash.fill", label: Strings.Story.flash)
    private let gallery = PairxGlass.circle("photo.on.rectangle", label: Strings.Story.gallery)
    private let lenses = StoryLensBar()
    /// «Фото · Видео»: the system's segmented control (Liquid Glass on iOS 26).
    private let modes = UISegmentedControl(items: [Strings.Story.modePhoto, Strings.Story.modeVideo])
    /// The lens buttons show only while the zoom is being changed, then fade.
    private var hideLenses: DispatchWorkItem?
    private let notice = UILabel()
    /// Over the notice: what is missing.
    private let noticeIcon = UIImageView(image: UIImage(systemName: "camera.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .regular)))
    /// In the icon's place when access was refused: the bird at the closed shutter, pointing to the settings below.
    private let noticeBird = PairxAnimationView()
    private var refused = false
    /// Under the notice: the gallery, the way left without a camera.
    private let pickFromGallery = UIButton(configuration: PairxGlass.prominent(tint: .white, foreground: .black))
    /// Under that when camera access was refused: straight to the app's settings.
    private let openSettings = UIButton(configuration: PairxGlass.control())
    private var zoomStart: CGFloat = 1
    private var recordingTimer: Timer?
    private var recordingStarted: Date?
    /// Over the frame while recording: the time on red, as in the system Camera.
    private let recordingTime = UILabel()
    /// Over the lenses for the first few times: how it takes a photo and a video.
    private let hint = UILabel()
    /// Where a tap put the focus.
    private let focusSquare = UIView()
    /// The front camera has no flash: the screen lights the face instead, as FaceTime and Instagram do.
    private let screenFlash = UIView()
    /// From the tap to the end of the light: a second shutter tap would take the raised brightness for the person's own.
    private var lighting = false
    private let hud = GlassProgressOverlay()
    /// The story was published; the whole flow closes.
    var onFinish: (() -> Void)?

    init(kit: StoriesKit, session: ChatSession?) {
        self.kit = kit; self.session = session
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
        preview.layer.cornerCurve = .continuous
        preview.clipsToBounds = true
        preview.backgroundColor = UIColor(white: 0.08, alpha: 1)
        view.addSubview(preview)
        shade.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.38).cgColor]
        preview.layer.addSublayer(shade)
        notice.textColor = UIColor.white.withAlphaComponent(0.8)
        notice.font = .systemFont(ofSize: 15)
        notice.numberOfLines = 0
        notice.textAlignment = .center
        notice.isHidden = true
        view.addSubview(notice)
        openSettings.configuration?.attributedTitle = AttributedString(Strings.Common.openSettings, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        openSettings.isHidden = true
        noticeIcon.tintColor = UIColor.white.withAlphaComponent(0.5)
        noticeIcon.isHidden = true
        view.addSubview(noticeIcon)
        noticeBird.isHidden = true
        view.addSubview(noticeBird)
        pickFromGallery.configuration?.attributedTitle = AttributedString(Strings.Story.pickFromGallery, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        pickFromGallery.isHidden = true
        pickFromGallery.addTarget(self, action: #selector(galleryTapped), for: .touchUpInside)
        view.addSubview(pickFromGallery)
        openSettings.addAction(UIAction { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }, for: .touchUpInside)
        view.addSubview(openSettings)
        for button in [close, flip, flashButton, gallery] { view.addSubview(button) }
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        flip.addTarget(self, action: #selector(flipTapped), for: .touchUpInside)
        flashButton.addTarget(self, action: #selector(flashTapped), for: .touchUpInside)
        gallery.addTarget(self, action: #selector(galleryTapped), for: .touchUpInside)
        shutter.onTap = { [weak self] in self?.shutterTapped() }
        shutter.onHoldBegan = { [weak self] in self?.startRecording() }
        shutter.onHoldMoved = { [weak self] rise in self?.holdZoom(rise) }
        shutter.onHoldEnded = { [weak self] in self?.stopRecording() }
        view.addSubview(shutter)
        lenses.isHidden = true
        lenses.alpha = 0
        lenses.onPick = { [weak self] stop in
            guard let self, let zoom = self.rig.setZoom(stop, smoothly: true) else { return }
            self.lenses.show(zoom: zoom)
            self.revealLenses()
            UISelectionFeedbackGenerator().selectionChanged()
        }
        view.addSubview(lenses)
        modes.selectedSegmentIndex = 0
        modes.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setMode(self.modes.selectedSegmentIndex == 0 ? .photo : .video)
        }, for: .valueChanged)
        view.addSubview(modes)
        preview.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        let double = UITapGestureRecognizer(target: self, action: #selector(flipTapped)); double.numberOfTapsRequired = 2
        preview.addGestureRecognizer(double)
        let focus = UITapGestureRecognizer(target: self, action: #selector(focusTapped(_:)))
        focus.require(toFail: double)
        preview.addGestureRecognizer(focus)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            swipe.direction = direction
            preview.addGestureRecognizer(swipe)
        }
        focusSquare.layer.borderColor = UIColor.systemYellow.cgColor
        focusSquare.layer.borderWidth = 1.5
        focusSquare.layer.cornerRadius = 10
        focusSquare.layer.cornerCurve = .continuous
        focusSquare.isUserInteractionEnabled = false
        focusSquare.alpha = 0
        preview.addSubview(focusSquare)
        recordingTime.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        recordingTime.textColor = .white
        recordingTime.textAlignment = .center
        recordingTime.backgroundColor = .systemRed
        recordingTime.layer.cornerCurve = .continuous
        recordingTime.clipsToBounds = true
        recordingTime.alpha = 0
        setRecordingTime(0)
        view.addSubview(recordingTime)
        hint.text = Strings.Story.cameraHint
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        hint.textColor = .white
        hint.textAlignment = .center
        hint.layer.shadowColor = UIColor.black.cgColor
        hint.layer.shadowOpacity = 0.5
        hint.layer.shadowRadius = 3
        hint.layer.shadowOffset = .zero
        hint.alpha = 0
        view.addSubview(hint)
        screenFlash.backgroundColor = UIColor(red: 1, green: 0.97, blue: 0.92, alpha: 1)
        screenFlash.isUserInteractionEnabled = false
        screenFlash.alpha = 0
        view.addSubview(screenFlash)
        view.addSubview(hud)
        Task { await prepare() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        preview.frame = StoryCanvasFrame.rect(in: view.bounds, safe: view.window?.safeAreaInsets ?? safe)
        preview.layer.cornerRadius = 28
        let frame = preview.frame
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: 0, y: frame.height * 0.62, width: frame.width, height: frame.height * 0.38)
        CATransaction.commit()
        // Icon, words and the ways out stacked in the middle of the frame.
        let noticeHeight = notice.sizeThatFits(CGSize(width: frame.width - 60, height: .greatestFiniteMagnitude)).height
        notice.frame = CGRect(x: frame.minX + 30, y: frame.midY - noticeHeight / 2, width: frame.width - 60, height: noticeHeight)
        noticeIcon.sizeToFit()
        noticeIcon.center = CGPoint(x: frame.midX, y: notice.frame.minY - 20 - noticeIcon.bounds.height / 2)
        let side = min(PairxAnimation.side, max(0, notice.frame.minY - frame.minY - 72))
        noticeBird.frame = CGRect(x: frame.midX - side / 2, y: notice.frame.minY - 12 - side, width: side, height: side)
        // Where the frame is short the bird gives way to the icon.
        if refused { noticeBird.isHidden = side < 100; noticeIcon.isHidden = !noticeBird.isHidden }
        let pickWidth = pickFromGallery.sizeThatFits(CGSize(width: 300, height: 48)).width + 8
        pickFromGallery.frame = CGRect(x: frame.midX - pickWidth / 2, y: notice.frame.maxY + 24, width: pickWidth, height: 48)
        let settingsWidth = openSettings.sizeThatFits(CGSize(width: 300, height: 44)).width + 8
        openSettings.frame = CGRect(x: frame.midX - settingsWidth / 2, y: pickFromGallery.frame.maxY + 12, width: settingsWidth, height: 44)
        close.frame = CGRect(x: frame.minX + 14, y: frame.minY + 14, width: 40, height: 40)
        flashButton.frame = CGRect(x: frame.maxX - 54, y: frame.minY + 14, width: 40, height: 40)
        recordingTime.sizeToFit()
        let timeWidth = recordingTime.bounds.width + 20
        recordingTime.frame = CGRect(x: frame.midX - timeWidth / 2, y: frame.minY + 20, width: timeWidth, height: 28)
        recordingTime.layer.cornerRadius = 8
        // Over the frame only the shutter, the lenses over it while zooming; the gallery, the modes and the switch of
        // cameras in the strip under the frame, off the picture.
        shutter.frame = CGRect(x: frame.midX - 36, y: frame.maxY - 18 - 72, width: 72, height: 72)
        let lensSize = lenses.sizeThatFits(.zero)
        lenses.frame = CGRect(x: frame.midX - lensSize.width / 2, y: shutter.frame.minY - 14 - lensSize.height, width: lensSize.width, height: lensSize.height)
        hint.frame = CGRect(x: frame.minX + 16, y: shutter.frame.minY - 30, width: frame.width - 32, height: 20)
        let stripTop = frame.maxY, stripBottom = view.bounds.height - max(safe.bottom, 8)
        let stripMid = stripTop + (stripBottom - stripTop) / 2
        gallery.frame = CGRect(x: frame.minX + 16, y: stripMid - 22, width: 44, height: 44)
        flip.frame = CGRect(x: frame.maxX - 60, y: stripMid - 22, width: 44, height: 44)
        let modesWidth = min(200, frame.width - 2 * 76)
        modes.frame = CGRect(x: view.bounds.midX - modesWidth / 2, y: stripMid - 18, width: modesWidth, height: 36)
        screenFlash.frame = view.bounds
        hud.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showHintOnce()
    }

    /// The hint for the first three cameras, then the shutter speaks for itself.
    private func showHintOnce() {
        let key = "pairx.stories.cameraHint"
        let shown = UserDefaults.standard.integer(forKey: key)
        guard shown < 3, shutter.isEnabled, mode == .photo else { return }
        UserDefaults.standard.set(shown + 1, forKey: key)
        UIView.animate(withDuration: 0.3) { self.hint.alpha = 1 }
        UIView.animate(withDuration: 0.4, delay: 4, options: [.allowUserInteraction]) { self.hint.alpha = 0 }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        rig.stop()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        rig.start()
    }

    private func prepare() async {
        guard CameraRig.available else {
            showNotice(Strings.Story.cameraUnavailable)
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            showNotice(Strings.Story.cameraDenied)
            openSettings.isHidden = false
            refused = true
            noticeBird.show(.accessCamera, dark: true)
            view.setNeedsLayout()
            return
        }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        // During a call the microphone is the call's: a capture session with it would take the audio session over (AppAudio).
        configure(microphone: microphone && !AppAudio.inCall)
    }

    private func showNotice(_ text: String) {
        notice.text = text
        notice.isHidden = false
        noticeIcon.isHidden = false
        pickFromGallery.isHidden = false
        view.setNeedsLayout()
        shutter.isEnabled = false
        // Without a camera a grey shutter only said «not here», and the small gallery circle repeated the button in the
        // middle: that button is the way left.
        for control in [shutter, gallery, flip, flashButton, lenses, modes] as [UIView] { control.isHidden = true }
        shade.isHidden = true
    }

    private func configure(microphone: Bool) {
        rig.configure(microphone: microphone, maxDuration: StoryExport.maxDuration)
        showLenses()
    }

    /// The lens buttons of the camera in use; none where it has one lens.
    private func showLenses() {
        lenses.stops = rig.zoomStops
        lenses.show(zoom: rig.zoom)
        lenses.isHidden = lenses.stops.count < 2
        view.setNeedsLayout()
    }

    /// The lens buttons while the zoom changes and a moment after, so one can still be tapped; then out of the picture.
    private func revealLenses() {
        guard !lenses.isHidden else { return }
        hideLenses?.cancel()
        if lenses.alpha < 1 { UIView.animate(withDuration: 0.2) { self.lenses.alpha = 1 } }
        let hide = DispatchWorkItem { [weak self] in UIView.animate(withDuration: 0.3) { self?.lenses.alpha = 0 } }
        hideLenses = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: hide)
    }

    @objc private func closeTapped() {
        whenFree { [weak self] in if let self, !self.isBeingDismissed { self.dismiss(animated: true) } }
    }

    @objc private func flipTapped() {
        guard rig.isConfigured, !rig.isRecording else { return }
        // The picture blurs while the other camera starts, instead of jumping from one to the other.
        let blur = UIVisualEffectView(effect: nil)
        blur.frame = preview.bounds
        preview.addSubview(blur)
        guard rig.flip() else { blur.removeFromSuperview(); return }
        UIView.animate(withDuration: 0.2) { blur.effect = UIBlurEffect(style: .dark) }
        UISelectionFeedbackGenerator().selectionChanged()
        UIView.animate(withDuration: 0.3, delay: 0.35, animations: { blur.effect = nil }) { _ in blur.removeFromSuperview() }
        // The flip button turns, as the system Camera's does.
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
            self.flip.transform = self.flip.transform.rotated(by: .pi)
        }
        showLenses()
    }

    @objc private func flashTapped() {
        flash.toggle()
        flashButton.configuration?.image = PairxGlass.symbol(flash ? "bolt.fill" : "bolt.slash.fill")
        flashButton.configuration?.baseForegroundColor = flash ? .systemYellow : .white
        flashButton.accessibilityValue = flash ? Strings.Common.on : Strings.Common.off
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @objc private func swiped(_ g: UISwipeGestureRecognizer) {
        guard !rig.isRecording, shutter.isEnabled else { return }
        let next: Mode = g.direction == .left ? .video : .photo
        guard next != mode else { return }
        modes.selectedSegmentIndex = next == .photo ? 0 : 1
        setMode(next)
    }

    private func setMode(_ next: Mode) {
        guard next != mode, !rig.isRecording else { return }
        mode = next
        shutter.video = next == .video
        hint.alpha = 0
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard rig.isConfigured else { return }
        if g.state == .began { zoomStart = rig.zoom }
        setZoom(zoomStart * g.scale)
    }

    /// Holding the shutter, a finger moved up zooms in, as in Instagram; back down returns.
    private func holdZoom(_ rise: CGFloat) {
        guard rig.isRecording else { return }
        setZoom(zoomStart * (1 + max(0, rise) / 80))
    }

    private func setZoom(_ wanted: CGFloat) {
        guard let zoom = rig.setZoom(wanted) else { return }
        lenses.show(zoom: zoom)
        revealLenses()
        hint.alpha = 0
    }

    /// A tap puts the focus and the exposure there, with a square that shrinks onto the point.
    @objc private func focusTapped(_ g: UITapGestureRecognizer) {
        guard rig.isConfigured else { return }
        let point = g.location(in: preview)
        rig.focus(atLayerPoint: point)
        focusSquare.layer.removeAllAnimations()
        focusSquare.bounds = CGRect(x: 0, y: 0, width: 76, height: 76)
        focusSquare.center = point
        focusSquare.transform = CGAffineTransform(scaleX: 1.4, y: 1.4)
        focusSquare.alpha = 1
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0) { self.focusSquare.transform = .identity }
        UIView.animate(withDuration: 0.3, delay: 1.2) { self.focusSquare.alpha = 0 }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// «Фото»: a photo. «Видео»: the recording starts, or stops.
    private func shutterTapped() {
        guard mode == .video else { takePhoto(); return }
        if rig.isRecording { stopRecording() } else { startRecording() }
    }

    private func takePhoto() {
        guard rig.isConfigured, !lighting else { return }
        hint.alpha = 0
        let shoot = { [weak self] in
            self?.rig.capturePhoto(flash: self?.flash ?? false) { image in
                guard let self, let image else { return }
                self.edit(.photo(image))
            }
        }
        guard flash, rig.position == .front else {
            shoot()
            blink()
            return
        }
        // The face lit by the screen, at full brightness, for the moment of the shot.
        lighting = true
        let screen = view.window?.windowScene?.screen
        let brightness = screen?.brightness ?? 1
        screen?.brightness = 1
        UIView.animate(withDuration: 0.12, animations: { self.screenFlash.alpha = 1 }) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                shoot()
                UIView.animate(withDuration: 0.25, delay: 0.15) { self.screenFlash.alpha = 0 } completion: { _ in screen?.brightness = brightness; self.lighting = false }
            }
        }
    }

    /// The frame goes dark for an instant, as a shutter closing.
    private func blink() {
        UIView.animate(withDuration: 0.06, animations: { self.preview.alpha = 0 }) { _ in UIView.animate(withDuration: 0.2) { self.preview.alpha = 1 } }
    }

    private func setRecordingTime(_ seconds: Double) {
        let whole = Int(seconds)
        recordingTime.text = String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    /// While recording only the shutter, the lenses and the time stay: nothing to tap by mistake.
    private func showRecording(_ on: Bool) {
        if on { setRecordingTime(0); view.setNeedsLayout() }
        UIView.animate(withDuration: 0.25) {
            self.recordingTime.alpha = on ? 1 : 0
            for control in [self.close, self.flip, self.flashButton, self.gallery, self.modes] as [UIView] { control.alpha = on ? 0 : 1 }
            self.hint.alpha = 0
        }
    }

    private func startRecording() {
        guard rig.isConfigured, !rig.isRecording, !lighting, !isCovered else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-camera-\(UUID().uuidString).mov")
        guard rig.startRecording(to: url, torch: flash, finished: { [weak self] file, usable in self?.recordingFinished(file, usable: usable) }) else { return }
        recordingStarted = Date()
        zoomStart = rig.zoom
        shutter.recording = true
        showRecording(true)
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let started = self.recordingStarted else { return }
                let elapsed = Date().timeIntervalSince(started)
                self.shutter.progress = elapsed / StoryExport.maxDuration
                self.setRecordingTime(elapsed)
            }
        }
    }

    private func stopRecording() { rig.stopRecording() }

    private func recordingFinished(_ file: URL, usable: Bool) {
        recordingTimer?.invalidate(); recordingTimer = nil
        recordingStarted = nil
        shutter.recording = false
        shutter.progress = 0
        showRecording(false)
        guard usable else { MediaTemporary.removeStorySource(file); return }
        edit(.video(file))
    }

    @objc private func galleryTapped() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        // Several at once become several stories in a row, in the order picked.
        configuration.selectionLimit = StoryBatch.limit
        configuration.selection = .ordered
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        // Dark as the camera under it: a light sheet over it flashed.
        picker.overrideUserInterfaceStyle = .dark
        whenFree { [weak self] in self?.present(picker, animated: true) }
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in
            // Answered already: a second tap while it leaves would open a second editor.
            guard !picker.isBeingDismissed else { return }
            // The editor comes once the picker has gone: presented while the picker was still leaving (a small photo
            // loads that fast), it was refused and nothing opened.
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in picker.dismiss(animated: true) { done.resume() } }
            if results.count > 1 { self.batch(results); return }
            guard let provider = results.first?.itemProvider else { return }
            self.hud.text = Strings.Common.preparing
            self.hud.isHidden = false
            var source: StorySource?
            if let item = await StoryBatch.load(provider) { source = await StoryBatch.source(item) }
            self.hud.isHidden = true
            if let source { self.edit(source); return }
            let alert = UIAlertController(title: Strings.Story.fileFailed, message: Strings.Story.pickOther, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
            alert.overrideUserInterfaceStyle = .dark
            self.present(alert, animated: true)
        }
    }

    /// Several picked: they load in order, the publication sheet asks once, and each becomes a story.
    private func batch(_ results: [PHPickerResult]) {
        hud.isHidden = false
        hud.text = Strings.Common.preparing
        Task {
            var items: [StoryPickedItem] = []
            for result in results { if let item = await StoryBatch.load(result.itemProvider) { items.append(item) } }
            guard !items.isEmpty else { hud.isHidden = true; return }
            let files = StoryPickedFiles(items)
            let plan = await StoryBatch.plan(items)
            // The first photo for the sheet, at the size it shows it.
            var first: UIImage?
            if case .photo(let url) = items[0] { first = await StoryBatch.picture(url, edge: 576) }
            hud.isHidden = true
            var start = StoryDraft()
            start.audience = StoryAudience(rawValue: UserDefaults.standard.string(forKey: "pairx.stories.audience") ?? "") ?? .friends
            start.period = StoryPeriod(rawValue: UserDefaults.standard.integer(forKey: "pairx.stories.period")) ?? .day
            let sheet = UIHostingController(rootView: StoryPublishSheet(kit: kit, session: session, draft: start, count: plan.stories, cut: plan.cut, preview: first) { [weak self] result in
                self?.takeDownSheet { if let result { self?.publish(files, result) } }
            }.environment(\.colorScheme, .dark).pairxTint())
            sheet.overrideUserInterfaceStyle = .dark
            sheet.sheetPresentationController?.detents = [.large()]
            present(sheet, animated: true)
        }
    }

    private func publish(_ files: StoryPickedFiles, _ draft: StoryDraft) {
        hud.isHidden = false
        hud.text = Strings.Common.preparing
        Task {
            // The files stay until the last of them is in the queue, or one failed.
            defer { withExtendedLifetime(files) {} }
            do {
                try await StoryBatch.publish(files.items, draft: draft, kit: kit) { [weak self] text in self?.hud.text = text }
                hud.isHidden = true
                onFinish?()
            } catch {
                hud.isHidden = true
                let alert = UIAlertController(title: Strings.Story.prepareFailed, message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
                alert.overrideUserInterfaceStyle = .dark
                present(alert, animated: true)
            }
        }
    }

    private func edit(_ source: StorySource) {
        // The camera is closing, or the shot before this one is open already.
        guard !isBeingDismissed, !isCovered else {
            if case .video(let url) = source { MediaTemporary.removeStorySource(url) }
            return
        }
        let editor = StoryEditorController(source: source, kit: kit, session: session)
        editor.onFinish = { [weak self] in self?.onFinish?() }
        whenFree { [weak self] in self?.present(editor, animated: true) }
    }
}


/// The shutter, as the system Camera's: a white ring round a white disc for photos, a red one for video; recording, the
/// disc becomes a red rounded square and a ring fills over 60 seconds. A tap takes the shot; holding records in any mode.
final class StoryShutterButton: UIControl {
    var onTap: (() -> Void)?
    var onHoldBegan: (() -> Void)?
    /// How far above where it started the holding finger is, in points.
    var onHoldMoved: ((CGFloat) -> Void)?
    var onHoldEnded: (() -> Void)?
    private var holdStart: CGFloat = 0
    private var holding = false
    var video = false { didSet { restyle(animated: true) } }
    var recording = false { didSet { restyle(animated: true) } }
    var progress: Double = 0 { didSet { ring.strokeEnd = CGFloat(min(1, progress)) } }
    private let inner = UIView()
    private let outer = CAShapeLayer()
    private let ring = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        inner.backgroundColor = .white
        inner.isUserInteractionEnabled = false
        inner.layer.cornerCurve = .continuous
        addSubview(inner)
        outer.fillColor = nil; outer.strokeColor = UIColor.white.cgColor; outer.lineWidth = 4
        ring.fillColor = nil; ring.strokeColor = UIColor.systemRed.cgColor; ring.lineWidth = 4; ring.strokeEnd = 0; ring.lineCap = .round
        layer.addSublayer(outer); layer.addSublayer(ring)
        isAccessibilityElement = true
        accessibilityLabel = Strings.Story.shutter
        accessibilityTraits = .button
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.3
        addGestureRecognizer(hold)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY), radius: bounds.width / 2 - 2, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true)
        outer.path = path.cgPath
        ring.path = path.cgPath
        restyle(animated: false)
    }

    /// The disc's size, corners and colour for the mode and the recording.
    private func restyle(animated: Bool) {
        let full = bounds.insetBy(dx: 8, dy: 8)
        let side = recording ? full.width * 0.44 : full.width
        let target = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let change = {
            self.inner.frame = target
            self.inner.layer.cornerRadius = self.recording ? 8 : side / 2
            self.inner.backgroundColor = self.recording || self.video ? .systemRed : .white
        }
        if animated { UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0, animations: change) } else { change() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard isEnabled, !recording else { return }
        UIView.animate(withDuration: 0.12) { self.inner.transform = CGAffineTransform(scaleX: 0.9, y: 0.9) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesEnded(touches, with: event); release() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesCancelled(touches, with: event); release() }
    private func release() { UIView.animate(withDuration: 0.2) { self.inner.transform = .identity } }

    @objc private func tapped() { guard isEnabled else { return }; UIImpactFeedbackGenerator(style: .medium).impactOccurred(); onTap?() }
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard isEnabled else { return }
        switch g.state {
        case .began:
            // In «Видео» a recording already running is stopped by a tap; a hold there only zooms.
            holdStart = g.location(in: window).y
            holding = !recording
            if holding { UIImpactFeedbackGenerator(style: .heavy).impactOccurred(); onHoldBegan?() }
        case .changed: onHoldMoved?(holdStart - g.location(in: window).y)
        case .ended, .cancelled, .failed: if holding { holding = false; onHoldEnded?() }
        default: break
        }
    }
    override var isEnabled: Bool { didSet { alpha = isEnabled ? 1 : 0.4 } }
}

/// The lens buttons over the shutter, as the Camera app of iOS 26 has them: small glass circles «0,5», «1», «2», the one
/// in use larger with «×» and the zoom it is at («1,4×»).
final class StoryLensBar: UIView {
    var stops: [CGFloat] = [1] { didSet { rebuild() } }
    var onPick: ((CGFloat) -> Void)?
    private let backing = PairxGlass.backing(interactive: true)
    private var buttons: [UIButton] = []
    private var zoom: CGFloat = 1
    private static let small: CGFloat = 28, large: CGFloat = 34, gap: CGFloat = 4, pad: CGFloat = 3

    override init(frame: CGRect) {
        super.init(frame: frame)
        backing.clipsToBounds = true
        addSubview(backing)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let count = CGFloat(buttons.count)
        guard count > 0 else { return .zero }
        return CGSize(width: Self.large + (count - 1) * (Self.small + Self.gap) + 2 * Self.pad, height: Self.large + 2 * Self.pad)
    }

    private func rebuild() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = stops.map { stop in
            let button = UIButton(type: .custom)
            button.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
            button.backgroundColor = UIColor.black.withAlphaComponent(0.35)
            button.addAction(UIAction { [weak self] _ in self?.onPick?(stop) }, for: .touchUpInside)
            addSubview(button)
            return button
        }
        show(zoom: zoom)
    }

    /// The stop in use: the largest at or under the zoom.
    func show(zoom: CGFloat) {
        self.zoom = zoom
        let current = stops.lastIndex { $0 <= zoom + 0.01 } ?? 0
        for (index, button) in buttons.enumerated() {
            let on = index == current
            let value = on ? zoom : stops[index]
            let text = Self.format(value) + (on ? "×" : "")
            button.setTitle(text, for: .normal)
            button.setTitleColor(on ? .systemYellow : .white, for: .normal)
            button.accessibilityLabel = Strings.Story.zoom(Self.format(stops[index]) + "×")
            button.accessibilityTraits = on ? [.button, .selected] : .button
        }
        setNeedsLayout()
        UIView.animate(withDuration: 0.2) { self.layoutIfNeeded() }
    }

    private static func format(_ value: CGFloat) -> String {
        let rounded = (value * 10).rounded() / 10
        let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
        return text.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ",")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backing.frame = bounds
        backing.layer.cornerRadius = bounds.height / 2
        let current = stops.lastIndex { $0 <= zoom + 0.01 } ?? 0
        var x = Self.pad
        for (index, button) in buttons.enumerated() {
            let side = index == current ? Self.large : Self.small
            button.frame = CGRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
            button.layer.cornerRadius = side / 2
            button.titleLabel?.font = .systemFont(ofSize: index == current ? 13 : 12, weight: .bold)
            x += side + Self.gap
        }
    }
}

extension UIImage {
    /// The image drawn upright (the camera and Photos keep a rotation flag; the canvas wants pixels as shown).
    func normalized() -> UIImage {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat(); format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}
