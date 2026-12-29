import UIKit

/// The layer over the picture: it draws the drawing, the text and the stickers live, and takes the fingers of the tool
/// in use — brush strokes in «Рисование»; moving, turning and resizing text and stickers (and dropping them on the bin)
/// in «Текст и стикеры»; the curve's points and the blur's circle or band in «Настройки».
final class MediaOverlayCanvas: UIView, UIGestureRecognizerDelegate {
    weak var editor: MediaEditorController?
    var mode: MediaEditorController.Tab = .crop { didSet { setNeedsDisplay() } }
    var adjustTool: MediaAdjustPanel.Tool? { didSet { setNeedsDisplay() } }
    var selected: UUID? { didSet { if selected != oldValue { setNeedsDisplay(); editor?.textPanel.update() } } }
    /// The text being typed is drawn by the text field, not here.
    var editing: UUID? { didSet { setNeedsDisplay() } }

    // The brush.
    var brush: MediaStroke.Tool = .pen
    var colour: MediaColor = MediaColor.palette[2]
    var width: Double = 0.012
    private var stroke: MediaStroke?

    private var moving: (id: UUID, start: MediaEntity)?
    private var curvePoint: Int?
    private var blurStart: MediaBlur?
    private let bin = UIImageView(image: UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)))
    private var overBin = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isMultipleTouchEnabled = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        let rotation = UIRotationGestureRecognizer(target: self, action: #selector(rotate(_:)))
        rotation.delegate = self
        addGestureRecognizer(rotation)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
        bin.tintColor = .white
        bin.contentMode = .center
        bin.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        bin.layer.cornerRadius = 26
        bin.alpha = 0
        bin.isAccessibilityElement = true
        bin.accessibilityLabel = Strings.Editor.dragToDelete
        addSubview(bin)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        bin.frame = CGRect(x: bounds.midX - 26, y: bounds.maxY - 64, width: 52, height: 52)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(g is UILongPressGestureRecognizer || other is UILongPressGestureRecognizer)
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        // A brush draws by the touches themselves; the gestures belong to the other tools.
        if mode == .draw { return false }
        if gesture is UILongPressGestureRecognizer { return mode == .adjust && adjustTool != .curves && adjustTool != .blur }
        return true
    }

    private var frameRect: CGRect { editor?.frameRect ?? bounds }
    private func normalized(_ point: CGPoint) -> CGPoint {
        let frame = frameRect
        return CGPoint(x: (point.x - frame.minX) / max(frame.width, 1), y: (point.y - frame.minY) / max(frame.height, 1))
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let editor, let context = UIGraphicsGetCurrentContext() else { return }
        let picture = editor.pictureRect
        let frame = frameRect
        var overlay = editor.edit.overlay
        if let stroke { overlay.strokes.append(stroke) }
        context.saveGState()
        context.clip(to: picture)
        MediaOverlayRenderer.draw(overlay, in: context, frame: frame, skipping: editing.map { [$0] } ?? [])
        context.restoreGState()
        if mode == .text, let id = selected, let entity = overlay.entities.first(where: { $0.id == id }), id != editing {
            outline(entity, in: context, frame: frame)
        }
        if mode == .adjust, adjustTool == .curves { drawCurve(in: context, picture: picture) }
        if mode == .adjust, adjustTool == .blur { drawBlurGuide(in: context, picture: picture) }
    }

    private func outline(_ entity: MediaEntity, in context: CGContext, frame: CGRect) {
        let box = MediaOverlayRenderer.size(entity, frame: frame)
        let centre = MediaOverlayRenderer.point(entity.center, frame)
        context.saveGState()
        context.translateBy(x: centre.x, y: centre.y)
        context.rotate(by: CGFloat(entity.rotation))
        let rect = CGRect(x: -box.width / 2 - 6, y: -box.height / 2 - 6, width: box.width + 12, height: box.height + 12)
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [6, 4])
        context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 8).cgPath)
        context.strokePath()
        context.restoreGState()
    }

    /// Where the curve's five points are on the screen.
    private func curvePoints(_ picture: CGRect) -> [CGPoint] {
        let curve = editor?.edit.adjustments.curve ?? MediaAdjustments.straightCurve
        let area = picture.insetBy(dx: 16, dy: 16)
        return curve.enumerated().map { index, y in
            CGPoint(x: area.minX + area.width * CGFloat(index) / 4, y: area.maxY - area.height * CGFloat(y))
        }
    }

    private func drawCurve(in context: CGContext, picture: CGRect) {
        let area = picture.insetBy(dx: 16, dy: 16)
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.25).cgColor)
        context.setLineWidth(1)
        for step in 1..<4 {
            let x = area.minX + area.width * CGFloat(step) / 4, y = area.minY + area.height * CGFloat(step) / 4
            context.move(to: CGPoint(x: x, y: area.minY)); context.addLine(to: CGPoint(x: x, y: area.maxY))
            context.move(to: CGPoint(x: area.minX, y: y)); context.addLine(to: CGPoint(x: area.maxX, y: y))
        }
        context.strokePath()
        let points = curvePoints(picture)
        let path = UIBezierPath()
        path.move(to: points[0])
        for index in 1..<points.count {
            let previous = points[index - 1], point = points[index]
            path.addCurve(to: point, controlPoint1: CGPoint(x: (previous.x + point.x) / 2, y: previous.y), controlPoint2: CGPoint(x: (previous.x + point.x) / 2, y: point.y))
        }
        context.setShadow(offset: .zero, blur: 3, color: UIColor.black.withAlphaComponent(0.6).cgColor)
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(2)
        context.addPath(path.cgPath)
        context.strokePath()
        context.setFillColor(UIColor.white.cgColor)
        for point in points { context.fillEllipse(in: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14)) }
    }

    private func drawBlurGuide(in context: CGContext, picture: CGRect) {
        guard let blur = editor?.edit.adjustments.blur, blur.mode != .off else { return }
        // The guide lies on the picture shown, whose fractions the blur is set in.
        let side = min(picture.width, picture.height)
        let centre = CGPoint(x: picture.minX + blur.center.x * picture.width, y: picture.minY + blur.center.y * picture.height)
        let inner = CGFloat(blur.size) * side, outer = inner * 1.7 + side * 0.04
        context.setShadow(offset: .zero, blur: 3, color: UIColor.black.withAlphaComponent(0.6).cgColor)
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(1.5)
        if blur.mode == .radial {
            context.strokeEllipse(in: CGRect(x: centre.x - inner, y: centre.y - inner, width: inner * 2, height: inner * 2))
            context.setLineDash(phase: 0, lengths: [5, 5])
            context.strokeEllipse(in: CGRect(x: centre.x - outer, y: centre.y - outer, width: outer * 2, height: outer * 2))
        } else {
            context.saveGState()
            context.translateBy(x: centre.x, y: centre.y)
            context.rotate(by: CGFloat(blur.angle))
            let length = hypot(picture.width, picture.height)
            for (offset, dashed) in [(inner, false), (-inner, false), (outer, true), (-outer, true)] {
                context.setLineDash(phase: 0, lengths: dashed ? [5, 5] : [])
                context.move(to: CGPoint(x: -length, y: offset)); context.addLine(to: CGPoint(x: length, y: offset))
                context.strokePath()
            }
            context.restoreGState()
        }
        context.setLineDash(phase: 0, lengths: [])
        context.setFillColor(UIColor.white.cgColor)
        context.fillEllipse(in: CGRect(x: centre.x - 6, y: centre.y - 6, width: 12, height: 12))
    }

    // MARK: Brushes

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard mode == .draw, event?.allTouches?.count == 1, let touch = touches.first else { return super.touchesBegan(touches, with: event) }
        stroke = MediaStroke(tool: brush, color: colour, width: width, points: [normalized(touch.location(in: self))])
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard mode == .draw, stroke != nil, let touch = touches.first else { return super.touchesMoved(touches, with: event) }
        // The touches between frames too, for a smooth line at speed.
        for sample in event?.coalescedTouches(for: touch) ?? [touch] { stroke?.points.append(normalized(sample.location(in: self))) }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard mode == .draw, var line = stroke, let editor else { return super.touchesEnded(touches, with: event) }
        stroke = nil
        let frame = frameRect
        line.points = MediaStroke.thinned(line.points, spacing: 1.5 / Double(max(frame.width, 1)))
        var next = editor.edit
        next.overlay.strokes.append(line)
        editor.commit(next)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard mode == .draw else { return super.touchesCancelled(touches, with: event) }
        stroke = nil
        setNeedsDisplay()
    }

    // MARK: Gestures

    /// The topmost entity under the point.
    private func entity(at point: CGPoint) -> MediaEntity? {
        guard let entities = editor?.edit.overlay.entities else { return nil }
        return entities.reversed().first { MediaOverlayRenderer.hit($0, at: point, frame: frameRect) }
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        guard let editor else { return }
        let point = gesture.location(in: self)
        if mode == .text {
            if let hit = entity(at: point) {
                if hit.id == selected, hit.text != nil { editor.textPanel.edit(hit) } else { selected = hit.id; UISelectionFeedbackGenerator().selectionChanged() }
            } else { selected = nil }
        }
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        guard let editor else { return }
        let point = gesture.location(in: self)
        switch mode {
        case .text: panEntity(gesture, point: point)
        case .adjust where adjustTool == .curves: panCurve(gesture, point: point)
        case .adjust where adjustTool == .blur:
            let picture = editor.pictureRect
            switch gesture.state {
            case .began: blurStart = editor.edit.adjustments.blur
            case .changed:
                guard var blur = blurStart else { return }
                let moved = gesture.translation(in: self)
                blur.center = CGPoint(x: min(1, max(0, blurStart!.center.x + moved.x / picture.width)), y: min(1, max(0, blurStart!.center.y + moved.y / picture.height)))
                var next = editor.edit; next.adjustments.blur = blur
                editor.preview(next)
            case .ended, .cancelled: blurStart = nil; editor.commit()
            default: break
            }
        default: break
        }
    }

    private func panEntity(_ gesture: UIPanGestureRecognizer, point: CGPoint) {
        guard let editor else { return }
        switch gesture.state {
        case .began:
            guard let hit = entity(at: point) ?? selectedEntity else { moving = nil; return }
            selected = hit.id
            moving = (hit.id, hit)
            UIView.animate(withDuration: 0.2) { self.bin.alpha = 1 }
        case .changed:
            guard let moving else { return }
            let frame = frameRect
            let moved = gesture.translation(in: self)
            var entity = current(moving.id) ?? moving.start
            entity.center = CGPoint(x: moving.start.center.x + moved.x / frame.width, y: moving.start.center.y + moved.y / frame.height)
            editor.preview(with(entity))
            let over = bin.frame.insetBy(dx: -16, dy: -16).contains(point)
            if over != overBin {
                overBin = over
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                UIView.animate(withDuration: 0.15) {
                    self.bin.transform = over ? CGAffineTransform(scaleX: 1.25, y: 1.25) : .identity
                    self.bin.backgroundColor = over ? UIColor.systemRed : UIColor.black.withAlphaComponent(0.5)
                }
            }
        case .ended, .cancelled:
            guard let moving else { return }
            self.moving = nil
            UIView.animate(withDuration: 0.2) { self.bin.alpha = 0; self.bin.transform = .identity; self.bin.backgroundColor = UIColor.black.withAlphaComponent(0.5) }
            if overBin {
                overBin = false
                selected = nil
                editor.commit(editor.edit.replacing(moving.id, with: nil))
            } else { editor.commit() }
        default: break
        }
    }

    private var selectedEntity: MediaEntity? { selected.flatMap(current) }
    private func current(_ id: UUID) -> MediaEntity? { editor?.edit.overlay.entities.first { $0.id == id } }
    private func with(_ entity: MediaEntity) -> MediaEdit {
        var next = editor!.edit
        next.overlay = next.overlay.replacing(entity.id, with: entity)
        return next
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        guard let editor else { return }
        if mode == .adjust, adjustTool == .blur {
            switch gesture.state {
            case .began: blurStart = editor.edit.adjustments.blur
            case .changed:
                guard var blur = blurStart else { return }
                blur.size = min(0.8, max(0.04, blurStart!.size * Double(gesture.scale)))
                var next = editor.edit; next.adjustments.blur = blur
                editor.preview(next)
            case .ended, .cancelled: blurStart = nil; editor.commit()
            default: break
            }
            return
        }
        guard mode == .text, let id = selected ?? entity(at: gesture.location(in: self))?.id, var entity = current(id) else { return }
        switch gesture.state {
        case .began:
            selected = id
        case .changed:
            entity.size = min(MediaEntity.sizes.upperBound, max(MediaEntity.sizes.lowerBound, entity.size * Double(gesture.scale)))
            gesture.scale = 1
            editor.preview(with(entity))
        case .ended, .cancelled:
            if moving == nil { editor.commit() }
        default: break
        }
    }

    @objc private func rotate(_ gesture: UIRotationGestureRecognizer) {
        guard let editor else { return }
        if mode == .adjust, adjustTool == .blur {
            switch gesture.state {
            case .changed:
                var next = editor.edit
                next.adjustments.blur.angle += Double(gesture.rotation)
                gesture.rotation = 0
                editor.preview(next)
            case .ended, .cancelled: editor.commit()
            default: break
            }
            return
        }
        guard mode == .text, let id = selected, var entity = current(id) else { return }
        switch gesture.state {
        case .changed:
            entity.rotation += Double(gesture.rotation)
            // A catch at upright.
            let snapped = (entity.rotation / (.pi / 2)).rounded() * (.pi / 2)
            if abs(entity.rotation - snapped) < 0.04 { entity.rotation = snapped }
            gesture.rotation = 0
            editor.preview(with(entity))
        case .ended, .cancelled:
            if moving == nil { editor.commit() }
        default: break
        }
    }

    private func panCurve(_ gesture: UIPanGestureRecognizer, point: CGPoint) {
        guard let editor else { return }
        let picture = editor.pictureRect
        let area = picture.insetBy(dx: 16, dy: 16)
        switch gesture.state {
        case .began:
            let points = curvePoints(picture)
            curvePoint = points.indices.min { abs(points[$0].x - point.x) < abs(points[$1].x - point.x) }
        case .changed:
            guard let index = curvePoint, area.height > 0 else { return }
            var next = editor.edit
            next.adjustments.curve[index] = Double(min(1, max(0, (area.maxY - point.y) / area.height)))
            editor.preview(next)
        case .ended, .cancelled:
            curvePoint = nil
            editor.commit()
        default: break
        }
    }
}

