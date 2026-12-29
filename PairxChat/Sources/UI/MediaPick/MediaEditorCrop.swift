import UIKit

/// «Обрезка» on the canvas: the crop stays in the middle of the screen as large as
/// fits and the picture lies under it. The corners and edges resize the frame (it settles back to the middle when the
/// finger lifts), one finger inside moves the picture under it and two fingers zoom it.
final class MediaCropCanvas: UIView, UIGestureRecognizerDelegate {
    private unowned let editor: MediaEditorController
    private let imageView = UIImageView()
    private let overlay = CropOverlayView()
    /// The picture's place while a corner is held: the frame moves, the picture does not.
    private var frozen: CGRect?
    private var drag: (handle: CropHandle, start: CGRect)?
    private var pinchStart: CGRect?
    var picture: UIImage? { didSet { imageView.image = picture } }

    init(editor: MediaEditorController) {
        self.editor = editor
        super.init(frame: .zero)
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
        addSubview(overlay)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }

    private var frameSize: CGSize { editor.edit.turnedSize(editor.baseSize) }

    /// Where the crop sits when settled: the largest rectangle of its proportion in the canvas, room left for the corners.
    private func fittedCrop(_ crop: CGRect) -> CGRect {
        let area = bounds.insetBy(dx: 28, dy: 28)
        let size = CGSize(width: crop.width * frameSize.width, height: crop.height * frameSize.height)
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / size.width, area.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    /// The frame's place for a crop shown at `window`.
    private func pictureRect(crop: CGRect, window: CGRect) -> CGRect {
        guard crop.width > 0, crop.height > 0 else { return window }
        let width = window.width / crop.width, height = window.height / crop.height
        return CGRect(x: window.minX - crop.minX * width, y: window.minY - crop.minY * height, width: width, height: height)
    }

    func layoutCrop(animated: Bool) {
        guard bounds.width > 0 else { return }
        let crop = editor.edit.crop
        let picture = frozen ?? pictureRect(crop: crop, window: fittedCrop(crop))
        let apply = {
            self.imageView.frame = picture
            self.overlay.frame = self.bounds
            self.overlay.picture = picture
            self.overlay.crop = crop
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: apply)
            // The frame's lines are drawn, not animated: they follow at the end.
        } else { apply() }
    }

    func update() { layoutCrop(animated: false) }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCrop(animated: false)
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let picture = imageView.frame
        guard picture.width > 0 else { return }
        switch gesture.state {
        case .began:
            let crop = editor.edit.crop
            let frame = CGRect(x: picture.minX + crop.minX * picture.width, y: picture.minY + crop.minY * picture.height,
                               width: crop.width * picture.width, height: crop.height * picture.height)
            guard let handle = CropHandle.at(gesture.location(in: self), frame: frame) else { drag = nil; return }
            drag = (handle, crop)
            if !handle.move { frozen = picture }
            overlay.showsGrid = true
        case .changed:
            guard let drag else { return }
            let moved = gesture.translation(in: self)
            let delta = CGPoint(x: moved.x / picture.width, y: moved.y / picture.height)
            var next = editor.edit
            if drag.handle.move {
                // The picture follows the finger: the crop goes the other way over it.
                next.crop = CropHandle().apply(CGPoint(x: -delta.x, y: -delta.y), to: drag.start, ratio: nil)
            } else {
                let fixed = editor.cropPanel.ratio.value(pictureSize: frameSize).map { $0 * frameSize.height / frameSize.width }
                next.crop = drag.handle.apply(delta, to: drag.start, ratio: fixed)
            }
            editor.preview(next)
        case .ended, .cancelled:
            guard drag != nil else { return }
            drag = nil
            overlay.showsGrid = false
            frozen = nil
            editor.commit()
            layoutCrop(animated: true)
        default: break
        }
    }

    /// Two fingers zoom the picture under the frame: the crop shrinks or grows around its middle, its proportion kept.
    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchStart = editor.edit.crop
            overlay.showsGrid = true
        case .changed:
            guard let start = pinchStart, gesture.scale > 0 else { return }
            var scale = 1 / gesture.scale
            // No larger than the picture, no smaller than the shortest crop.
            scale = min(scale, 1 / max(start.width, start.height))
            scale = max(scale, MediaEdit.minimumCropSide / min(start.width, start.height))
            let size = CGSize(width: start.width * scale, height: start.height * scale)
            var next = editor.edit
            next.crop = MediaEdit.clamped(CGRect(x: start.midX - size.width / 2, y: start.midY - size.height / 2, width: size.width, height: size.height))
            editor.preview(next)
        case .ended, .cancelled:
            pinchStart = nil
            overlay.showsGrid = false
            editor.commit()
        default: break
        }
    }
}

