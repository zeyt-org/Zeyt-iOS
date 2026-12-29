import CoreImage
import UIKit

/// The photo and video editor: the picture over the whole screen, four tools along the bottom between
/// «✕» and «✓» — «Обрезка» (crop, straighten, turn, flip, proportions), «Настройки» (light, colour, curves, blur),
/// «Рисование» (brushes) and «Текст и стикеры» — with one history for all of them. Nothing is applied to the original:
/// the editor hands back the edits (MediaEditHistory) and the picture is made from them when it is sent.
final class MediaEditorController: UIViewController {
    enum Tab: Int, CaseIterable { case crop, adjust, draw, text }

    var onDone: ((MediaEditHistory) -> Void)?

    private(set) var history: MediaEditHistory
    private let started: MediaEdit
    /// The edit while a finger or a slider moves it; it joins the history when it lets go.
    private var live: MediaEdit?
    var edit: MediaEdit { live ?? history.current }
    /// The upright original at screen size: the editor works on it, the send on the original.
    let base: CGImage
    var baseSize: CGSize { CGSize(width: base.width, height: base.height) }
    private(set) var activeTab: Tab = .crop

    // Views shared by the tools.
    let canvas = UIView()
    let previewView = UIImageView()
    let overlayView = MediaOverlayCanvas()
    private(set) lazy var cropCanvas = MediaCropCanvas(editor: self)
    private let panelHost = UIView()
    private var panels: [Tab: UIView] = [:]
    private(set) lazy var cropPanel = MediaCropPanel(editor: self)
    private(set) lazy var adjustPanel = MediaAdjustPanel(editor: self)
    private(set) lazy var drawPanel = MediaDrawPanel(editor: self)
    private(set) lazy var textPanel = MediaTextPanel(editor: self)
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    private var tabButtons: [UIButton] = []
    private var comparing = false

    private let renderQueue = DispatchQueue(label: "org.pairx.media-editor.render", qos: .userInitiated)
    private var renderGeneration = 0
    private var renderBusy = false
    private var renderPending = false

    private let initialTab: Tab
    private var chrome: [UIView] = []

    /// `tab`: the tool tapped on the review screen; the editor opens on it.
    init(base: CGImage, history: MediaEditHistory, tab: Tab = .crop) {
        self.base = base
        self.history = history
        started = history.current
        initialTab = tab
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        // It fades in and out over the review screen: nothing slides, nothing lags behind.
        modalTransitionStyle = .crossDissolve
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }

