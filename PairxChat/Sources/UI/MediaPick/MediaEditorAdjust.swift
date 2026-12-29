import UIKit

/// «Настройки»: a strip of tools, each with its value; the chosen one is set with a slider above the strip
/// (two-sided ones from the middle). «Кривые» and «Размытие» are set on the picture itself, the tints with a colour.
final class MediaAdjustPanel: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Tool: Equatable {
        case value(MediaAdjustments.Key)
        case curves, blur, shadowsTint, highlightsTint

        static let all: [Tool] = MediaAdjustments.Key.allCases.map { .value($0) } + [.curves, .blur, .shadowsTint, .highlightsTint]

        var title: String {
            switch self {
            case .value(let key):
                switch key {
                case .enhance: return Strings.Editor.enhance
                case .exposure: return Strings.Editor.exposure
                case .brightness: return Strings.Editor.brightness
                case .contrast: return Strings.Editor.contrast
                case .saturation: return Strings.Editor.saturation
                case .warmth: return Strings.Editor.warmth
                case .fade: return Strings.Editor.fade
                case .highlights: return Strings.Editor.highlights
                case .shadows: return Strings.Editor.shadows
                case .vignette: return Strings.Editor.vignette
                case .grain: return Strings.Editor.grain
                case .sharpen: return Strings.Editor.sharpen
                }
            case .curves: return Strings.Editor.curves
            case .blur: return Strings.Editor.blur
            case .shadowsTint: return Strings.Editor.shadowsTint
            case .highlightsTint: return Strings.Editor.highlightsTint
            }
        }
        var symbol: String {
            switch self {
            case .value(let key):
                switch key {
                case .enhance: return "wand.and.stars"
                case .exposure: return "plusminus.circle"
                case .brightness: return "sun.max"
                case .contrast: return "circle.lefthalf.filled"
                case .saturation: return "drop"
                case .warmth: return "thermometer.medium"
                case .fade: return "circle.dotted"
                case .highlights: return "sun.max.circle"
                case .shadows: return "moon"
                case .vignette: return "smallcircle.filled.circle"
                case .grain: return "circle.grid.3x3"
                case .sharpen: return "triangle"
                }
            case .curves: return "point.topleft.down.curvedto.point.bottomright.up"
            case .blur: return "drop.halffull"
            case .shadowsTint: return "moon.stars"
            case .highlightsTint: return "sun.haze"
            }
        }
    }

    private unowned let editor: MediaEditorController
    private(set) var tool: Tool = .value(.enhance)
    private let slider = MediaValueSlider()
    private let blurModes = UISegmentedControl(items: [Strings.Editor.blurOff, Strings.Editor.blurRadial, Strings.Editor.blurLinear])
    private let palette = MediaPaletteView(custom: false)
    private let controls = UIView()
    private lazy var strip: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 74, height: 62)
        layout.minimumLineSpacing = 2
        layout.sectionInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsHorizontalScrollIndicator = false
        view.dataSource = self
        view.delegate = self
        view.register(MediaToolCell.self, forCellWithReuseIdentifier: "tool")
        return view
    }()

    init(editor: MediaEditorController) {
        self.editor = editor
        super.init(frame: .zero)
        controls.translatesAutoresizingMaskIntoConstraints = false
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        addSubview(strip)
        for control in [slider, blurModes, palette] as [UIView] {
            control.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: 20),
                control.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: -20),
                control.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            ])
        }
        blurModes.selectedSegmentTintColor = .pairxAccentFill
        blurModes.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        blurModes.setTitleTextAttributes([.foregroundColor: UIColor.pairxOnAccentFill], for: .selected)
        blurModes.addAction(UIAction { [weak self] _ in self?.blurModeChanged() }, for: .valueChanged)
        slider.onChange = { [weak self] value, ended in self?.slid(value, ended: ended) }
        palette.onPick = { [weak self] colour in self?.tintPicked(colour) }
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: topAnchor),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.heightAnchor.constraint(equalToConstant: 56),
            strip.topAnchor.constraint(greaterThanOrEqualTo: controls.bottomAnchor, constant: 6),
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: 62),
            strip.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        showControls()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var values: MediaAdjustments { editor.edit.adjustments }

    /// The history moved (undo, reset): the values shown follow.
    func update() {
        strip.reloadData()
        showControls()
    }

    func tabChanged() { editor.overlayView.adjustTool = editor.activeTab == .adjust ? tool : nil }

    private func showControls() {
        slider.isHidden = true; blurModes.isHidden = true; palette.isHidden = true
        switch tool {
        case .value(let key):
            slider.isHidden = false
            slider.configure(twoSided: key.twoSided, value: values[key], title: tool.title)
        case .curves:
            break
        case .blur:
            blurModes.isHidden = false
            blurModes.selectedSegmentIndex = MediaBlur.Mode.allCases.firstIndex(of: values.blur.mode) ?? 0
        case .shadowsTint, .highlightsTint:
            let tint = tool == .shadowsTint ? values.shadowsTint : values.highlightsTint
            palette.isHidden = false
            palette.selected = tint.map { MediaColor(r: $0.r, g: $0.g, b: $0.b) }
        }
        tabChanged()
        editor.overlayView.setNeedsDisplay()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { Tool.all.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "tool", for: indexPath) as! MediaToolCell
        let item = Tool.all[indexPath.item]
        cell.show(item.symbol, title: item.title, value: valueText(item), selected: item == tool)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        UISelectionFeedbackGenerator().selectionChanged()
        tool = Tool.all[indexPath.item]
        collectionView.reloadData()
        collectionView.scrollToItem(at: indexPath, at: .centeredHorizontally, animated: true)
        showControls()
    }

    /// «+25», «−40»; a dot for a curve, a blur or a tint in use; nothing at the original.
    private func valueText(_ item: Tool) -> String? {
        switch item {
        case .value(let key):
            let value = Int((values[key] * 100).rounded())
            return value == 0 ? nil : (value > 0 && key.twoSided ? "+\(value)" : "\(value)")
        case .curves: return values.curveIsStraight ? nil : "•"
        case .blur: return values.blur.mode == .off ? nil : "•"
        case .shadowsTint: return (values.shadowsTint?.a ?? 0) > 0 ? "•" : nil
        case .highlightsTint: return (values.highlightsTint?.a ?? 0) > 0 ? "•" : nil
        }
    }

    private func slid(_ value: Double, ended: Bool) {
        guard case .value(let key) = tool else { return }
        var next = editor.edit
        next.adjustments[key] = value
        if ended { editor.commit(next); strip.reloadData() } else { editor.preview(next) }
    }

    private func blurModeChanged() {
        UISelectionFeedbackGenerator().selectionChanged()
        var next = editor.edit
        next.adjustments.blur.mode = MediaBlur.Mode.allCases[max(0, blurModes.selectedSegmentIndex)]
        editor.commit(next)
        strip.reloadData()
    }

    private func tintPicked(_ colour: MediaColor?) {
        var next = editor.edit
        let value = colour.map { MediaColor(r: $0.r, g: $0.g, b: $0.b, a: 0.45) }
        if tool == .shadowsTint { next.adjustments.shadowsTint = value } else { next.adjustments.highlightsTint = value }
        editor.commit(next)
        strip.reloadData()
    }
}