/// The crop's tools under the picture: the straightening dial and, under it, turn, flip and proportions.
final class MediaCropPanel: UIView {
    private unowned let editor: MediaEditorController
    private(set) var ratio: CropRatio = .free
    private let wheel = StraightenWheel()
    private let ratioButton = UIButton(type: .system)

    init(editor: MediaEditorController) {
        self.editor = editor
        super.init(frame: .zero)
        wheel.onChange = { [weak self] degrees, ended in
            guard let self else { return }
            let next = self.editor.edit.straightened(degrees * .pi / 180)
            if ended { self.editor.commit(next) } else { self.editor.preview(next) }
        }
        func tool(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium))
            config.baseForegroundColor = .white
            let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
            button.accessibilityLabel = label
            button.widthAnchor.constraint(equalToConstant: 48).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            return button
        }
        let rotate = tool("rotate.left", Strings.Attach.rotate) { [weak self] in self?.rotate() }
        let mirror = tool("arrow.left.and.right.righttriangle.left.righttriangle.right", Strings.Attach.mirror) { [weak self] in self?.flip() }
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "aspectratio", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium))
        config.baseForegroundColor = .white
        ratioButton.configuration = config
        ratioButton.accessibilityLabel = Strings.Attach.ratio
        ratioButton.showsMenuAsPrimaryAction = true
        ratioButton.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let tools = UIStackView(arrangedSubviews: [rotate, mirror, ratioButton])
        tools.spacing = 36
        let column = UIStackView(arrangedSubviews: [wheel, tools])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            wheel.widthAnchor.constraint(equalTo: column.widthAnchor),
            wheel.heightAnchor.constraint(equalToConstant: 64),
        ])
        updateMenu()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update() {
        wheel.setDegrees(editor.history.current.straighten * 180 / .pi)
    }

    private func rotate() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var next = editor.edit.rotatedLeft()
        ratio = ratio.turned
        let frame = next.turnedSize(editor.baseSize)
        if let value = ratio.value(pictureSize: frame) { next = next.cropped(toRatio: value, pictureSize: editor.baseSize) }
        editor.commit(next)
        updateMenu()
        editor.cropCanvas.layoutCrop(animated: false)
    }

    private func flip() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        editor.commit(editor.edit.mirroredHorizontally())
    }

    private func updateMenu() {
        let names: [(CropRatio, String)] = [(.free, Strings.Attach.ratioFree), (.original, Strings.Attach.ratioOriginal), (.square, Strings.Attach.ratioSquare),
                                            (.fourThree, "4:3"), (.threeFour, "3:4"), (.sixteenNine, "16:9"), (.nineSixteen, "9:16")]
        ratioButton.menu = UIMenu(title: Strings.Attach.ratio, children: names.map { value, title in
            UIAction(title: title, state: value == ratio ? .on : .off) { [weak self] _ in self?.choose(value) }
        })
        ratioButton.configuration?.baseForegroundColor = ratio == .free ? UIColor.white.withAlphaComponent(0.55) : .pairxAccentFill
    }

    private func choose(_ value: CropRatio) {
        ratio = value
        updateMenu()
        let frame = editor.edit.turnedSize(editor.baseSize)
        if let number = value.value(pictureSize: frame) {
            editor.commit(editor.edit.cropped(toRatio: number, pictureSize: editor.baseSize))
            editor.cropCanvas.layoutCrop(animated: true)
        }
    }
}