// MARK: - Drawing panel

/// «Рисование»: the brushes, the colours and the line's width.
final class MediaDrawPanel: UIView {
    private unowned let editor: MediaEditorController
    private var buttons: [(UIButton, MediaStroke.Tool)] = []
    private let palette = MediaPaletteView(custom: true)
    private let size = MediaValueSlider()
    /// Each brush keeps its own width.
    private var widths: [MediaStroke.Tool: Double] = [.pen: 0.012, .marker: 0.022, .neon: 0.014, .arrow: 0.012, .eraser: 0.035]
    private static let widthRange = 0.004...0.07

    init(editor: MediaEditorController) {
        self.editor = editor
        super.init(frame: .zero)
        let tools: [(MediaStroke.Tool, String, String)] = [
            (.pen, "pencil.tip", Strings.Editor.pen), (.marker, "highlighter", Strings.Editor.marker),
            (.neon, "wand.and.rays", Strings.Editor.neon), (.arrow, "arrow.up.right", Strings.Editor.arrow),
            (.eraser, "eraser", Strings.Editor.eraser),
        ]
        let row = UIStackView()
        row.distribution = .equalSpacing
        for (tool, symbol, label) in tools {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium))
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.choose(tool) })
            button.accessibilityLabel = label
            button.widthAnchor.constraint(equalToConstant: 48).isActive = true
            button.heightAnchor.constraint(equalToConstant: 40).isActive = true
            row.addArrangedSubview(button)
            buttons.append((button, tool))
        }
        palette.selected = editor.overlayView.colour
        palette.onPick = { [weak self] colour in
            guard let self, let colour else { return }
            self.editor.overlayView.colour = colour
            if self.editor.overlayView.brush == .eraser { self.choose(.pen) }
        }
        size.onChange = { [weak self] value, _ in
            guard let self else { return }
            let range = Self.widthRange
            let width = range.lowerBound + value * (range.upperBound - range.lowerBound)
            self.widths[self.editor.overlayView.brush] = width
            self.editor.overlayView.width = width
        }
        let column = UIStackView(arrangedSubviews: [row, palette, size])
        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            size.heightAnchor.constraint(equalToConstant: 40),
        ])
        choose(.pen)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update() {}

    private func choose(_ tool: MediaStroke.Tool) {
        UISelectionFeedbackGenerator().selectionChanged()
        editor.overlayView.brush = tool
        let width = widths[tool] ?? 0.012
        editor.overlayView.width = width
        let range = Self.widthRange
        size.configure(twoSided: false, value: (width - range.lowerBound) / (range.upperBound - range.lowerBound), title: Strings.Editor.size)
        for (button, kind) in buttons {
            button.configuration?.baseForegroundColor = kind == tool ? .pairxAccentFill : UIColor.white.withAlphaComponent(0.55)
            button.accessibilityTraits = kind == tool ? [.button, .selected] : .button
        }
    }
}