    // MARK: Layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        canvas.clipsToBounds = true
        canvas.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(canvas)
        previewView.contentMode = .scaleToFill
        previewView.isAccessibilityElement = true
        previewView.accessibilityHint = Strings.Editor.compare
        canvas.addSubview(previewView)
        overlayView.editor = self
        canvas.addSubview(overlayView)
        canvas.addSubview(cropCanvas)
        let compare = UILongPressGestureRecognizer(target: self, action: #selector(compare(_:)))
        compare.minimumPressDuration = 0.35
        compare.delegate = overlayView
        overlayView.addGestureRecognizer(compare)

        func icon(_ button: UIButton, _ symbol: String, _ label: String, _ action: Selector) {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
            config.baseForegroundColor = .white
            button.configuration = config
            button.accessibilityLabel = label
            button.addTarget(self, action: action, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        icon(undoButton, "arrow.uturn.backward", Strings.Attach.undo, #selector(undo))
        icon(redoButton, "arrow.uturn.forward", Strings.Attach.redo, #selector(redo))
        icon(resetButton, "arrow.counterclockwise", Strings.Attach.reset, #selector(reset))
        let top = UIStackView(arrangedSubviews: [undoButton, redoButton, UIView(), resetButton])
        top.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(top)

        panelHost.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panelHost)
        panels = [.crop: cropPanel, .adjust: adjustPanel, .draw: drawPanel, .text: textPanel]
        for panel in panels.values {
            panel.translatesAutoresizingMaskIntoConstraints = false
            panelHost.addSubview(panel)
            NSLayoutConstraint.activate([
                panel.leadingAnchor.constraint(equalTo: panelHost.leadingAnchor),
                panel.trailingAnchor.constraint(equalTo: panelHost.trailingAnchor),
                panel.bottomAnchor.constraint(equalTo: panelHost.bottomAnchor),
                panel.topAnchor.constraint(equalTo: panelHost.topAnchor),
            ])
        }

        // ✕ · four tools · ✓.
        let cancel = Self.roundButton("xmark", filled: false)
        cancel.accessibilityLabel = Strings.Common.cancel
        cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        let done = Self.roundButton("checkmark", filled: true)
        done.accessibilityLabel = Strings.Common.done
        done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        let tabs: [(Tab, String, String)] = [
            (.crop, "crop.rotate", Strings.Editor.tabCrop), (.adjust, "slider.horizontal.3", Strings.Editor.tabAdjust),
            (.draw, "scribble.variable", Strings.Editor.tabDraw), (.text, "textformat", Strings.Editor.tabText),
        ]
        tabButtons = tabs.map { tab, symbol, label in
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium))
            let button = UIButton(configuration: config)
            button.accessibilityLabel = label
            button.tag = tab.rawValue
            button.addTarget(self, action: #selector(tabTapped(_:)), for: .touchUpInside)
            return button
        }
        let tabStack = UIStackView(arrangedSubviews: tabButtons)
        tabStack.distribution = .fillEqually
        let bar = UIStackView(arrangedSubviews: [cancel, tabStack, done])
        bar.alignment = .center
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: guide.topAnchor, constant: 2),
            top.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 8),
            top.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -8),
            canvas.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: panelHost.topAnchor, constant: -8),
            panelHost.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            panelHost.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            panelHost.heightAnchor.constraint(equalToConstant: 132),
            panelHost.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -6),
            bar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -14),
            bar.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6),
            bar.heightAnchor.constraint(equalToConstant: 48),
            cancel.widthAnchor.constraint(equalToConstant: 40), cancel.heightAnchor.constraint(equalToConstant: 40),
            done.widthAnchor.constraint(equalToConstant: 40), done.heightAnchor.constraint(equalToConstant: 40),
        ])
        chrome = [top, panelHost, bar]
        select(initialTab, animated: false)
        historyChanged()
    }

    static func roundButton(_ symbol: String, filled: Bool) -> UIButton {
        var config = filled ? UIButton.Configuration.filled() : PairxGlass.button(fallback: UIColor(white: 0.18, alpha: 1))
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
        config.cornerStyle = .capsule
        // On glass the editor is always dark: the fill's own ink is black there.
        config.baseForegroundColor = filled ? .pairxOnAccentFill : .white
        if filled { config.baseBackgroundColor = .pairxAccentFill }
        return UIButton(configuration: config)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        cropCanvas.frame = canvas.bounds
        layoutPicture()
        if previewView.image == nil || cropCanvas.picture == nil { render() }
    }

    /// The picture as sent, as large as fits the canvas.
    var pictureRect: CGRect {
        let output = edit.outputSize(baseSize)
        let area = canvas.bounds.insetBy(dx: 12, dy: 12)
        guard output.width > 0, output.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / output.width, area.height / output.height)
        let size = CGSize(width: output.width * scale, height: output.height * scale)
        return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height).integral
    }

    /// The whole frame's place on the screen (the picture shown is its crop): the drawing's coordinates.
    var frameRect: CGRect {
        let picture = pictureRect, crop = edit.crop
        guard crop.width > 0, crop.height > 0 else { return picture }
        let width = picture.width / crop.width, height = picture.height / crop.height
        return CGRect(x: picture.minX - crop.minX * width, y: picture.minY - crop.minY * height, width: width, height: height)
    }

    private func layoutPicture() {
        previewView.frame = pictureRect
        overlayView.frame = canvas.bounds
        overlayView.setNeedsDisplay()
    }

    // MARK: Tabs

    @objc private func tabTapped(_ sender: UIButton) {
        guard let tab = Tab(rawValue: sender.tag), tab != activeTab else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        select(tab, animated: true)
    }

    func select(_ tab: Tab, animated: Bool) {
        let leaving = activeTab
        activeTab = tab
        if leaving == .text || tab != .text { overlayView.selected = nil }
        for button in tabButtons {
            button.configuration?.baseForegroundColor = button.tag == tab.rawValue ? .pairxAccentFill : UIColor.white.withAlphaComponent(0.5)
            button.accessibilityTraits = button.tag == tab.rawValue ? [.button, .selected] : .button
        }
        let cropping = activeTab == .crop
        let change = {
            for (key, panel) in self.panels { panel.alpha = key == tab ? 1 : 0 }
            self.cropCanvas.alpha = cropping ? 1 : 0
            self.previewView.alpha = cropping ? 0 : 1
            self.overlayView.alpha = cropping ? 0 : 1
        }
        for (key, panel) in panels { panel.isUserInteractionEnabled = key == tab }
        cropCanvas.isUserInteractionEnabled = cropping
        overlayView.isUserInteractionEnabled = !cropping
        overlayView.mode = tab
        if animated { UIView.animate(withDuration: 0.2, animations: change) } else { change() }
        if leaving == .crop || cropping { view.setNeedsLayout(); render() }
        adjustPanel.tabChanged()
        cropCanvas.layoutCrop(animated: false)
        overlayView.setNeedsDisplay()
    }

    // MARK: Editing

    /// A change while the finger is down: shown at once, kept apart from the history.
    func preview(_ next: MediaEdit) {
        live = next
        changed()
    }

    /// A change finished: one step of the history.
    func commit(_ next: MediaEdit? = nil) {
        let value = next ?? live ?? history.current
        live = nil
        history.apply(value)
        historyChanged()
        changed()
    }

    /// The finger was lifted with nothing changed.
    func cancelLive() {
        guard live != nil else { return }
        live = nil
        changed()
    }

    private func changed() {
        view.setNeedsLayout()
        overlayView.setNeedsDisplay()
        cropCanvas.update()
        render()
    }

    private func historyChanged() {
        undoButton.isEnabled = history.canUndo
        redoButton.isEnabled = history.canRedo
        resetButton.isEnabled = history.current.changesPicture
        cropPanel.update()
        adjustPanel.update()
        drawPanel.update()
        textPanel.update()
    }

    @objc private func undo() { history.undo(); live = nil; overlayView.selected = nil; historyChanged(); changed() }
    @objc private func redo() { history.redo(); live = nil; overlayView.selected = nil; historyChanged(); changed() }
    @objc private func reset() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        overlayView.selected = nil
        commit(history.current.resetPicture())
    }

    @objc private func compare(_ gesture: UILongPressGestureRecognizer) {
        guard activeTab == .adjust else { return }
        switch gesture.state {
        case .began: comparing = true; UIImpactFeedbackGenerator(style: .light).impactOccurred(); render()
        case .ended, .cancelled, .failed: comparing = false; render()
        default: break
        }
    }

    // MARK: Rendering

    /// Makes the shown picture again, off the main thread; the newest wins and stale ones are dropped.
    func render() {
        guard isViewLoaded, canvas.bounds.width > 0 else { return }
        if renderBusy { renderPending = true; return }
        renderBusy = true
        renderGeneration &+= 1
        let generation = renderGeneration
        var current = edit
        if comparing { current.adjustments = MediaAdjustments() }
        let cropping = activeTab == .crop
        let scale = view.window?.screen.scale ?? 3
        let longEdge = Int(max(canvas.bounds.width, canvas.bounds.height) * min(scale, 2.5))
        let base = base, baseSize = baseSize
        renderQueue.async { [weak self] in
            let image: CGImage?
            if cropping {
                // The whole frame, straightened, coloured and drawn on; the crop is drawn over it by the canvas.
                var frameEdit = current
                frameEdit.crop = MediaEdit.full
                image = MediaPickRender.picture(base, edit: frameEdit, longEdge: longEdge)
            } else {
                // The picture as sent without the drawing, which the overlay draws live above it.
                var shown = current
                shown.overlay = MediaOverlay()
                let output = MediaEditRendering.outputSize(baseSize, edit: shown, longEdge: longEdge)
                image = MediaEditRendering.context.createCGImage(
                    MediaEditRendering.pipeline(CIImage(cgImage: base), edit: shown, output: output), from: CGRect(origin: .zero, size: output))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.renderBusy = false
                if generation == self.renderGeneration, let image {
                    if cropping { self.cropCanvas.picture = UIImage(cgImage: image) } else { self.previewView.image = UIImage(cgImage: image) }
                }
                if self.renderPending { self.renderPending = false; self.render() }
            }
        }
    }

    // MARK: Closing

    /// «Готово» or the cross has answered: a second tap while the screen fades is not another answer.
    private var closing = false

    @objc private func cancelTapped() {
        guard !closing else { return }
        guard history.current != started else { close(); return }
        let sheet = UIAlertController(title: Strings.Editor.discardQuestion, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.Editor.discard, style: .destructive) { [weak self] _ in self?.close() })
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 60, width: 1, height: 1)
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    @objc private func doneTapped() {
        guard !closing else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onDone?(history)
        close()
    }

    /// The tools go first, then the screen fades: glass buttons dismissed with it hung in the air for a moment.
    private func close() {
        guard !closing else { return }
        closing = true
        view.endEditing(true)
        UIView.animate(withDuration: 0.12, animations: { self.chrome.forEach { $0.alpha = 0 } }) { _ in
            self.dismiss(animated: true)
        }
    }
}
