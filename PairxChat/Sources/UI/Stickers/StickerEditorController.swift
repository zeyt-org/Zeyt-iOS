import PencilKit
import SwiftUI
import UIKit

/// The sticker editor, in two plain steps anyone can follow:
/// «Форма» — the sticker is ready at once: the subject cut out by the system (iOS 17), a circle, a rounded square or the
/// whole photo, framed to fill the sticker; «Подправить вручную» opens the eraser and the brush that brings it back.
/// «Украсить» — text, emoji, a drawing, the white edge. Fingers move, scale and turn the photo or the item under them;
/// a tap picks an item and «×» removes it; «Отменить» takes back any step. «Дальше» gives the 512 px PNG.
final class StickerEditorController: UIViewController, UIGestureRecognizerDelegate, PKCanvasViewDelegate {
    enum Shape: CaseIterable {
        case object, circle, rounded, whole
        var title: String { [Strings.Sticker.shapeObject, Strings.Sticker.shapeCircle, Strings.Sticker.shapeSquare, Strings.Sticker.shapeWhole][Self.allCases.firstIndex(of: self)!] }
        var symbol: String { ["wand.and.stars", "circle", "app", "photo"][Self.allCases.firstIndex(of: self)!] }
    }
    private enum Stage { case shape, fix, decorate, draw }
    private enum Step {
        case reshape(CGImage, Shape, CGPoint, CGAffineTransform)
        case mask(CGImage)
        case place(UIView, CGPoint, CGAffineTransform)
        case drawing(PKDrawing)
        case added(UIView)
        case removed(UIView, Int)
        case outline(Bool)
        case text(StickerTextView, StickerText)
    }

    private let mask: StickerMask
    /// The step numbers this flow shows: the editor's first one and how many there are.
    private let firstStep: Int
    private let totalSteps: Int
    var onDone: ((Data, UIImage) -> Void)?
    /// A video sticker: the editor works on the clip's first frame and hands
    /// back how every frame is to be cut and placed, with the decorations over them.
    var onVideoDone: ((StickerVideoLayout, UIImage) -> Void)?
    var onCancel: (() -> Void)?
    private let video: Bool

    private let checker = UIView()
    private let canvas = UIView()
    private let photoBox = UIView()
    private let outlineView = UIImageView()
    private let photoView = UIImageView()
    private let drawing = PKCanvasView()
    private let overlays = UIView()
    private let chrome = PassThroughView()
    private let selectionFrame = CAShapeLayer()
    private let removeBadge = UIButton(type: .custom)
    private let brushRing = UIView()
    private let coach = UILabel()

    private let backButton = StickerKit.circle("xmark", label: Strings.Common.close)
    private let undoButton = StickerKit.circle("arrow.uturn.backward", label: Strings.Sticker.undoStep)
    private let stepLabel = UILabel()
    private let titleLabel = UILabel()
    private let hint = UILabel()
    private let panel = UIStackView()
    private let nextButton = StickerKit.primary(Strings.Sticker.next, symbol: "chevron.right")

    private var shapeTiles: [Shape: UIButton] = [:]
    private let objectSpinner = UIActivityIndicatorView(style: .medium)
    private let fixButton = UIButton(type: .system)
    private let brushSwitch = UISegmentedControl(items: [Strings.Sticker.erase, Strings.Sticker.restore])
    private let sizeSlider = UISlider()
    private let colorRow = UIStackView()
    private var outlineTile: UIButton?

    private var stage: Stage = .shape
    // The whole photo without an edge: cutting, a shape and the edge are the person's choice.
    private var shape: Shape = .whole
    private var chosenByHand = false
    private enum Subject { case working, found(CGImage), none }
    private var subject: Subject = .working
    private var outlineOn = false
    /// Nothing to undo: the button dims as the system dims a disabled one, once.
    private var steps: [Step] = [] { didSet { undoButton.isEnabled = !steps.isEmpty } }
    private var rendered: UIImage?
    private var placed = false
    private var lastPoint: CGPoint?
    private var target: UIView?
    private var activeGestures = 0
    private weak var selected: UIView? { didSet { layoutSelection() } }
    private var drawColor: UIColor = .white
    private var lastDrawing = PKDrawing()
    private var restoringDrawing = false
    private var outlineTask: Task<Void, Never>?
    private static let coachKey = "pairx.stickers.coach.v1"

