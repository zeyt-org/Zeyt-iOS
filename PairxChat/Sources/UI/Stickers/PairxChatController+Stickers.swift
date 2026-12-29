import SwiftUI
import UIKit

/// Stickers in a chat: the panel in place of the keyboard from the
/// button at the field's end, the stickers of an emoji typed alone over the composer, the sheet of a set from a sticker.
extension PairxChatController {
    var stickerPanelOpen: Bool { stickerPanel != nil }

    func toggleStickerPanel() {
        if stickerPanel != nil { closeStickerPanel(); composer.activateTextInput(); return }
        guard snapshot?.stickers == true else { return }
        closeAttachmentsIfOpen()
        let library = StickerSheets.library
        let panel = StickerPanelView(library: library)
        panel.overrideUserInterfaceStyle = snapshot?.dark == true ? .dark : .light
        panel.onSend = { [weak self] sticker in self?.sendSticker(sticker) }
        panel.onShowSet = { [weak self] sticker in self?.showStickerSet(of: sticker) }
        if library?.available == true { panel.onCreate = { [weak self] in self?.makeSticker(from: nil) } }
        // The library refreshes as the panel opens; its answer redraws the panel.
        library?.onChange = { [weak panel] in panel?.reload() }
        library?.refresh()
        stickerPanel = panel
        composer.stickerPanelOpen = true
        composer.markProgrammatic(); composer.setCustomInputView(panel)
        composer.activateTextInput()
    }

    func closeStickerPanel() {
        guard stickerPanel != nil else { return }
        stickerPanel = nil
        StickerSheets.library?.onChange = nil
        composer.stickerPanelOpen = false
        composer.setCustomInputView(nil)
    }

    /// A made set's sticker carries its emoji and picture, for the message to show before the server answers.
    func sendSticker(_ sticker: StickerRef) {
        // `video` lets the sticker play while it is sending; the server sets it anyway.
        emit("sticker", id: sticker.set, text: sticker.name, extra: ["emoji": sticker.emoji, "file": sticker.file ?? "", "video": sticker.video ? "1" : ""])
        // The open panel stays as it is: «Недавние» put in order under the finger, a second tap sent another sticker. They are
        // in their new order when it opens again.
    }

    // MARK: - Suggestions

    /// An emoji typed alone: its stickers over the composer; a tap sends one and clears the field.
    func updateStickerSuggestions() {
        let more = StickerSheets.library?.suggestible ?? []
        // Not in comments: words only there (composer.textOnly).
        let found = snapshot?.stickers == true && stickerPanel == nil && !composer.textOnly ? StickerCatalog.matching(composer.text, more: more) : []
        if stickerSuggestions.superview == nil {
            view.addSubview(stickerSuggestions)
            stickerSuggestions.onPick = { [weak self] sticker in
                guard let self else { return }
                self.composer.text = ""
                self.inputToolbarTextDidChange("")
                self.sendSticker(sticker)
            }
        }
        stickerSuggestions.update(found)
        layoutStickerSuggestions()
    }

    func layoutStickerSuggestions() {
        guard !stickerSuggestions.isHidden else { return }
        let width = stickerSuggestions.preferredWidth(in: view.bounds.width - 24)
        stickerSuggestions.frame = CGRect(x: view.bounds.width - 12 - width, y: composer.frame.minY - StickerSuggestionsView.height - 6,
                                          width: width, height: StickerSuggestionsView.height)
    }

    // MARK: - The set's sheet

    func showStickerSet(of sticker: StickerRef) {
        guard let source = StickerSheets.source(of: sticker), let library = StickerSheets.library else {
            photoNotice(Strings.Sticker.setMissing, "face.smiling"); return
        }
        if case .made = source, !library.available { photoNotice(Strings.Sticker.setsUnavailable, "face.smiling"); return }
        whenFree { [weak self] in
            guard let self else { return }
            let canSend = self.snapshot?.stickers == true
            self.present(StickerSheets.sheet(source, library: library, dark: self.snapshot?.dark == true, send: canSend ? { [weak self] picked in self?.sendSticker(picked) } : nil), animated: true)
        }
    }

    /// A new sticker from a photo — picked, or one in this chat — that can go to the chat once it is saved.
    func makeSticker(from image: UIImage?) {
        guard let library = StickerSheets.library, library.available else { return }
        closeStickerPanel()
        view.endEditing(true)
        let canSend = snapshot?.stickers == true, chat = snapshot?.selected?.id
        StickerMaker.start(from: self, library: library, image: image, send: canSend ? { [weak self] sticker in
            // Made for this chat: another opened meanwhile (a banner tapped) does not get it; the sticker is in its set.
            if self?.snapshot?.selected?.id == chat { self?.sendSticker(sticker) }
        } : nil,
                           importSet: { [weak self] in self?.importStickerSet() })
    }

    /// «Импорт по ссылке» from the panel's «+»: the import that is running, else a link; the
    /// set it made opens over the chat, ready to send from.
    func importStickerSet() {
        guard let library = StickerSheets.library, library.available else { return }
        Task { @MainActor [weak self] in
            let state = try? await library.importStatus()
            guard let self, self.presentedViewController == nil else { return }
            weak var host: UIViewController?
            // «Открыть набор» closes this sheet first; the set's sheet comes once it has gone.
            var opening: String?
            let sheet = StickerImportSheet(library: library, resume: state?.running == true ? state : nil, open: { name in opening = name }) {
                // `open` follows `close` in the same tap: wait a turn of the main queue for it before dismissing.
                DispatchQueue.main.async {
                    host?.dismiss(animated: true) { [weak self] in
                        guard let self, let name = opening, self.presentedViewController == nil else { return }
                        let canSend = self.snapshot?.stickers == true
                        self.present(StickerSheets.sheet(.made(name), library: library, dark: self.snapshot?.dark == true,
                                                         send: canSend ? { [weak self] picked in self?.sendSticker(picked) } : nil), animated: true)
                    }
                }
            }
            let controller = UIHostingController(rootView: sheet)
            host = controller
            controller.overrideUserInterfaceStyle = self.snapshot?.dark == true ? .dark : .light
            controller.view.backgroundColor = .appBackground
            if let presentation = controller.sheetPresentationController {
                presentation.detents = [.medium(), .large()]
                presentation.prefersGrabberVisible = true
                presentation.preferredCornerRadius = 28
            }
            self.present(controller, animated: true)
        }
    }
}

/// The stickers of an emoji typed alone, in a glass strip over the composer.
final class StickerSuggestionsView: UIView {
    static let height: CGFloat = 84
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private var views: [StickerView] = []
    private var stickers: [StickerRef] = []
    var onPick: ((StickerRef) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        blur.layer.cornerRadius = 20; blur.layer.cornerCurve = .continuous; blur.clipsToBounds = true
        addSubview(blur)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ found: [StickerRef]) {
        guard found != stickers else { isHidden = found.isEmpty; return }
        stickers = found
        views.forEach { $0.removeFromSuperview() }
        views = found.prefix(5).map { sticker in
            let view = StickerView(); view.show(sticker); blur.contentView.addSubview(view); return view
        }
        isHidden = found.isEmpty
        setNeedsLayout()
    }

    func preferredWidth(in available: CGFloat) -> CGFloat { min(available, CGFloat(views.count) * 72 + 12) }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        for (index, view) in views.enumerated() { view.frame = CGRect(x: 6 + CGFloat(index) * 72, y: 6, width: 72, height: 72) }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: self).x - 6
        let index = Int(x / 72)
        guard stickers.indices.contains(index) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onPick?(stickers[index])
    }
}