/// The dial under the crop: a ruler of degrees dragged sideways, −45°…45°, the value above
/// it, a tick of the haptics at each degree and a catch at 0°.
final class StraightenWheel: UIControl {
    var onChange: ((Double, Bool) -> Void)?
    private(set) var degrees: Double = 0
    private let label = UILabel()
    private let ruler = CAShapeLayer()
    private let major = CAShapeLayer()
    private let needle = CALayer()
    private var startDegrees: Double = 0
    private var lastTick = 0
    /// Points per degree.
    private let spacing: CGFloat = 8

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        addSubview(label)
        ruler.strokeColor = UIColor.white.withAlphaComponent(0.45).cgColor
        ruler.lineWidth = 1
        major.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        major.lineWidth = 1.5
        layer.addSublayer(ruler)
        layer.addSublayer(major)
        needle.backgroundColor = UIColor.pairxAccentFill.cgColor
        needle.cornerRadius = 1
        layer.addSublayer(needle)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        let reset = UITapGestureRecognizer(target: self, action: #selector(resetTapped))
        reset.numberOfTapsRequired = 2
        addGestureRecognizer(reset)
        isAccessibilityElement = true
        accessibilityLabel = Strings.Editor.straighten
        accessibilityTraits = .adjustable
        // The edges fade away, as a dial turning out of sight.
        let fade = CAGradientLayer()
        fade.startPoint = CGPoint(x: 0, y: 0.5); fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        fade.locations = [0, 0.18, 0.82, 1]
        layer.mask = fade
        updateLabel()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setDegrees(_ value: Double) {
        guard !isTracking else { return }
        degrees = value
        updateLabel()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.mask?.frame = bounds
        label.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 20)
        let mid = bounds.midX, top: CGFloat = 26, bottom = bounds.height - 6
        let minor = UIBezierPath(), majors = UIBezierPath()
        for value in -45...45 {
            let x = mid + CGFloat(Double(value) - degrees) * spacing
            guard x > -10, x < bounds.width + 10 else { continue }
            let long = value % 5 == 0
            let path = long ? majors : minor
            path.move(to: CGPoint(x: x, y: long ? top : top + 8))
            path.addLine(to: CGPoint(x: x, y: long ? bottom : bottom - 8))
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ruler.path = minor.cgPath
        major.path = majors.cgPath
        needle.frame = CGRect(x: mid - 1, y: top - 4, width: 2, height: bottom - top + 8)
        CATransaction.commit()
    }

    private func updateLabel() {
        let rounded = (degrees * 10).rounded() / 10
        label.text = abs(rounded) < 0.05 ? "0°" : String(format: "%+.1f°", rounded)
        label.textColor = abs(rounded) < 0.05 ? .white : .pairxAccentFill
        accessibilityValue = label.text
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            startDegrees = degrees
            lastTick = Int(degrees.rounded())
            isTrackingOverride = true
        case .changed:
            var value = startDegrees - Double(gesture.translation(in: self).x / spacing)
            value = min(45, max(-45, value))
            // A catch at zero: within half a degree it is straight.
            if abs(value) < 0.5 { value = 0 }
            degrees = value
            let tick = Int(value.rounded())
            if tick != lastTick { lastTick = tick; UISelectionFeedbackGenerator().selectionChanged() }
            updateLabel(); setNeedsLayout()
            onChange?(degrees, false)
        case .ended, .cancelled:
            isTrackingOverride = false
            onChange?(degrees, true)
        default: break
        }
    }

    @objc private func resetTapped() {
        degrees = 0
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        updateLabel(); setNeedsLayout()
        onChange?(0, true)
    }

    private var isTrackingOverride = false
    override var isTracking: Bool { isTrackingOverride }

    override func accessibilityIncrement() { step(1) }
    override func accessibilityDecrement() { step(-1) }
    private func step(_ by: Double) {
        degrees = min(45, max(-45, degrees.rounded() + by))
        updateLabel(); setNeedsLayout()
        onChange?(degrees, true)
    }
}