// MARK: - Text and stickers panel

/// «Текст и стикеры»: adds a text or a sticker; for the selected text, its style and colour.
final class MediaTextPanel: UIView {
    private unowned let editor: MediaEditorController
    private let palette = MediaPaletteView(custom: true)
    private let styleButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let selectionRow = UIStackView()
    private var textStyle: MediaEntity.Style = .filled
    private var textColour: MediaColor = .white

    init(editor: MediaEditorController) {
        self.editor = editor
        super.init(frame: .zero)
        func big(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> UIButton {
            var config = PairxGlass.button(fallback: UIColor(white: 0.18, alpha: 1))
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            config.imagePadding = 6
            config.baseForegroundColor = .white
            config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 16, weight: .semibold)]))
            return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        }
        let addText = big("textformat", Strings.Editor.addText) { [weak self] in self?.addText() }
        let addSticker = big("face.smiling", Strings.Editor.addSticker) { [weak self] in self?.addSticker() }
        let adds = UIStackView(arrangedSubviews: [addText, addSticker])
        adds.distribution = .fillEqually
        adds.spacing = 12
        var style = UIButton.Configuration.plain()
        style.baseForegroundColor = .white
        styleButton.configuration = style
        styleButton.addAction(UIAction { [weak self] _ in self?.cycleStyle() }, for: .touchUpInside)
        styleButton.widthAnchor.constraint(equalToConstant: 40).isActive = true
        var trash = UIButton.Configuration.plain()
        trash.image = UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        trash.baseForegroundColor = .systemRed
        deleteButton.configuration = trash
        deleteButton.accessibilityLabel = Strings.Common.delete
        deleteButton.addAction(UIAction { [weak self] _ in self?.deleteSelected() }, for: .touchUpInside)
        deleteButton.widthAnchor.constraint(equalToConstant: 40).isActive = true
        palette.onPick = { [weak self] colour in self?.recolour(colour) }
        selectionRow.addArrangedSubview(styleButton)
        selectionRow.addArrangedSubview(palette)
        selectionRow.addArrangedSubview(deleteButton)
        selectionRow.spacing = 8
        selectionRow.alignment = .center
        let column = UIStackView(arrangedSubviews: [selectionRow, adds])
        column.axis = .vertical
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            column.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            adds.heightAnchor.constraint(equalToConstant: 46),
            selectionRow.heightAnchor.constraint(equalToConstant: 40),
        ])
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var selected: MediaEntity? {
        editor.overlayView.selected.flatMap { id in editor.edit.overlay.entities.first { $0.id == id } }
    }

    func update() {
        let entity = selected
        selectionRow.alpha = entity == nil ? 0 : 1
        selectionRow.isUserInteractionEnabled = entity != nil
        if case .text(_, let style)? = entity?.kind {
            textStyle = style
            textColour = entity!.color
            styleButton.isHidden = false
            palette.isHidden = false
        } else {
            styleButton.isHidden = true
            palette.isHidden = entity != nil
        }
        palette.selected = entity?.color ?? textColour
        updateStyleIcon()
    }

    private func updateStyleIcon() {
        let (symbol, label): (String, String) = switch textStyle {
        case .plain: ("character", Strings.Editor.stylePlain)
        case .filled: ("character.textbox", Strings.Editor.styleFilled)
        case .outlined: ("textformat.alt", Strings.Editor.styleOutlined)
        }
        styleButton.configuration?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
        styleButton.accessibilityLabel = label
    }

    private func cycleStyle() {
        guard var entity = selected, case .text(let text, let style) = entity.kind else { return }
        let all = MediaEntity.Style.allCases
        let next = all[((all.firstIndex(of: style) ?? 0) + 1) % all.count]
        entity.kind = .text(text, next)
        textStyle = next
        UISelectionFeedbackGenerator().selectionChanged()
        editor.commit(editor.edit.replacing(entity.id, with: entity))
    }

    private func recolour(_ colour: MediaColor?) {
        guard let colour else { return }
        textColour = colour
        guard var entity = selected, entity.text != nil else { return }
        entity.color = colour
        editor.commit(editor.edit.replacing(entity.id, with: entity))
    }

    private func deleteSelected() {
        guard let entity = selected else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        editor.overlayView.selected = nil
        editor.commit(editor.edit.replacing(entity.id, with: nil))
    }

    // MARK: Adding

    /// A new text in the middle of the picture shown.
    private func addText() {
        let entity = MediaEntity(kind: .text("", textStyle), color: textColour, center: visibleCentre, size: 0.08)
        edit(entity)
    }

    private var visibleCentre: CGPoint {
        let crop = editor.edit.crop
        return CGPoint(x: crop.midX, y: crop.midY)
    }

    /// Typing a text, new or already there, over the dimmed picture.
    func edit(_ entity: MediaEntity) {
        guard case .text(let text, let style) = entity.kind else { return }
        editor.overlayView.editing = entity.id
        let field = MediaTextInput(text: text, style: style, colour: entity.color)
        field.onDone = { [weak self] text, style, colour in
            guard let self else { return }
            self.editor.overlayView.editing = nil
            self.textStyle = style; self.textColour = colour
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var next = entity
            next.kind = .text(trimmed, style)
            next.color = colour
            self.editor.overlayView.selected = trimmed.isEmpty ? nil : entity.id
            self.editor.commit(self.editor.edit.replacing(entity.id, with: trimmed.isEmpty ? nil : next))
        }
        field.present(over: editor.view)
    }

    private func addSticker() {
        let sheet = MediaStickerSheet()
        sheet.onPick = { [weak self] kind in
            guard let self else { return }
            Task { @MainActor in
                if case .sticker(let set, let name) = kind, let ref = StickerCatalog.sets.flatMap(\.refs).first(where: { $0.set == set && $0.name == name }) {
                    guard await MediaStickerStills.prepare(ref) else { return }
                }
                let entity = MediaEntity(kind: kind, center: self.visibleCentre, size: 0.12, rotation: 0)
                self.editor.overlayView.selected = entity.id
                self.editor.commit(self.editor.edit.replacing(entity.id, with: entity))
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        editor.present(sheet, animated: true)
    }
}

extension MediaEdit {
    func replacing(_ id: UUID, with entity: MediaEntity?) -> MediaEdit {
        var next = self
        next.overlay = overlay.replacing(id, with: entity)
        return next
    }
}

/// Typing a text: the picture dimmed, the text large in the middle in its style, its colours above the keyboard.
final class MediaTextInput: UIView, UITextViewDelegate {
    var onDone: ((String, MediaEntity.Style, MediaColor) -> Void)?
    private let field = UITextView()
    private var style: MediaEntity.Style
    private var colour: MediaColor
    private let palette = MediaPaletteView(custom: true)
    private let styleButton = UIButton(type: .system)

    init(text: String, style: MediaEntity.Style, colour: MediaColor) {
        self.style = style
        self.colour = colour
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.78)
        field.text = text
        field.backgroundColor = .clear
        field.textAlignment = .center
        field.isScrollEnabled = false
        field.textContainerInset = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        field.keyboardAppearance = .dark
        field.delegate = self
        field.tintColor = .white
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        let done = UIButton(configuration: {
            var config = UIButton.Configuration.plain()
            config.baseForegroundColor = .pairxAccentFill
            config.attributedTitle = AttributedString(Strings.Common.done, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
            return config
        }(), primaryAction: UIAction { [weak self] _ in self?.finish() })
        done.translatesAutoresizingMaskIntoConstraints = false
        addSubview(done)
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .white
        styleButton.configuration = config
        styleButton.addAction(UIAction { [weak self] _ in self?.cycle() }, for: .touchUpInside)
        palette.selected = colour
        palette.onPick = { [weak self] picked in if let picked { self?.colour = picked; self?.restyle() } }
        let row = UIStackView(arrangedSubviews: [styleButton, palette])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            done.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 6),
            done.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            // As wide as the text, as the text will be on the picture.
            field.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            field.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            field.centerXAnchor.constraint(equalTo: centerXAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 60),
            field.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -80),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -10),
            styleButton.widthAnchor.constraint(equalToConstant: 40),
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(finish)))
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    func present(over host: UIView) {
        frame = host.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        alpha = 0
        host.addSubview(self)
        UIView.animate(withDuration: 0.2) { self.alpha = 1 }
        field.becomeFirstResponder()
    }

    private func cycle() {
        let all = MediaEntity.Style.allCases
        style = all[((all.firstIndex(of: style) ?? 0) + 1) % all.count]
        UISelectionFeedbackGenerator().selectionChanged()
        restyle()
    }

    /// The text field shows the style the text will have.
    private func restyle() {
        let font = MediaOverlayRenderer.font(34)
        let ui = MediaOverlayRenderer.uiColor(colour)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()]
        field.layer.cornerRadius = 12
        switch style {
        case .plain:
            attributes[.foregroundColor] = ui
            field.backgroundColor = .clear
        case .filled:
            attributes[.foregroundColor] = colour.isLight ? UIColor.black : UIColor.white
            field.backgroundColor = ui
        case .outlined:
            attributes[.foregroundColor] = UIColor.white
            attributes[.strokeColor] = colour == .white ? UIColor.black : ui
            attributes[.strokeWidth] = -6
            field.backgroundColor = .clear
        }
        field.typingAttributes = attributes
        field.attributedText = NSAttributedString(string: field.text ?? "", attributes: attributes)
        let (symbol, label): (String, String) = switch style {
        case .plain: ("character", Strings.Editor.stylePlain)
        case .filled: ("character.textbox", Strings.Editor.styleFilled)
        case .outlined: ("textformat.alt", Strings.Editor.styleOutlined)
        }
        styleButton.configuration?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
        styleButton.accessibilityLabel = label
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        ((textView.text ?? "") as NSString).replacingCharacters(in: range, with: text).count <= 500
    }

    func textViewDidChange(_ textView: UITextView) {
        textView.invalidateIntrinsicContentSize()
        layoutIfNeeded()
    }

    @objc private func finish() {
        guard superview != nil else { return }
        field.resignFirstResponder()
        onDone?(field.text ?? "", style, colour)
        onDone = nil
        UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview() }
    }
}