/// One tool of the strip: its icon in a ring, its name and its value.
final class MediaToolCell: UICollectionViewCell {
    private let icon = UIImageView()
    private let title = UILabel()
    private let value = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .center
        icon.layer.cornerRadius = 18
        icon.layer.borderWidth = 1.5
        title.font = .systemFont(ofSize: 11, weight: .medium)
        title.textAlignment = .center
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.8
        value.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        value.textColor = .pairxOnAccentFill
        value.backgroundColor = .pairxAccentFill
        value.layer.cornerRadius = 7
        value.layer.masksToBounds = true
        value.textAlignment = .center
        [icon, title, value].forEach { contentView.addSubview($0) }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = CGRect(x: contentView.bounds.midX - 18, y: 2, width: 36, height: 36)
        title.frame = CGRect(x: 0, y: 42, width: contentView.bounds.width, height: 14)
        // A small capsule at the ring's top right, as a badge.
        let width = max(16, (value.text.map { ($0 as NSString).size(withAttributes: [.font: value.font!]).width } ?? 0) + 8)
        value.frame = CGRect(x: contentView.bounds.midX + 10, y: 0, width: width, height: 14)
        value.isHidden = value.text == nil
    }

    func show(_ symbol: String, title text: String, value shown: String?, selected: Bool) {
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        icon.tintColor = selected ? .black : .white
        icon.backgroundColor = selected ? .white : .clear
        icon.layer.borderColor = (shown != nil && !selected ? UIColor.pairxAccentFill : UIColor.white.withAlphaComponent(selected ? 1 : 0.35)).cgColor
        title.text = text
        title.textColor = selected ? .white : UIColor.white.withAlphaComponent(0.7)
        value.text = shown
        setNeedsLayout()
        accessibilityLabel = text
        accessibilityValue = shown
        accessibilityTraits = selected ? [.button, .selected] : .button
    }
}