    init(photo: CGImage, firstStep: Int = 2, totalSteps: Int = 3, video: Bool = false) {
        mask = StickerMask(photo: photo, mask: nil)!
        self.video = video
        self.firstStep = firstStep
        self.totalSteps = totalSteps
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Pushed after the video's part, the button was laid out while its frame grew from nothing in the push and kept
        // its title where the narrow button had it; laid out again now, at its size.
        let configuration = nextButton.configuration
        nextButton.configuration = nil
        nextButton.configuration = configuration
        nextButton.layoutIfNeeded()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        checker.backgroundColor = UIColor(patternImage: Self.checkerTile())
        checker.layer.cornerRadius = 28; checker.layer.cornerCurve = .continuous; checker.clipsToBounds = true
        canvas.clipsToBounds = true
        canvas.layer.cornerRadius = 28; canvas.layer.cornerCurve = .continuous
        photoBox.addSubview(outlineView)
        photoBox.addSubview(photoView)
        canvas.addSubview(photoBox)
        drawing.backgroundColor = .clear
        drawing.isOpaque = false
        drawing.drawingPolicy = .anyInput
        drawing.delegate = self
        drawing.isUserInteractionEnabled = false
        drawing.isScrollEnabled = false
        canvas.addSubview(drawing)
        canvas.addSubview(overlays)
        selectionFrame.strokeColor = UIColor.white.cgColor
        selectionFrame.fillColor = UIColor.clear.cgColor
        selectionFrame.lineDashPattern = [6, 4]
        selectionFrame.lineWidth = 1.5
        chrome.layer.addSublayer(selectionFrame)
        removeBadge.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)), for: .normal)
        removeBadge.tintColor = .black
        removeBadge.backgroundColor = .white
        removeBadge.layer.cornerRadius = 15
        removeBadge.isHidden = true
        removeBadge.accessibilityLabel = Strings.Common.delete
        removeBadge.addAction(UIAction { [weak self] _ in self?.removeSelected() }, for: .touchUpInside)
        chrome.addSubview(removeBadge)
        brushRing.isUserInteractionEnabled = false
        brushRing.layer.borderColor = UIColor.white.cgColor; brushRing.layer.borderWidth = 2
        brushRing.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        brushRing.isHidden = true
        coach.text = Strings.Sticker.coach
        coach.font = .systemFont(ofSize: 14, weight: .semibold)
        coach.textColor = .white
        coach.textAlignment = .center
        coach.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        coach.layer.cornerRadius = 16; coach.clipsToBounds = true
        coach.alpha = 0
        coach.isUserInteractionEnabled = false
        for v in [checker, canvas, chrome, brushRing, coach] { view.addSubview(v) }

        stepLabel.font = .systemFont(ofSize: 12, weight: .medium)
        stepLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        stepLabel.textAlignment = .center
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = UIColor.white.withAlphaComponent(0.7)
        hint.textAlignment = .center
        hint.numberOfLines = 3
        hint.adjustsFontSizeToFitWidth = true
        hint.minimumScaleFactor = 0.75
        backButton.addAction(UIAction { [weak self] _ in self?.back() }, for: .touchUpInside)
        undoButton.addAction(UIAction { [weak self] _ in self?.undo() }, for: .touchUpInside)
        undoButton.isEnabled = false
        nextButton.addAction(UIAction { [weak self] _ in self?.next() }, for: .touchUpInside)
        panel.axis = .vertical
        panel.spacing = 14
        for v in [stepLabel, titleLabel, backButton, undoButton, hint, panel, nextButton] as [UIView] { view.addSubview(v) }

        buildControls()
        installGestures()
        apply(.whole, record: false)
        show(.shape)
        cutOut()
    }

    // MARK: Layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let top = max(safe.top, 12) + 4
        let width = view.bounds.width
        backButton.frame = CGRect(x: StickerStyle.gutter, y: top, width: 44, height: 44)
        undoButton.frame = CGRect(x: width - StickerStyle.gutter - 44, y: top, width: 44, height: 44)
        stepLabel.frame = CGRect(x: 70, y: top + 3, width: width - 140, height: 16)
        titleLabel.frame = CGRect(x: 70, y: top + 19, width: width - 140, height: 22)
        let bottom = view.bounds.height - max(safe.bottom, 16)
        nextButton.frame = CGRect(x: StickerStyle.gutter, y: bottom - StickerStyle.buttonHeight, width: width - StickerStyle.gutter * 2, height: StickerStyle.buttonHeight)
        let panelHeight = panel.systemLayoutSizeFitting(CGSize(width: width - 32, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        panel.frame = CGRect(x: StickerStyle.gutter, y: nextButton.frame.minY - 20 - panelHeight, width: width - StickerStyle.gutter * 2, height: panelHeight)
        // The hint takes the lines its text needs at the person's text size; the sticker gives up the room.
        let hintHeight = min(ceil(hint.sizeThatFits(CGSize(width: width - 48, height: .greatestFiniteMagnitude)).height), hint.font.lineHeight * 3 + 2)
        hint.frame = CGRect(x: 24, y: panel.frame.minY - 10 - max(hintHeight, 20), width: width - 48, height: max(hintHeight, 20))
        let available = hint.frame.minY - 12 - (top + 56)
        let side = floor(min(width - StickerStyle.gutter * 2, available))
        let frame = CGRect(x: (width - side) / 2, y: top + 56 + (available - side) / 2, width: side, height: side)
        checker.frame = frame
        canvas.frame = frame
        chrome.frame = frame
        drawing.frame = canvas.bounds
        overlays.frame = canvas.bounds
        coach.frame = CGRect(x: frame.midX - 160, y: frame.maxY - 48, width: 320, height: 32)
        if !placed, side > 0 {
            placed = true
            let scale = side / CGFloat(max(mask.width, mask.height))
            photoBox.bounds = CGRect(x: 0, y: 0, width: CGFloat(mask.width) * scale, height: CGFloat(mask.height) * scale)
            photoBox.center = CGPoint(x: side / 2, y: side / 2)
            photoView.frame = photoBox.bounds
            layoutOutline()
            frameContent(animated: false)
        }
        layoutSelection()
    }

    /// The edge in photo pixels: about 10 px of the finished sticker whatever the photo's size.
    private var outlineRadius: CGFloat { CGFloat(max(mask.width, mask.height)) * 0.024 }

    private func layoutOutline() {
        let k = photoBox.bounds.width / CGFloat(mask.width)
        let r = outlineRadius * k
        outlineView.frame = photoBox.bounds.insetBy(dx: -r, dy: -r)
    }

    /// What is kept fills the sticker, with room for the edge: the photo is scaled and moved, not turned.
    private func frameContent(animated: Bool) {
        // A video's subject moves: the whole frame is placed, not where the first frame has it.
        let whole = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
        guard placed, let content = video && shape == .object ? whole : mask.contentBounds() else { return }
        let side = canvas.bounds.width
        let k = photoBox.bounds.width / CGFloat(mask.width)
        let box = CGRect(x: content.minX * k, y: content.minY * k, width: content.width * k, height: content.height * k)
        // The whole photo without an edge fills the sticker; anything with an edge (or a cut-out, a shape) keeps room for it.
        let scale = side * (shape == .whole && !outlineOn ? 1 : 0.84) / max(box.width, box.height)
        let offset = CGPoint(x: (box.midX - photoBox.bounds.midX) * scale, y: (box.midY - photoBox.bounds.midY) * scale)
        let move = {
            self.photoBox.transform = CGAffineTransform(scaleX: scale, y: scale)
            self.photoBox.center = CGPoint(x: side / 2 - offset.x, y: side / 2 - offset.y)
        }
        if animated { UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, animations: move) } else { move() }
    }

    // MARK: Steps

    private func show(_ next: Stage) {
        stage = next
        selected = nil
        panel.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let decorating = next == .decorate || next == .draw
        stepLabel.text = Strings.Sticker.step(firstStep + (decorating ? 1 : 0), totalSteps)
        drawing.isUserInteractionEnabled = next == .draw
        switch next {
        case .shape:
            titleLabel.text = Strings.Sticker.shape
            let first = firstStep == 1
            backButton.configuration?.image = Self.symbol(first ? "xmark" : "chevron.left")
            backButton.accessibilityLabel = first ? Strings.Common.close : Strings.Common.back
            updateShapeHint()
            panel.addArrangedSubview(shapeRow)
            // A video's frames are cut each on its own; touching up one frame by hand would not follow them.
            if !video { panel.addArrangedSubview(fixButton) }
            setNext(Strings.Sticker.next, symbol: "chevron.right")
        case .fix:
            titleLabel.text = Strings.Sticker.touchUp
            brushHint()
            panel.addArrangedSubview(brushSwitch)
            panel.addArrangedSubview(sizeRow)
            setNext(Strings.Common.done, symbol: nil)
        case .decorate:
            titleLabel.text = Strings.Sticker.decorate
            backButton.configuration?.image = Self.symbol("chevron.left")
            backButton.accessibilityLabel = Strings.Common.back
            setHint(Strings.Sticker.decorateHint)
            panel.addArrangedSubview(toolRow)
            setNext(Strings.Sticker.next, symbol: "chevron.right")
            showCoachOnce()
        case .draw:
            titleLabel.text = Strings.Sticker.drawing
            setHint(Strings.Sticker.drawHint)
            panel.addArrangedSubview(colorRow)
            panel.addArrangedSubview(sizeRow)
            setNext(Strings.Common.done, symbol: nil)
        }
        applyInk()
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
    }

    private func setNext(_ title: String, symbol: String?) {
        nextButton.configuration?.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        nextButton.configuration?.image = symbol.flatMap { Self.symbol($0, size: 15) }
    }

    private func next() {
        switch stage {
        case .shape: show(.decorate)
        case .fix: refreshPhoto(outline: true); show(.shape)
        case .decorate: finish()
        case .draw: show(.decorate)
        }
    }

    private func back() {
        switch stage {
        case .shape: cancel()
        case .fix, .decorate: show(.shape)
        case .draw: show(.decorate)
        }
    }

    private func updateShapeHint() {
        guard stage == .shape else { return }
        switch subject {
        case .working: setHint(Strings.Sticker.finding)
        case .found: setHint(shape == .object ? (video ? Strings.Sticker.videoFound : Strings.Sticker.found) : Strings.Sticker.objectOffered)
        case .none: setHint(video ? Strings.Sticker.videoPickShape : Strings.Sticker.pickShapeHint)
        }
    }

    /// A new hint may take another line: the layout follows.
    private func setHint(_ text: String) {
        hint.text = text
        view.setNeedsLayout()
    }

    private func brushHint() {
        setHint(brushSwitch.selectedSegmentIndex == 0 ? Strings.Sticker.eraseHint : Strings.Sticker.restoreHint)
    }

    // MARK: Controls

    private lazy var shapeRow: UIStackView = {
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 10
        for item in Shape.allCases {
            let tile = StickerKit.tile(item.title, symbol: item.symbol)
            tile.addAction(UIAction { [weak self] _ in self?.choose(item) }, for: .touchUpInside)
            shapeTiles[item] = tile
            StickerKit.select(tile, item == shape)
            row.addArrangedSubview(tile)
        }
        objectSpinner.color = .white
        objectSpinner.hidesWhenStopped = true
        objectSpinner.translatesAutoresizingMaskIntoConstraints = false
        if let object = shapeTiles[.object] {
            object.addSubview(objectSpinner)
            NSLayoutConstraint.activate([objectSpinner.centerXAnchor.constraint(equalTo: object.centerXAnchor),
                                         objectSpinner.topAnchor.constraint(equalTo: object.topAnchor, constant: 18)])
        }
        row.heightAnchor.constraint(equalToConstant: 86).isActive = true
        return row
    }()

    private lazy var toolRow: UIStackView = {
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 10
        let text = StickerKit.tile(Strings.Story.text, symbol: "textformat")
        text.addAction(UIAction { [weak self] _ in self?.editText(nil) }, for: .touchUpInside)
        let emoji = StickerKit.tile(Strings.Story.emoji, symbol: "face.smiling")
        emoji.addAction(UIAction { [weak self] _ in self?.pickEmoji() }, for: .touchUpInside)
        let draw = StickerKit.tile(Strings.Sticker.drawing, symbol: "scribble.variable")
        draw.addAction(UIAction { [weak self] _ in self?.show(.draw) }, for: .touchUpInside)
        let edge = StickerKit.tile(Strings.Sticker.outline, symbol: "circle.circle")
        edge.addAction(UIAction { [weak self] _ in self?.toggleOutline() }, for: .touchUpInside)
        outlineTile = edge
        StickerKit.select(edge, outlineOn)
        for tile in [text, emoji, draw, edge] { row.addArrangedSubview(tile) }
        row.heightAnchor.constraint(equalToConstant: 86).isActive = true
        return row
    }()

    private lazy var sizeRow: UIStackView = {
        let small = UIImageView(image: UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 7)))
        let large = UIImageView(image: UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)))
        for v in [small, large] { v.tintColor = .white; v.setContentHuggingPriority(.required, for: .horizontal) }
        let row = UIStackView(arrangedSubviews: [small, sizeSlider, large])
        row.spacing = 12
        row.alignment = .center
        row.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return row
    }()

    private func buildControls() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "scissors", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        config.imagePadding = 8
        config.attributedTitle = AttributedString(Strings.Sticker.touchUpManually, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 16, weight: .semibold)]))
        config.baseForegroundColor = UIColor(red: 0.55, green: 0.73, blue: 1, alpha: 1)
        fixButton.configuration = config
        fixButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        fixButton.addAction(UIAction { [weak self] _ in self?.show(.fix) }, for: .touchUpInside)

        brushSwitch.selectedSegmentIndex = 0
        brushSwitch.selectedSegmentTintColor = StickerKit.accent
        brushSwitch.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 15, weight: .semibold)], for: .normal)
        brushSwitch.setTitleTextAttributes([.foregroundColor: UIColor.pairxOnAccentFill, .font: UIFont.systemFont(ofSize: 15, weight: .semibold)], for: .selected)
        brushSwitch.heightAnchor.constraint(equalToConstant: 40).isActive = true
        brushSwitch.addAction(UIAction { [weak self] _ in self?.brushHint() }, for: .valueChanged)

        sizeSlider.minimumValue = 8; sizeSlider.maximumValue = 70; sizeSlider.value = 30
        sizeSlider.minimumTrackTintColor = StickerKit.accent
        sizeSlider.accessibilityLabel = Strings.Sticker.brushSize
        sizeSlider.addAction(UIAction { [weak self] _ in self?.previewBrush() }, for: .valueChanged)
        sizeSlider.addAction(UIAction { [weak self] _ in
            UIView.animate(withDuration: 0.25, delay: 0.4) { self?.brushRing.alpha = 0 } completion: { _ in self?.brushRing.isHidden = true; self?.brushRing.alpha = 1 }
        }, for: [.touchUpInside, .touchUpOutside])

        colorRow.axis = .horizontal
        colorRow.distribution = .equalSpacing
        for (index, color) in StickerText.colors.enumerated() {
            let dot = UIButton(type: .custom)
            dot.backgroundColor = color
            dot.layer.cornerRadius = 16
            dot.layer.borderColor = UIColor.white.cgColor
            dot.layer.borderWidth = index == 0 ? 3 : 1
            dot.widthAnchor.constraint(equalToConstant: 32).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 32).isActive = true
            dot.accessibilityLabel = Strings.Story.colorNumber(index + 1)
            dot.addAction(UIAction { [weak self, weak dot] _ in
                guard let self, let dot else { return }
                self.drawColor = color
                self.colorRow.arrangedSubviews.forEach { $0.layer.borderWidth = 1 }
                dot.layer.borderWidth = 3
                self.applyInk()
            }, for: .touchUpInside)
            colorRow.addArrangedSubview(dot)
        }
        colorRow.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    private func applyInk() {
        drawing.tool = PKInkingTool(.marker, color: drawColor, width: CGFloat(sizeSlider.value) * 0.5)
    }

    /// The brush's size, shown on the sticker while the slider moves.
    private func previewBrush() {
        let size = CGFloat(sizeSlider.value)
        brushRing.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        brushRing.layer.cornerRadius = size / 2
        brushRing.center = CGPoint(x: canvas.frame.midX, y: canvas.frame.midY)
        brushRing.isHidden = false
        applyInk()
    }

    // MARK: Shapes and cutout

    private func cutOut() {
        objectSpinner.startAnimating()
        shapeTiles[.object]?.configuration?.image = nil
        shapeTiles[.object]?.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            let found = await StickerCutout.subject(of: self.mask.photo)
            self.objectSpinner.stopAnimating()
            self.shapeTiles[.object]?.configuration?.image = Self.symbol(Shape.object.symbol, size: 24, weight: .medium)
            if let found {
                self.subject = .found(found)
                self.shapeTiles[.object]?.isEnabled = true
                // Found, offered: «Объект» lights up, the photo stays whole until the person taps it.
            } else {
                self.subject = .none
                self.shapeTiles[.object]?.alpha = 0.35
                self.shapeTiles[.object]?.accessibilityHint = Strings.Sticker.noObject
            }
            self.updateShapeHint()
        }
    }

    private func choose(_ next: Shape) {
        guard next != shape else { return }
        chosenByHand = true
        UISelectionFeedbackGenerator().selectionChanged()
        apply(next, record: true)
    }

    private func apply(_ next: Shape, record: Bool) {
        if case .object = next, case .found = subject {} else if next == .object { return }
        if record, let before = mask.snapshot { steps.append(.reshape(before, shape, photoBox.center, photoBox.transform)) }
        shape = next
        switch next {
        case .object: if case .found(let found) = subject { mask.restore(found) }
        case .circle: mask.fill(.circle)
        case .rounded: mask.fill(.rounded)
        case .whole: mask.fill(.whole)
        }
        for (item, tile) in shapeTiles { StickerKit.select(tile, item == next) }
        refreshPhoto(outline: true)
        frameContent(animated: placed)
        updateShapeHint()
    }

    private func refreshPhoto(outline: Bool) {
        rendered = mask.render()
        photoView.image = rendered
        guard outline else { return }
        outlineTask?.cancel()
        guard outlineOn, let rendered else { outlineView.image = nil; return }
        let radius = outlineRadius
        outlineTask = Task { [weak self] in
            let edge = await Task.detached(priority: .userInitiated) { StickerCutout.outline(of: rendered, radius: radius) }.value
            guard let self, !Task.isCancelled else { return }
            self.outlineView.image = edge
        }
    }

    private func toggleOutline() {
        steps.append(.outline(outlineOn))
        outlineOn.toggle()
        if let outlineTile { StickerKit.select(outlineTile, outlineOn) }
        refreshPhoto(outline: true)
        // The whole photo makes room for its edge, and takes it back.
        if shape == .whole { frameContent(animated: true) }
    }

    // MARK: Gestures

    private func installGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let rotation = UIRotationGestureRecognizer(target: self, action: #selector(rotated(_:)))
        let brush = UIPanGestureRecognizer(target: self, action: #selector(brushed(_:)))
        brush.maximumNumberOfTouches = 1
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        for g in [pan, pinch, rotation, brush, tap, double] as [UIGestureRecognizer] { g.delegate = self; canvas.addGestureRecognizer(g) }
        pan.name = "move"; brush.name = "brush"
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if stage == .draw { return false }
        switch gesture.name {
        case "move": return stage != .fix
        case "brush": return stage == .fix
        default: return true
        }
    }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        a.name != "brush" && b.name != "brush"
    }

    private func item(at gesture: UIGestureRecognizer) -> UIView? {
        let point = gesture.location(in: overlays)
        return overlays.subviews.reversed().first { $0.frame.insetBy(dx: -12, dy: -12).contains(point) }
    }

    /// The view a gesture moves: an item under the fingers (it gets picked), else the photo.
    private func begin(_ gesture: UIGestureRecognizer) {
        activeGestures += 1
        guard target == nil else { return }
        if stage != .fix, let item = item(at: gesture) { target = item; selected = item } else { target = photoBox }
        if let target { steps.append(.place(target, target.center, target.transform)) }
        coachAway()
    }

    private func end(_ gesture: UIGestureRecognizer) {
        activeGestures = max(0, activeGestures - 1)
        if activeGestures == 0 { target = nil }
        layoutSelection()
    }

    @objc private func moved(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began: begin(gesture)
        case .changed:
            guard let target else { return }
            let t = gesture.translation(in: canvas)
            target.center = CGPoint(x: target.center.x + t.x, y: target.center.y + t.y)
            gesture.setTranslation(.zero, in: canvas)
            layoutSelection()
        default: end(gesture)
        }
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began: begin(gesture)
        case .changed:
            guard let target else { return }
            let scale = max(0.15, min(10, scaleOf(target) * gesture.scale)) / scaleOf(target)
            target.transform = target.transform.scaledBy(x: scale, y: scale)
            gesture.scale = 1
            layoutSelection()
        default: end(gesture)
        }
    }

    @objc private func rotated(_ gesture: UIRotationGestureRecognizer) {
        switch gesture.state {
        case .began: begin(gesture)
        case .changed:
            target?.transform = target?.transform.rotated(by: gesture.rotation) ?? .identity
            gesture.rotation = 0
            layoutSelection()
        default: end(gesture)
        }
    }

    private func scaleOf(_ view: UIView) -> CGFloat { sqrt(view.transform.a * view.transform.a + view.transform.c * view.transform.c) }

    /// A point under the finger in the photo's pixels.
    private func photoPoint(_ gesture: UIGestureRecognizer) -> CGPoint {
        let p = gesture.location(in: photoView)
        let k = CGFloat(mask.width) / photoView.bounds.width
        return CGPoint(x: p.x * k, y: p.y * k)
    }

    @objc private func brushed(_ gesture: UIPanGestureRecognizer) {
        let size = CGFloat(sizeSlider.value)
        brushRing.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        brushRing.layer.cornerRadius = size / 2
        brushRing.center = gesture.location(in: view)
        let width = size / scaleOf(photoBox) * CGFloat(mask.width) / photoView.bounds.width
        let keep = brushSwitch.selectedSegmentIndex == 1
        switch gesture.state {
        case .began:
            if let before = mask.snapshot { steps.append(.mask(before)) }
            chosenByHand = true
            brushRing.isHidden = false
            let point = photoPoint(gesture)
            mask.paint(from: point, to: point, width: width, keep: keep)
            lastPoint = point
            refreshPhoto(outline: false)
        case .changed:
            let point = photoPoint(gesture)
            mask.paint(from: lastPoint ?? point, to: point, width: width, keep: keep)
            lastPoint = point
            refreshPhoto(outline: false)
        default:
            brushRing.isHidden = true
            lastPoint = nil
            refreshPhoto(outline: true)
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard stage == .decorate || stage == .shape else { return }
        let picked = item(at: gesture)
        if picked != nil { UISelectionFeedbackGenerator().selectionChanged() }
        selected = picked
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if let text = item(at: gesture) as? StickerTextView { editText(text) }
    }

    /// The picked item's dashed frame and its «×».
    private func layoutSelection() {
        guard isViewLoaded else { return }
        guard let selected, selected.superview === overlays, stage != .fix, stage != .draw else {
            selectionFrame.path = nil
            removeBadge.isHidden = true
            return
        }
        let frame = overlays.convert(selected.frame, to: chrome).insetBy(dx: -8, dy: -8)
        selectionFrame.path = UIBezierPath(roundedRect: frame, cornerRadius: 10).cgPath
        removeBadge.isHidden = false
        removeBadge.frame = CGRect(x: frame.minX - 15, y: frame.minY - 15, width: 30, height: 30)
    }

    private func removeSelected() {
        guard let item = selected, let index = overlays.subviews.firstIndex(of: item) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        item.removeFromSuperview()
        steps.append(.removed(item, index))
        selected = nil
    }

    // MARK: Coach

    private func showCoachOnce() {
        guard !UserDefaults.standard.bool(forKey: Self.coachKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.coachKey)
        UIView.animate(withDuration: 0.3) { self.coach.alpha = 1 }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self?.coachAway()
        }
    }

    private func coachAway() {
        guard coach.alpha > 0 else { return }
        UIView.animate(withDuration: 0.3) { self.coach.alpha = 0 }
    }

    // MARK: Drawing

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        // Told of a drawing given back by «Отменить» too, at times after it was: that is no new step.
        guard !restoringDrawing, canvasView.drawing != lastDrawing else { return }
        steps.append(.drawing(lastDrawing))
        lastDrawing = canvasView.drawing
    }

    // MARK: Text and emoji

    private func editText(_ existing: StickerTextView?) {
        let start = existing?.value ?? StickerText(string: "", color: 0, style: .outline)
        let sheet = UIHostingController(rootView: AnyView(EmptyView()))
        sheet.rootView = AnyView(StickerTextSheet(value: start) { [weak self, weak sheet] result in
            sheet?.dismiss(animated: true)
            guard let self, let result, !result.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if let existing {
                self.steps.append(.text(existing, existing.value))
                existing.value = result
                self.layoutSelection()
            } else {
                self.add(StickerTextView(value: result))
            }
        }.environment(\.colorScheme, .dark))
        sheet.overrideUserInterfaceStyle = .dark
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func pickEmoji() {
        let sheet = EmojiReactionPicker.sheet(mine: [], dark: true, title: Strings.Story.emoji) { [weak self] emoji in
            let label = UILabel()
            label.text = emoji
            label.font = .systemFont(ofSize: 72)
            label.sizeToFit()
            label.isAccessibilityElement = true
            label.accessibilityLabel = emoji
            self?.add(label)
        }
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func add(_ item: UIView) {
        // Each new item a little lower than the last, so they never hide one another.
        let offset = CGFloat(overlays.subviews.count % 4) * 22
        item.center = CGPoint(x: overlays.bounds.midX, y: overlays.bounds.height * 0.68 + offset)
        item.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        overlays.addSubview(item)
        steps.append(.added(item))
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.4) { item.transform = .identity } completion: { _ in
            self.selected = item
        }
    }

    // MARK: Undo, cancel, finish

    private func undo() {
        guard let step = steps.popLast() else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        switch step {
        case .reshape(let image, let previous, let center, let transform):
            mask.restore(image); shape = previous
            for (item, tile) in shapeTiles { StickerKit.select(tile, item == previous) }
            refreshPhoto(outline: true)
            UIView.animate(withDuration: 0.25) { self.photoBox.center = center; self.photoBox.transform = transform }
            updateShapeHint()
        case .mask(let image): mask.restore(image); refreshPhoto(outline: true)
        case .place(let view, let center, let transform):
            UIView.animate(withDuration: 0.2) { view.center = center; view.transform = transform }
        case .drawing(let previous):
            restoringDrawing = true
            drawing.drawing = previous
            lastDrawing = previous
            restoringDrawing = false
        case .added(let view): view.removeFromSuperview(); if selected === view { selected = nil }
        case .removed(let view, let index): overlays.insertSubview(view, at: min(index, overlays.subviews.count))
        case .outline(let on):
            outlineOn = on
            if let outlineTile { StickerKit.select(outlineTile, on) }
            refreshPhoto(outline: true)
            if shape == .whole { frameContent(animated: true) }
        case .text(let view, let value): view.value = value
        }
        layoutSelection()
    }

    private func cancel() {
        guard !steps.isEmpty || chosenByHand else { onCancel?(); return }
        let sheet = UIAlertController(title: Strings.Common.leaveUnsavedQuestion, message: Strings.Sticker.wontSave, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.Common.leave, style: .destructive) { [weak self] _ in self?.onCancel?() })
        sheet.addAction(UIAlertAction(title: Strings.Common.stay, style: .cancel))
        sheet.popoverPresentationController?.sourceView = backButton
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func finish() {
        selected = nil
        outlineTask?.cancel()
        // The edge is drawn now in full, so the sticker never goes out without it.
        if outlineOn, let rendered { outlineView.image = StickerCutout.outline(of: rendered, radius: outlineRadius) }
        let side = canvas.bounds.width
        guard side > 0 else { return }
        let radius = canvas.layer.cornerRadius
        canvas.layer.cornerRadius = 0
        defer { canvas.layer.cornerRadius = radius }
        let image: (CGFloat) -> UIImage = { [canvas] px in
            let format = UIGraphicsImageRendererFormat(); format.scale = px / side; format.opaque = false
            return UIGraphicsImageRenderer(bounds: canvas.bounds, format: format).image { _ in canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true) }
        }
        let preview = image(256)
        guard !Self.isEmpty(preview) else {
            setHint(Strings.Sticker.empty)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        if video {
            // The decorations alone, and the way from a frame's pixels to the sticker's 512.
            photoBox.isHidden = true
            let overlay = image(512).cgImage
            photoBox.isHidden = false
            let k = photoBox.bounds.width / CGFloat(mask.width)
            let place = CGAffineTransform(scaleX: k, y: k)
                .concatenating(CGAffineTransform(translationX: -photoBox.bounds.width / 2, y: -photoBox.bounds.height / 2))
                .concatenating(photoBox.transform)
                .concatenating(CGAffineTransform(translationX: photoBox.center.x, y: photoBox.center.y))
                .concatenating(CGAffineTransform(scaleX: 512 / side, y: 512 / side))
            let layout = StickerVideoLayout(object: shape == .object, mask: shape == .object ? nil : mask.snapshot, outline: outlineOn,
                                            outlineRadius: outlineRadius, photoSize: CGSize(width: mask.width, height: mask.height),
                                            place: place, overlay: overlay)
            onVideoDone?(layout, preview)
            return
        }
        guard let png = StickerCutout.png(image) else { setHint(Strings.Sticker.tooBig); return }
        onDone?(png, preview)
    }

    /// Nothing left to see: every pixel transparent.
    private static func isEmpty(_ image: UIImage) -> Bool {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = image.cgImage, let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        return !stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 8 }
    }

    private static func symbol(_ name: String, size: CGFloat = 17, weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    /// The transparent background's squares.
    private static func checkerTile() -> UIImage {
        let side: CGFloat = 12
        return UIGraphicsImageRenderer(size: CGSize(width: side * 2, height: side * 2)).image { context in
            UIColor(white: 0.13, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: side * 2, height: side * 2))
            UIColor(white: 0.18, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side)); context.fill(CGRect(x: side, y: side, width: side, height: side))
        }
    }
}

/// Over the sticker: only its own buttons take touches; the rest go to the sticker under it.
final class PassThroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