/// The stickers the app carries and emoji, to lay over the picture.
final class MediaStickerSheet: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    var onPick: ((MediaEntity.Kind) -> Void)?
    private let segments = UISegmentedControl(items: [Strings.Editor.stickers, Strings.Editor.emoji])
    private var showingEmoji = false
    private let stickers = StickerCatalog.sets.flatMap(\.refs)
    private static let emoji: [String] = Array("😀😂🥹😍😎🤩🥳😭😡🤯😴🤔🙃😇🤗😱👍👎👏🙏💪🔥✨💯❤️🧡💛💚💙💜🖤🤍💔⭐️🌈☀️🌙⚡️❄️🌸🌹🍀🍕🍔🍰🎂🍿☕️🍺🎉🎁🎈🏆⚽️🏀🎮🎧📸✈️🚗🏠📍✅❌❓❗️👀👋🤝💋🐶🐱🦊🐼🐸🦄").map(String.init)
    private lazy var grid: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 8, left: 12, bottom: 24, right: 12)
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.dataSource = self
        view.delegate = self
        view.register(Cell.self, forCellWithReuseIdentifier: "cell")
        return view
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(white: 0.1, alpha: 1)
        if let sheet = sheetPresentationController { sheet.detents = [.medium(), .large()]; sheet.prefersGrabberVisible = true }
        segments.selectedSegmentIndex = stickers.isEmpty ? 1 : 0
        showingEmoji = stickers.isEmpty
        segments.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.showingEmoji = self.segments.selectedSegmentIndex == 1
            self.grid.reloadData()
        }, for: .valueChanged)
        segments.translatesAutoresizingMaskIntoConstraints = false
        grid.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segments)
        view.addSubview(grid)
        NSLayoutConstraint.activate([
            segments.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            segments.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            segments.widthAnchor.constraint(equalToConstant: 240),
            grid.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 10),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let layout = grid.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let columns: CGFloat = showingEmoji ? 7 : 4
        let side = floor((grid.bounds.width - 24 - (columns - 1) * 4) / columns)
        if side > 0, layout.itemSize.width != side { layout.itemSize = CGSize(width: side, height: side); layout.invalidateLayout() }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { showingEmoji ? Self.emoji.count : stickers.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! Cell
        if showingEmoji { cell.show(emoji: Self.emoji[indexPath.item]) } else { cell.show(sticker: stickers[indexPath.item]) }
        view.setNeedsLayout()
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // A second tap on the sheet that is going away is not a second sticker.
        guard !isBeingDismissed else { return }
        let kind: MediaEntity.Kind = showingEmoji ? .emoji(Self.emoji[indexPath.item]) : .sticker(set: stickers[indexPath.item].set, name: stickers[indexPath.item].name)
        dismiss(animated: true)
        onPick?(kind)
    }

    private final class Cell: UICollectionViewCell {
        private let label = UILabel()
        private let sticker = StickerView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 34)
            contentView.addSubview(label)
            contentView.addSubview(sticker)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() { super.layoutSubviews(); label.frame = contentView.bounds; sticker.frame = contentView.bounds.insetBy(dx: 4, dy: 4) }
        func show(emoji: String) { label.isHidden = false; sticker.isHidden = true; label.text = emoji; accessibilityLabel = emoji }
        func show(sticker ref: StickerRef) { label.isHidden = true; sticker.isHidden = false; sticker.show(ref); accessibilityLabel = ref.emoji }
    }
}