/// The slider of a tool: a thin track, from the middle for a two-sided value, its number above the thumb; a double tap
/// returns it to the original.
final class MediaValueSlider: UIControl {
    var onChange: ((Double, Bool) -> Void)?
    private(set) var value = 0.0
    private var twoSided = true
    private var lastTick = 0
    private let track = UIView(), fill = UIView(), notch = UIView(), thumb = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        fill.backgroundColor = .white
        notch.backgroundColor = UIColor.white.withAlphaComponent(0.6)
        thumb.backgroundColor = .white
        thumb.layer.cornerRadius = 11
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.3
        thumb.layer.shadowRadius = 3
        thumb.layer.shadowOffset = .zero
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        [track, fill, notch, thumb, label].forEach { $0.isUserInteractionEnabled = false; addSubview($0) }
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        let tap = UITapGestureRecognizer(target: self, action: #selector(reset))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 48) }

    func configure(twoSided: Bool, value: Double, title: String) {
        self.twoSided = twoSided
        self.value = value
        accessibilityLabel = title
        layout()
    }

    private var minimum: Double { twoSided ? -1 : 0 }
    private var trackRect: CGRect { CGRect(x: 11, y: bounds.height - 16, width: max(0, bounds.width - 22), height: 3) }

    override func layoutSubviews() { super.layoutSubviews(); layout() }

    private func layout() {
        let rect = trackRect
        track.frame = rect
        track.layer.cornerRadius = 1.5
        let x = rect.minX + CGFloat((value - minimum) / (1 - minimum)) * rect.width
        let origin = twoSided ? rect.midX : rect.minX
        fill.frame = CGRect(x: min(origin, x), y: rect.minY, width: abs(x - origin), height: rect.height)
        notch.isHidden = !twoSided
        notch.frame = CGRect(x: rect.midX - 1, y: rect.minY - 5, width: 2, height: 13)
        thumb.frame = CGRect(x: x - 11, y: rect.midY - 11, width: 22, height: 22)
        let number = Int((value * 100).rounded())
        label.text = number == 0 ? "0" : (number > 0 && twoSided ? "+\(number)" : "\(number)")
        label.frame = CGRect(x: x - 30, y: 0, width: 60, height: 16)
        accessibilityValue = label.text
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let rect = trackRect
        guard rect.width > 0 else { return }
        let fraction = Double(min(max(0, (gesture.location(in: self).x - rect.minX) / rect.width), 1))
        var next = minimum + fraction * (1 - minimum)
        // A catch at the original: two-sided values stop at 0 on the way through.
        if twoSided, abs(next) < 0.03 { next = 0 }
        value = next
        let tick = Int((next * 20).rounded())
        if tick != lastTick { lastTick = tick; if tick == 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
        layout()
        switch gesture.state {
        case .ended, .cancelled: onChange?(value, true)
        default: onChange?(value, false)
        }
    }

    @objc private func reset() {
        value = 0
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        layout()
        onChange?(0, true)
    }

    override func accessibilityIncrement() { value = min(1, value + 0.1); layout(); onChange?(value, true) }
    override func accessibilityDecrement() { value = max(minimum, value - 0.1); layout(); onChange?(value, true) }
}

/// A row of the editor's colours (and, for the drawing, the system's colour picker at its end).
final class MediaPaletteView: UIView {
    var onPick: ((MediaColor?) -> Void)?
    var selected: MediaColor? { didSet { updateRings() } }
    private var buttons: [(UIButton, MediaColor?)] = []
    private var sides: [NSLayoutConstraint] = []
    private let well = UIColorWell()
    private let custom: Bool

    init(custom: Bool) {
        self.custom = custom
        super.init(frame: .zero)
        var items: [MediaColor?] = custom ? MediaColor.palette.map { Optional($0) } : [nil] + MediaColor.palette.dropFirst(2).map { Optional($0) }
        if !custom { items = Array(items.prefix(9)) }
        let stack = UIStackView()
        stack.distribution = .equalSpacing
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for colour in items {
            let button = UIButton(type: .custom)
            button.layer.cornerRadius = 13
            button.layer.borderColor = UIColor.white.cgColor
            if let colour {
                button.backgroundColor = MediaOverlayRenderer.uiColor(colour)
                button.accessibilityLabel = Strings.Editor.colour
            } else {
                button.backgroundColor = UIColor(white: 0.2, alpha: 1)
                button.setImage(UIImage(systemName: "nosign", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)), for: .normal)
                button.tintColor = .white
                button.accessibilityLabel = Strings.Editor.blurOff
            }
            button.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.selected = colour
                self?.onPick?(colour)
            }, for: .touchUpInside)
            let width = button.widthAnchor.constraint(equalToConstant: 26), height = button.heightAnchor.constraint(equalToConstant: 26)
            NSLayoutConstraint.activate([width, height])
            sides += [width, height]
            stack.addArrangedSubview(button)
            buttons.append((button, colour))
        }
        if custom {
            well.supportsAlpha = false
            well.title = Strings.Editor.colour
            well.addAction(UIAction { [weak self] _ in
                guard let self, let colour = self.well.selectedColor else { return }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                colour.getRed(&r, green: &g, blue: &b, alpha: &a)
                let picked = MediaColor(r: Double(min(1, max(0, r))), g: Double(min(1, max(0, g))), b: Double(min(1, max(0, b))))
                self.selected = picked
                self.onPick?(picked)
            }, for: .valueChanged)
            well.widthAnchor.constraint(equalToConstant: 28).isActive = true
            well.heightAnchor.constraint(equalToConstant: 28).isActive = true
            stack.addArrangedSubview(well)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 34),
        ])
        updateRings()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The circles shrink to fit a narrow row (beside the text style and the bin) instead of running into each other.
    override func layoutSubviews() {
        super.layoutSubviews()
        let count = CGFloat(buttons.count + (custom ? 1 : 0))
        guard count > 0, bounds.width > 0 else { return }
        let side = max(16, min(26, floor((bounds.width - 6 * (count - 1)) / count)))
        for (index, (button, _)) in buttons.enumerated() {
            button.layer.cornerRadius = side / 2
            sides[index * 2].constant = side; sides[index * 2 + 1].constant = side
        }
    }

    private func updateRings() {
        for (button, colour) in buttons {
            let on = colour == selected
            button.layer.borderWidth = on ? 3 : 1
            button.transform = on ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
            button.accessibilityTraits = on ? [.button, .selected] : .button
        }
    }
}
