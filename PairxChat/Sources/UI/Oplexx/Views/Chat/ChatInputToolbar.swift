// Adapted from Oplexx Views/Chat/ChatInputToolbar.swift; upstream provenance: ../../../Upstream/manifest.json
import AVFoundation
import Lottie
import UIKit

// MARK: - Delegate

/// Keeps the visual controls at 40pt while retaining the 44pt minimum target.
private final class ChatToolbarHitButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -2, dy: -2).contains(point)
    }
}

protocol ChatInputToolbarDelegate: AnyObject {
    func inputToolbarDidTapSend(text: String, entities: [MessageTextEntity])
    func inputToolbarDidTapPlus()
    func inputToolbarDidTapCamera()
    func inputToolbarDidBeginVoiceRecording()
    func inputToolbarDidLockVoiceRecording()
    func inputToolbarDidCancelVoiceRecording()
    func inputToolbarDidFinishVoiceRecording()
    /// The system took the held microphone's touch (a call, Control Centre, an alert): the host stops listening
    /// and calls `pauseVoiceRecording()`, nothing is sent.
    func inputToolbarDidInterruptVoiceRecording()
    /// The locked voice recording's «pause»: the host stops listening and shows what was recorded (`showVoiceDraft`).
    func inputToolbarDidPauseVoiceRecording()
    /// «Продолжить запись» on a paused one: the host listens again and calls `resumeVoiceRecording(from:)`.
    func inputToolbarDidResumeVoiceRecording()
    func inputToolbarDidBeginVideoRecording()
    func inputToolbarDidLockVideoRecording()
    func inputToolbarDidCancelVideoRecording()
    func inputToolbarDidFinishVideoRecording()
    /// Continuous drag offset while long-pressing in video mode; used to
    /// animate the inline video-circle preview (swipe-left feedback etc.).
    func inputToolbarDidUpdateVideoRecordingDrag(translation: CGPoint)
    func inputToolbarTextDidChange(_ text: String)
    func inputToolbarDidChangeHeight()
    func inputToolbarDidTapTextView()
    /// Notify the host after UIKit has actually ended text editing. This is
    /// also emitted for an interactive/background keyboard dismissal.
    func inputToolbarDidEndEditing()
    /// Surface a URL-entry prompt (alert/sheet) and call `applyLink(_:)` with
    /// the entered URL (nil to clear). Implemented by the host VC.
    func inputToolbarRequestsLinkEditor(currentUrl: String?, applyLink: @escaping (String?) -> Void)
    func inputToolbarDidTapReplyBanner()
    /// Pairx: from the held «Отправить» — without a sound, or later.
    func inputToolbarDidChooseSend(silent: Bool, later: Bool)
    /// Pairx: the calendar by the field — the chat's scheduled messages.
    func inputToolbarDidTapScheduled()
    /// Pairx: the sticker button at the field's end: the panel instead of the keyboard, or back.
    func inputToolbarDidTapStickers()
}

extension ChatInputToolbarDelegate {
    func inputToolbarDidTapStickers() {}
    func inputToolbarDidPauseVoiceRecording() {}
    func inputToolbarDidResumeVoiceRecording() {}
}

extension ChatInputToolbarDelegate {
    func inputToolbarDidChooseSend(silent: Bool, later: Bool) {}
    func inputToolbarDidTapScheduled() {}
}

extension ChatInputToolbarDelegate {
    /// Pairx: a tap on the reply banner, to quote a part of the message or answer it in another chat.
    func inputToolbarDidTapReplyBanner() {}
}

// MARK: - ChatInputToolbar

/// Signal-style UIKit input toolbar — iOS 26 Liquid Glass.
/// Layout: [+/trash] [glass pill: textView + camera + mic] [send]
final class ChatInputToolbar: UIView {

    private static let recordGestureMinimumPressDuration: TimeInterval = 0.15

    weak var delegate: ChatInputToolbarDelegate?

    // Signal: notify delegate when frame changes (keyboard moves toolbar)
    override var frame: CGRect {
        didSet {
            guard oldValue != frame else { return }
            delegate?.inputToolbarDidChangeHeight()
        }
    }

    override var bounds: CGRect {
        didSet {
            guard abs(oldValue.size.height - bounds.size.height) > 0.5 else { return }
            delegate?.inputToolbarDidChangeHeight()
        }
    }

    var isTextInputFirstResponder: Bool {
        textView.isFirstResponder
    }

    /// The system keyboard is up for the field, not a panel in its place.
    var isTyping: Bool { textView.isFirstResponder && textView.inputView == nil }

    // MARK: - Public State

    var text: String {
        get { textView.text ?? "" }
        set {
            textView.text = newValue
            // Cleared after a send: the field shows its (empty) words again.
            if sentWords != nil, newValue != sentWords { sentWords = nil; textView.alpha = 1 }
            updatePlaceholder()
            updateButtonStates(animated: false)
            invalidateIntrinsicContentSize()
            settleHeight()
        }
    }

    /// The words just sent leave the field, `rest` typed after them stays. They are cut out through the text input, so
    /// the caret keeps its place and the keyboard knows what is left; the whole text set anew would lose both. Letters
    /// the keyboard still held come in during the cut: they stay too, and are told as typing. False when this is not
    /// what the field holds.
    func takeOutSentWords(leaving rest: String) -> Bool {
        let now = (textView.text ?? "") as NSString, cut = now.length - (rest as NSString).length
        guard cut > 0, now.hasSuffix(rest), !rest.isEmpty || now as String == tappedWords, textView.isFirstResponder, textView.markedTextRange == nil,
              let end = textView.position(from: textView.beginningOfDocument, offset: cut),
              let sent = textView.textRange(from: textView.beginningOfDocument, to: end) else { return false }
        tappedWords = nil
        let fromEnd = min(now.length - textView.selectedRange.location, now.length - cut)
        cutting = true
        textView.inputDelegate?.textWillChange(textView)
        textView.replace(sent, withText: "")
        let left = (textView.text ?? "") as NSString
        textView.selectedRange = NSRange(location: max(0, left.length - fromEnd), length: 0)
        textView.inputDelegate?.textDidChange(textView)
        cutting = false
        if sentWords != nil { sentWords = nil; textView.alpha = 1 }
        updatePlaceholder()
        updateButtonStates(animated: false)
        invalidateIntrinsicContentSize()
        settleHeight()
        if textView.text != rest {
            // After this pass: the screen is being drawn from the store, which does not know these letters yet.
            untold = true
            DispatchQueue.main.async { [weak self] in self?.tellUntold() }
        }
        return true
    }
    /// Letters that came in during a cut and are not told yet.
    private var untold = false
    private func tellUntold() {
        guard untold else { return }
        textViewDidChange(textView)
    }
    /// The field's words as «Отправить» was tapped, until they leave it.
    private var tappedWords: String?
    /// `takeOutSentWords` is at work: the change is the store's own, not typing.
    private var cutting = false

    /// Every change of the composer's height takes this long and settles this way (typing a new line, a text sent or
    /// put in, the banner coming and going), and the list above follows inside the same motion.
    private static func heightAnimator(_ changes: @escaping () -> Void) -> UIViewPropertyAnimator {
        UIViewPropertyAnimator(duration: 0.25, dampingRatio: 0.9, animations: changes)
    }

    /// A text put in or taken out from outside (several lines sent, a draft, a message taken to edit): the field
    /// goes to its new height in one motion instead of snapping there on the next layout pass.
    private func settleHeight() {
        guard window != nil, bounds.height > 0, !UIAccessibility.isReduceMotionEnabled,
              abs(intrinsicContentSize.height - bounds.height) > 1 else { return }
        Self.heightAnimator { self.superview?.layoutIfNeeded() }.startAnimation()
    }

    /// Attributed composer text carrying `MessageTextAttributes.*` state. Read
    /// at send time to extract entities; also settable (e.g. when editing an
    /// existing formatted message).
    var attributedText: NSAttributedString {
        get { textView.attributedText ?? NSAttributedString() }
        set {
            textView.attributedText = newValue
            refreshFormatAttributes()
            updatePlaceholder()
            updateButtonStates(animated: false)
            invalidateIntrinsicContentSize()
            settleHeight()
        }
    }

    /// Pairx: the server keeps formatting (`entities`): the selection's menu offers
    /// «Форматирование» and Markdown is read on send. Without it the composer sends plain text.
    var formattingEnabled = false {
        didSet { textView.formattingEnabled = formattingEnabled }
    }

    /// What goes out: the text with Markdown read, and its formatting. Links in the text are found by whoever reads
    /// it, so they are not sent.
    func outgoing() -> (text: String, entities: [MessageTextEntity]) {
        guard formattingEnabled else { return (text, []) }
        let converted = MarkdownParser.convert(attributedText)
        return (converted.string, MessageTextEntityGenerator.generate(from: converted))
    }

    var isEditingMessage: Bool = false {
        didSet {
            setAttachmentMode(isAttachmentMode, animated: true)
            if oldValue != isEditingMessage { updateButtonStates(animated: true) }
        }
    }

    var hasPendingAttachment = false { didSet { if oldValue != hasPendingAttachment { updateButtonStates(animated: true) } } }
    /// Pairx: attachments, voice and round video are allowed here (a group may forbid them to members).
    var mediaAllowed = true {
        didSet {
            guard oldValue != mediaAllowed else { return }
            plusButton.isEnabled = mediaAllowed && restriction == nil
            plusButton.alpha = plusButton.isEnabled ? 1 : 0.4
            longPressGesture?.isEnabled = mediaAllowed
            plusButton.accessibilityHint = mediaAllowed ? nil : Strings.Composer.noAttachments
        }
    }
    /// Pairx: the «@word» being typed at the cursor, for suggesting group members.
    var mentionQuery: (range: NSRange, query: String)? {
        let selection = textView.selectedRange
        guard selection.length == 0, textView.isFirstResponder else { return nil }
        let ns = (textView.text ?? "") as NSString
        var index = selection.location
        while index > 0, selection.location - index <= 32 {
            let unit = ns.character(at: index - 1)
            if unit == 0x40 {
                let start = index - 1
                if start > 0, let before = Unicode.Scalar(ns.character(at: start - 1)), !CharacterSet.whitespacesAndNewlines.contains(before) { return nil }
                return (NSRange(location: start, length: selection.location - start), ns.substring(with: NSRange(location: index, length: selection.location - index)))
            }
            guard let scalar = Unicode.Scalar(unit), CharacterSet.alphanumerics.contains(scalar) || scalar == "_" else { return nil }
            index -= 1
        }
        return nil
    }
    /// Pairx: puts the picked member in place of the «@word», as typing it would.
    func replaceMention(_ range: NSRange, with text: String) {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let span = textView.textRange(from: start, to: end) else { return }
        textView.replace(span, withText: text)
    }
    /// The words of the empty field; VoiceOver hears them once, as the field's own name.
    private func showPlaceholder() {
        placeholderLabel.text = restriction ?? hint ?? L10n.chat.messagePlaceholder
        textView.accessibilityLabel = placeholderLabel.text
    }
    /// Pairx: what the empty field says while the reader may write, as a group's slow mode: how often.
    var hint: String? {
        didSet { if oldValue != hint, restriction == nil { showPlaceholder() } }
    }
    /// Pairx: why the reader may not write here (a group without the right to send, a blocked peer); nil lets them write.
    var restriction: String? {
        didSet {
            guard oldValue != restriction else { return }
            showPlaceholder()
            textView.isEditable = restriction == nil
            [plusButton, sendButton].forEach { $0.isEnabled = restriction == nil && ($0 !== plusButton || mediaAllowed); $0.alpha = $0.isEnabled ? 1 : 0.4 }
            if restriction != nil { textView.resignFirstResponder() }
            restrictionTap.isEnabled = restriction != nil
            // Nothing to send in a closed field: the sticker mark went over its words («Здесь пишут только организаторы»).
            stickerButton.isHidden = !stickersShown || restriction != nil || textOnly
            commandsButton.isHidden = !showsCommands
            layoutFieldButtons()
            // A closed field stands alone: no «+» and no microphone beside words nobody can send.
            applyFieldOnly()
            updateButtonStates(animated: false)
        }
    }
    /// Pairx: the closed field was tapped (a blocked peer: offer to unblock).
    var onRestrictionTap: (() -> Void)?
    private lazy var restrictionTap: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: self, action: #selector(restrictionTapped))
        gesture.isEnabled = false
        addGestureRecognizer(gesture)
        return gesture
    }()
    @objc private func restrictionTapped() { onRestrictionTap?() }
    /// Pairx: the field took the cursor (a tap, a reply, a hardware keyboard): the comments sheet makes room for it.
    var onBeginEditing: (() -> Void)?
    /// Pairx: words only (a post's comments): no «+», no microphone, no stickers — the field alone, and
    /// «send» beside it once something is written.
    var textOnly = false {
        didSet {
            guard textOnly != oldValue else { return }
            applyFieldOnly()
            stickerButton.isHidden = textOnly || !stickersShown || restriction != nil
            layoutFieldButtons()
            updateButtonStates(animated: false)
        }
    }
    private var pillLeadingToPlus: NSLayoutConstraint!
    private var pillLeadingToBotMenu: NSLayoutConstraint!
    /// The field alone: words only, or closed (`restriction`).
    private var fieldOnly: Bool { textOnly || restriction != nil }
    /// The bot's menu button stands by an empty field only: beside words being written it left them a narrow strip.
    private var showsBotMenu: Bool { botMenuTitle != nil && !fieldOnly && (textView.text ?? "").isEmpty }
    /// «/» gives its place to the bot's menu button; «/» typed still lists the commands.
    private var showsCommands: Bool { commandsShown && restriction == nil && !textOnly && !showsBotMenu }
    private func applyFieldOnly() {
        guard let pillLeadingToPlus, let pillLeadingToEdge, let pillLeadingToBotMenu else { return }
        let showMenu = showsBotMenu
        pillLeadingToPlus.isActive = false
        pillLeadingToBotMenu.isActive = false
        pillLeadingToEdge.isActive = false
        if fieldOnly {
            pillLeadingToEdge.isActive = true
        } else if showMenu {
            pillLeadingToBotMenu.isActive = true
        } else {
            pillLeadingToPlus.isActive = true
        }
        plusContainer.isHidden = fieldOnly
        botMenuButton.isHidden = !showMenu
        commandsButton.isHidden = !showsCommands
        layoutFieldButtons()
    }
    private var pillLeadingToEdge: NSLayoutConstraint!
    private(set) var isAttachmentMode: Bool = false

    /// Whether «+» shows «×» now (the attachments open or a message being edited), as last drawn.
    private var plusShowsClose = false

    /// «+» becomes «×» while the attachments are open or a message is edited, and back: the mark breathes in to a dot
    /// and out as the other mark while the button breathes with it. Each frame of the mark is the button's own image, as
    /// the microphone's symbol is, so it moves with the system glass under the finger. Without the file, the container turns.
    func setAttachmentMode(_ active: Bool, animated: Bool) {
        isAttachmentMode = active
        updateTextViewTapGesture()

        let close = isPlusRotated
        let changed = close != plusShowsClose
        guard changed || !animated else { return }
        plusShowsClose = close
        let moving = animated && changed && !UIAccessibility.isReduceMotionEnabled
        if plusRenderer != nil {
            if moving {
                playPlus(from: close ? 0 : Self.plusHalf, to: close ? Self.plusHalf : 2 * Self.plusHalf)
                // The button draws in with the mark and swells as the new one comes out.
                let breath = CAKeyframeAnimation(keyPath: "transform.scale")
                breath.values = [1, 0.8, 1.12, 0.97, 1]
                breath.keyTimes = [0, 0.33, 0.62, 0.82, 1]
                breath.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut),
                                          CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
                breath.duration = 0.5
                plusContainer.layer.add(breath, forKey: "breath")
            } else if changed || plusLink == nil {
                // A layout pass asks again with nothing changed: a breath already going is left to finish.
                stopPlus()
                showPlusFrame(close ? Self.plusHalf : 0)
            }
            return
        }
        let angle: CGFloat = close ? 1.5 * .pi / 2 : 0
        if moving {
            UIViewPropertyAnimator(duration: 0.42, dampingRatio: 0.58) {
                self.plusContainer.transform = CGAffineTransform(rotationAngle: angle)
            }.startAnimation()
        } else {
            plusContainer.transform = CGAffineTransform(rotationAngle: angle)
        }
    }

    /// Frames of one half of the «+» file: «+» to «×» is 0…plusHalf, «×» to «+» plusHalf…2·plusHalf.
    private static let plusHalf: AnimationFrameTime = 30
    /// The «+» mark (assets/branding/lottie/source/composer.py, `plus`), never on screen: it draws each frame into an
    /// image for the button (as AppTabIcons draws the tab bar's). The main-thread engine draws on demand.
    private lazy var plusRenderer: LottieAnimationView? = {
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/pairx-composer-plus.json").path ?? ""
        guard let animation = LottieAnimation.filepath(path) else { return nil }
        let view = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        // The mark as tall as the microphone's symbol beside it (about 22 pt), in a canvas a tenth larger each side
        // (composer.py's room for the motion).
        view.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        view.contentMode = .scaleAspectFit
        return view
    }()
    /// The frames drawn so far, by half frame (120 a second, for ProMotion): a breath is the same pictures each time,
    /// drawn ahead of it (`prewarmPlus`) so a tick only swaps one.
    private var plusFrames: [Int: UIImage] = [:]
    private var plusLink: CADisplayLink?
    private var plusRun: (frame: AnimationFrameTime, to: AnimationFrameTime, last: CFTimeInterval)?

    private func plusImage(_ frame: AnimationFrameTime) -> UIImage? {
        let key = Int((frame * 2).rounded())
        if let image = plusFrames[key] { return image }
        guard let renderer = plusRenderer else { return nil }
        renderer.currentFrame = AnimationFrameTime(key) / 2
        renderer.forceDisplayUpdate()
        renderer.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: renderer.bounds.size).image { renderer.layer.render(in: $0.cgContext) }
            .withRenderingMode(.alwaysTemplate)
        plusFrames[key] = image
        return image
    }
    /// Draws every frame of the mark ahead of its first breath, a few per turn of the run loop, so no tick draws one.
    private func prewarmPlus(from key: Int = 0) {
        guard plusRenderer != nil, key <= Int(4 * Self.plusHalf) else { return }
        for k in key..<min(key + 6, Int(4 * Self.plusHalf) + 1) { _ = plusImage(AnimationFrameTime(k) / 2) }
        DispatchQueue.main.async { [weak self] in self?.prewarmPlus(from: key + 6) }
    }
    /// The button shows the frame as its image, tinted with the label colour like a symbol (so both themes follow).
    /// While it plays the frame goes straight into the button's image view, as the system's own symbol does: setting
    /// the configuration each tick has the glass button lay itself out anew and dropped frames on a phone.
    private func showPlusFrame(_ frame: AnimationFrameTime, settled: Bool = true) {
        guard let image = plusImage(frame) else { return }
        if !settled, let view = plusButton.imageView, view.window != nil, view.image != nil {
            view.image = image
            return
        }
        guard var config = plusButton.configuration else { return }
        config.image = image
        plusButton.configuration = config
    }
    private func playPlus(from: AnimationFrameTime, to: AnimationFrameTime) {
        stopPlus()
        plusRun = (from, to, CACurrentMediaTime())
        let link = CADisplayLink(target: PlusTicker(self), selector: #selector(PlusTicker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        plusLink = link
        showPlusFrame(from, settled: false)
    }
    private func stopPlus() {
        plusLink?.invalidate(); plusLink = nil; plusRun = nil
    }
    fileprivate func tickPlus() {
        guard let run = plusRun, let fps = plusRenderer?.animation?.framerate else { stopPlus(); return }
        // The attachments opening can hold the main thread for a while: the mark goes on from where it was instead of
        // jumping to its end, at most a 30th of a second per tick (as AppTabIcons does).
        let now = CACurrentMediaTime()
        let frame = min(run.to, run.frame + AnimationFrameTime(min(now - run.last, 1.0 / 30) * fps))
        plusRun = (frame, run.to, now)
        let done = frame >= run.to
        // The last frame goes into the configuration too, which the button keeps through its next layout.
        showPlusFrame(frame, settled: done)
        if done { stopPlus() }
    }
    /// The display link holds its target strongly; this keeps it from holding the toolbar.
    private final class PlusTicker: NSObject {
        weak var toolbar: ChatInputToolbar?
        init(_ toolbar: ChatInputToolbar) { self.toolbar = toolbar; super.init() }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { if let toolbar { toolbar.tickPlus() } else { link.invalidate() } }
        }
    }

    private var isPlusRotated: Bool {
        isEditingMessage || isAttachmentMode
    }

    /// Pairx: «+» held, as in Messages: the recent photos open at once (PairxChatController.plusHeld). Not while «+»
    /// stands as «×».
    var onPlusHold: ((UILongPressGestureRecognizer) -> Void)?
    /// Pairx: the finger lands on «+» (the attachment sheet reads the library ahead).
    var onPlusDown: (() -> Void)?
    /// Pairx: the «+» the attachment menu grows out of and folds back into.
    var plusView: UIView { plusButton }
    @objc private func plusHeld(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began, isPlusRotated || !plusButton.isEnabled { return }
        onPlusHold?(gesture)
    }

    enum ActionMode {
        case audio
        case video
    }
    private(set) var actionMode: ActionMode = .audio {
        didSet {
            // The microphone's side petals rise and close into the round's ring (the owner's marks, composer.py
            // `record`), drawn into the button frame by frame; before iOS 26, a crossfade.
            if #available(iOS 26.0, *) {
                let showsMark = shownSendIcon == "mic.fill" || shownSendIcon == "video.fill"
                // The move starts before the button is told of the new mode: the button applies its image on its next
                // layout, which drew the end for a frame before the move. The new mark goes into it once the move ends.
                if oldValue != actionMode, showsMark, !UIAccessibility.isReduceMotionEnabled, let frames = recordFrames {
                    let toRound = actionMode == .video
                    recordPlayer.play(frames, from: toRound ? 0 : Self.recordHalf, to: toRound ? Self.recordHalf : 2 * Self.recordHalf,
                                      show: { [weak self] image in self?.sendButton.imageView?.image = image },
                                      finish: { [weak self] in self?.updateButtonStates(animated: false) })
                }
                updateButtonStates(animated: false)
                largeMicIcon.image = recordMark(actionMode)
            } else {
                UIView.transition(with: sendButton, duration: 0.15, options: .transitionCrossDissolve, animations: {
                    self.updateButtonStates(animated: false)
                    self.largeMicIcon.image = self.recordMark(self.actionMode)
                })
            }
        }
    }
    /// Frames of one half of the record file: microphone → round is 0…recordHalf, round → microphone the rest.
    private static let recordHalf: AnimationFrameTime = 24
    /// The owner's microphone and round marks and the move between them (assets/branding/lottie/source/composer.py).
    private lazy var recordFrames: LottieFrames? = LottieFrames.shared(file: "pairx-composer-record", side: 32)
    private let recordPlayer = LottieFramePlayer()
    /// The mark at rest for a mode; the system symbol only if the file is missing.
    private func recordMark(_ mode: ActionMode) -> UIImage? {
        recordFrames?.still(mode == .audio ? 0 : Self.recordHalf) ?? UIImage(systemName: mode == .audio ? "mic.fill" : "video.fill")
    }

    /// The symbols' own animated change (iOS 26, where a button's configuration takes one): it morphs where the two
    /// symbols share a shape, and rolls in by layer where they do not. Before, the callers crossfade.
    static func symbolTransition(_ config: inout UIButton.Configuration) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if #available(iOS 26.0, *) {
            config.symbolContentTransition = UISymbolContentTransition(.replace.magic(fallback: .replace.downUp.byLayer))
        }
    }

    /// Pairx: the record button offers its camera mode only while the server accepts round video messages.
    /// A tap on the mic (it records only while held): what to do.
    var onHoldHint: ((String) -> Void)?
    /// A picture pasted into the field (ChatInputTextView.onPasteImage).
    var onPasteImage: ((UIImage) -> Void)?
    private var sentWords: String?
    /// The words the flight took (takeSendFlight): only they are hidden, never what was typed after them.
    private var flownWords: String?

    /// The field as the words leave it, for the bubble to grow out of (ChatCollectionViewController.flySent): the field's
    /// and its words, in window coordinates. The field keeps its words until the store clears it, which happens as the
    /// bubble appears.
    /// The words have flown out: the field shows none until it is cleared or a second has passed (nothing was sent).
    func hideSentWords() {
        guard let words = flownWords, textView.text == words else { return }
        textView.alpha = 0
        sentWords = words
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.sentWords == words else { return }
            self.sentWords = nil; self.textView.alpha = 1
        }
    }
    func takeSendFlight() -> ChatCollectionViewController.SendFlight? {
        guard !textView.text.isEmpty, textView.window != nil, let words = textView.snapshotView(afterScreenUpdates: false) else { return nil }
        flownWords = textView.text
        let wordsFrame = textView.convert(textView.bounds, to: nil)
        let firstGlyph = CGPoint(x: wordsFrame.minX + textView.textContainerInset.left + textView.textContainer.lineFragmentPadding,
                                 y: wordsFrame.minY + textView.textContainerInset.top - textView.contentOffset.y)
        return .init(field: nil, fieldFrame: pillView.convert(pillView.bounds, to: nil), fieldRadius: min(pillView.bounds.height / 2, 22),
                     words: words, wordsFrame: wordsFrame, firstGlyph: firstGlyph, at: CACurrentMediaTime())
    }
    private static let holdHintShownKey = "composer.holdHintShown"
    var videoModeAvailable = false {
        didSet { if !videoModeAvailable, actionMode == .video, !isRecording { actionMode = .audio } }
    }

    private(set) var isRecording: Bool = false
    private(set) var isRecordingLocked: Bool = false
    private lazy var textViewTapGesture: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: self, action: #selector(textViewTapped))
        gesture.cancelsTouchesInView = false
        return gesture
    }()

    // MARK: - Banner (Reply / Edit / URL Preview)

    enum BannerKind: Equatable {
        case none
        case reply
        case edit
        case attachment
        /// Pairx: photos and videos picked together, a strip of thumbnails until they go as an album.
        case album
        case urlPreview(url: String)
    }
    private(set) var bannerKind: BannerKind = .none
    private var bannerIsShown = false

    var onBannerDismiss: (() -> Void)?
    var onURLPreviewDismiss: ((String) -> Void)?
    /// Pairx: the «×» of one item of the album, by its key.
    var onAlbumRemove: ((String) -> Void)?

    /// Pairx: with a quote its words under a quote mark, and for a message of another chat that chat after a dot. A tap on the banner offers to change both.
    func showReplyBanner(senderName: String, previewText: String, quote: Bool = false, chat: String? = nil) {
        let title = L10n.chat.replyTo(senderName) + (chat.map { " · \($0)" } ?? "")
        updateBanner(kind: .reply, title: title, text: previewText)
        guard quote, let mark = UIImage(systemName: "quote.opening", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)) else { return }
        let text = NSMutableAttributedString(attachment: NSTextAttachment(image: mark.withTintColor(accentColor, renderingMode: .alwaysOriginal)))
        text.append(NSAttributedString(string: " " + previewText, attributes: [.font: bannerTextLabel.font as Any, .foregroundColor: UIColor.pairxText]))
        bannerTextLabel.attributedText = text
    }

    func showEditBanner(text: String) {
        updateBanner(kind: .edit, title: L10n.chat.editing, text: text)
        isEditingMessage = true
    }

    /// A photo shows itself in the banner; other files keep their name only.
    func showAttachmentBanner(name: String, thumbnail: UIImage? = nil) {
        updateBanner(kind: .attachment, title: Strings.Composer.attachment, text: name)
        setBannerThumbnail(thumbnail)
    }

    /// Pairx: the album waiting to be sent: each item a thumbnail with
    /// its own «×», a video marked; the banner's «×» takes them all away.
    func showAlbumBanner(items: [(key: String, image: UIImage?, video: Bool)]) {
        let keys = items.map(\.key)
        if keys != albumKeys {
            albumKeys = keys
            albumStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for item in items { albumStack.addArrangedSubview(albumThumbnail(item)) }
        }
        updateBanner(kind: .album, title: "", text: "")
    }

    private func albumThumbnail(_ item: (key: String, image: UIImage?, video: Bool)) -> UIView {
        let side: CGFloat = 56
        let tile = UIView()
        tile.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([tile.widthAnchor.constraint(equalToConstant: side), tile.heightAnchor.constraint(equalToConstant: side)])
        let image = UIImageView(image: item.image)
        image.frame = CGRect(x: 0, y: 0, width: side, height: side)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        image.backgroundColor = UIColor.pairxMuted.withAlphaComponent(0.2)
        image.layer.cornerRadius = 8
        image.layer.cornerCurve = .continuous
        tile.addSubview(image)
        if item.video {
            let play = UIImageView(image: UIImage(systemName: "play.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)))
            play.tintColor = UIColor.white.withAlphaComponent(0.9)
            play.frame = CGRect(x: (side - 24) / 2, y: (side - 24) / 2, width: 24, height: 24)
            play.contentMode = .scaleAspectFit
            tile.addSubview(play)
        }
        let remove = UIButton(type: .system)
        // A white cross on a dark disc reads over any picture.
        let cross = UIImage.SymbolConfiguration(pointSize: 17).applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.55)]))
        remove.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: cross), for: .normal)
        remove.frame = CGRect(x: side - 26, y: 0, width: 26, height: 26)
        remove.accessibilityLabel = item.video ? Strings.Composer.removeVideo : Strings.Composer.removePhoto
        let key = item.key
        remove.addAction(UIAction { [weak self] _ in self?.onAlbumRemove?(key) }, for: .touchUpInside)
        tile.addSubview(remove)
        return tile
    }

    private func setBannerThumbnail(_ image: UIImage?) {
        bannerThumb.image = image
        bannerThumb.isHidden = image == nil
        bannerTextBesideBar.forEach { $0.isActive = image == nil }
        bannerTextBesideThumb.forEach { $0.isActive = image != nil }
    }

    /// Show a URL preview banner. Silently ignored if reply/edit banner is active.
    func showURLPreviewBanner(url: String, siteName: String?, title: String?) {
        switch bannerKind {
        case .reply, .edit, .attachment, .album: return
        default: break
        }
        let displayTitle: String
        if let siteName, !siteName.isEmpty { displayTitle = siteName }
        else if let host = URL(string: url)?.host { displayTitle = host }
        else { displayTitle = url }
        updateBanner(kind: .urlPreview(url: url), title: displayTitle, text: title ?? url)
    }

    /// Hide URL preview if currently shown. No-op for reply/edit banners.
    func hideURLPreviewBanner() {
        if case .urlPreview = bannerKind {
            hideBanner()
        }
    }

    func hideBanner() {
        guard bannerKind != .none || bannerIsShown || bannerHeightConstraint.constant != 0 || bannerView.alpha > 0 else { return }
        bannerKind = .none
        bannerIsShown = false
        isEditingMessage = false
        bannerHeightConstraint.constant = 0
        invalidateIntrinsicContentSize()
        let animations = {
            self.bannerView.alpha = 0
            self.superview?.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled {
            animations()
        } else {
            let animator = Self.heightAnimator(animations)
            animator.addCompletion { _ in self.delegate?.inputToolbarDidChangeHeight() }
            animator.startAnimation()
        }
        // Notify immediately so collection view adjusts insets
        delegate?.inputToolbarDidChangeHeight()
    }

    @objc private func bannerTapped() {
        if bannerKind == .reply { delegate?.inputToolbarDidTapReplyBanner() }
    }

    private func updateBanner(kind: BannerKind, title: String, text: String) {
        if kind != .attachment { setBannerThumbnail(nil) }
        let album = kind == .album
        albumStrip.isHidden = !album
        bannerBar.isHidden = album; bannerTitleLabel.isHidden = album; bannerTextLabel.isHidden = album
        if !album { albumKeys = [] }
        let kindChanged = bannerKind != kind
        let wasVisible = bannerIsShown
        // A banner already open that now says something else (a reply to another message, an edit in place of a
        // reply): its words dissolve into the new ones.
        if wasVisible, kindChanged || bannerTitleLabel.text != title || bannerTextLabel.text != text,
           window != nil, !UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            bannerView.layer.add(fade, forKey: "words")
        }
        bannerKind = kind
        bannerIsShown = true
        bannerTitleLabel.text = title
        bannerTitleLabel.textColor = accentColor
        bannerTextLabel.text = text
        bannerBar.backgroundColor = accentColor
        showBanner(animate: !wasVisible || kindChanged, wasVisible: wasVisible)
    }

    private func showBanner(animate: Bool, wasVisible: Bool) {
        bannerHeightConstraint.constant = bannerKind == .album ? 72 : 45
        invalidateIntrinsicContentSize()
        // A banner that comes opens the composer upwards and lifts the list with it in one motion, the way it
        // closes; one already there only changes what it says.
        guard animate, !wasVisible, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            superview?.layoutIfNeeded()
            bannerView.alpha = 1
            if animate { delegate?.inputToolbarDidChangeHeight() }
            return
        }
        // Its own content stands in place first, so only the composer's edge moves and no label flies in.
        bannerView.alpha = 0
        UIView.performWithoutAnimation { bannerView.layoutIfNeeded() }
        Self.heightAnimator {
            self.bannerView.alpha = 1
            self.superview?.layoutIfNeeded()
        }.startAnimation()
        delegate?.inputToolbarDidChangeHeight()
    }

    // MARK: - Colors

    private let accentColor = UIColor.pairxAccent

    // MARK: - Subviews

    // Reply / Edit banner (inside pill)
    private let bannerView = UIView()
    private let bannerBar = UIView()
    private let bannerTitleLabel = UILabel()
    private let bannerTextLabel = UILabel()
    private let bannerDismissButton = UIButton(type: .system)
    private let bannerThumb = UIImageView()
    private var bannerTextBesideBar: [NSLayoutConstraint] = []
    private var bannerTextBesideThumb: [NSLayoutConstraint] = []
    private let bannerSeparator = UIView()
    private var bannerHeightConstraint: NSLayoutConstraint!
    private let albumStrip = UIScrollView()
    private let albumStack = UIStackView()
    private var albumKeys: [String] = []

    // Plus / Trash button — plusButton inside plusContainer (rotate container, not glass button)
    private let plusContainer = UIView()
    private let plusButton = ChatToolbarHitButton(configuration: .plain())
    private let trashButton = ChatToolbarHitButton(configuration: .plain())

    // Text pill
    private let pillView = UIView()
    private let textView = ChatInputTextView()
    private let placeholderLabel = UILabel()

    // Send button
    private let sendButton = ChatToolbarHitButton(configuration: .plain())

    // Recording bar
    /// A locked voice recording's «pause» at the field's end; on a paused one, «Продолжить запись».
    private let recordControl = ChatToolbarHitButton(configuration: .plain())
    /// The paused recording: play, waveform, trim (VoiceDraftPanel).
    let voiceDraftPanel = VoiceDraftPanel()
    /// A paused voice recording is shown for listening and trimming instead of its clock.
    private(set) var isVoiceDraftShown = false
    private let recordingBar = UIView()
    private let recordingDot = UIView()
    private let recordingTimeLabel = UILabel()

    // Signal-style Voice Recording UI
    private let slideCancelLabel = UILabel()
    private let largeMicCircle = UIView()
    private lazy var largeMicIcon = UIImageView(image: recordMark(.audio))
    /// The lock above the held mic: glass like the composer's controls (iOS 26), a thin material before; it was a
    /// dark slab in the light theme.
    private let lockContainer: UIVisualEffectView = {
        if #available(iOS 26.0, *) { return UIVisualEffectView(effect: UIGlassEffect()) }
        return UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    }()
    private let lockIcon = UIImageView(image: UIImage(systemName: "lock.fill"))
    private let lockArrow = UIImageView(image: UIImage(systemName: "chevron.up"))

    // Long-press gesture for mic
    private var longPressGesture: UILongPressGestureRecognizer!
    private var micGestureDelegate: MicLongPressDelegate?
    private var longPressStartLocation: CGPoint = .zero
    private var didLockDuringGesture = false
    private let impactHaptic = UIImpactFeedbackGenerator(style: .medium)

    // Recording timer
    private var recordingTimer: CADisplayLink?
    private var recordingStartTime: Date?
    private var dotPulseTimer: Timer?

    // Height
    /// The field's one-line height: 44 pt on iOS 26, the chat header's capsules; 40 before.
    private let minTextHeight: CGFloat = { if #available(iOS 26.0, *) { return 44 }; return 40 }()
    /// iOS 26: the controls' size, the room kept above and below them, the edges' margin and the gap between them.
    private static let glassLayout: Bool = { if #available(iOS 26.0, *) { return true }; return false }()
    private static let controlSide: CGFloat = glassLayout ? 44 : 40
    private static let clearance: CGFloat = 8
    private static let edgeMargin: CGFloat = glassLayout ? 16 : 8
    private static let controlGap: CGFloat = glassLayout ? 12 : 6
    private let maxTextHeight: CGFloat = 120
    private var currentTextHeight: CGFloat = 40
    private var lastMeasuredTextWidth: CGFloat = 0

    // Glass effect views
    private var glassContainerView: UIVisualEffectView?
    /// Where the field's text, banner and buttons live: inside the system glass on iOS 26, so a touch on the field reaches
    /// the glass and it answers as the system's own (it lights and swells under the finger), as in Signal.
    private var pillContent: UIView { (pillGlassView as? UIVisualEffectView).flatMap { Self.glassLayout ? $0.contentView : nil } ?? pillView }
    /// «+», the field and the microphone inside one glass container, so their glass merges and morphs as the system's.
    private var controlsHost: UIView { glassContainerView?.contentView ?? self }
    private var pillGlassView: UIView?

    // Dynamic constraints for send button visibility
    private var pillTrailingToSend: NSLayoutConstraint!  // active when send visible
    /// Pairx: the text's end inside the pill, moved left while the calendar of scheduled messages is there.
    private var textTrailing: NSLayoutConstraint!
    private let scheduledButton = ChatToolbarHitButton(configuration: .plain())
    /// Pairx: stickers at the field's end; the keyboard's mark while the panel is open.
    private let stickerButton = ChatToolbarHitButton(configuration: .plain())
    private var scheduledTrailing: NSLayoutConstraint!
    /// Pairx bots: «/» in a bot's chat opens its commands.
    private let commandsButton = ChatToolbarHitButton(configuration: .plain())
    private var commandsTrailing: NSLayoutConstraint!
    var onCommands: (() -> Void)?
    /// Pairx bots: the toggle between the bot's keyboard and the system one.
    private let botKeyboardButton = ChatToolbarHitButton(configuration: .plain())
    private var botKeyboardTrailing: NSLayoutConstraint!
    var onBotKeyboardToggle: (() -> Void)?
    /// nil: the chat has no bot keyboard; true: it is the one shown in place of the system keyboard.
    var botKeyboardState: Bool? = nil {
        didSet {
            guard botKeyboardState != oldValue else { return }
            botKeyboardButton.isHidden = botKeyboardState == nil || restriction != nil || textOnly
            var config = botKeyboardButton.configuration ?? .plain()
            config.image = UIImage(systemName: botKeyboardState == true ? "keyboard" : "square.grid.2x2",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
            botKeyboardButton.configuration = config
            botKeyboardButton.accessibilityLabel = botKeyboardState == true ? Strings.Bots.keyboardSystem : Strings.Bots.keyboardBot
            layoutFieldButtons()
        }
    }
    /// The bot's keyboard in place of the system one, or the system one back.
    /// «/» in a rounded square, the size of the sticker mark, drawn in the button's colour.
    private static let commandsMark: UIImage = {
        let side: CGFloat = 24
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let box = UIBezierPath(roundedRect: CGRect(x: 2, y: 2, width: side - 4, height: side - 4), cornerRadius: 6)
            box.lineWidth = 1.8
            UIColor.black.setStroke()
            box.stroke()
            let slash = UIBezierPath()
            slash.move(to: CGPoint(x: 14.5, y: 7))
            slash.addLine(to: CGPoint(x: 9.5, y: 17))
            slash.lineWidth = 2
            slash.lineCapStyle = .round
            slash.stroke()
        }.withRenderingMode(.alwaysTemplate)
    }()
    /// Pairx bots: custom menu button (`setChatMenuButton`, `kind == "web_app"`) left of the input field.
    private let botMenuButton = ChatToolbarHitButton(configuration: .plain())
    var onBotMenu: (() -> Void)?
    var botMenuTitle: String? = nil {
        didSet {
            guard botMenuTitle != oldValue else { return }
            if let title = botMenuTitle {
                var config = PairxGlass.prominent(tint: .pairxAccentFill, foreground: .pairxOnAccentFill)
                config.cornerStyle = .capsule
                config.title = title
                config.image = UIImage(systemName: "arrow.up.forward.app", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
                config.imagePadding = 4
                config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 10)
                config.titleLineBreakMode = .byTruncatingTail
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] attributes in
                    var out = attributes
                    let base = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: self?.traitCollection).pointSize
                    out.font = UIFont.systemFont(ofSize: min(14, base), weight: .semibold)
                    return out
                }
                botMenuButton.configuration = config
                botMenuButton.accessibilityLabel = title
            }
            applyFieldOnly()
            setNeedsLayout()
        }
    }
    var commandsShown = false {
        didSet { if commandsShown != oldValue { commandsButton.isHidden = !showsCommands; layoutFieldButtons() } }
    }

    /// Pairx: the chat takes stickers: the button shows.
    var stickersShown = false {
        didSet { if stickersShown != oldValue { stickerButton.isHidden = !stickersShown || restriction != nil || textOnly; layoutFieldButtons() } }
    }
    /// Pairx: the sticker panel stands in for the keyboard: the button offers the keyboard back.
    var stickerPanelOpen = false {
        didSet { if stickerPanelOpen != oldValue { styleStickerButton() } }
    }
    /// The sticker mark's tap (assets/branding/lottie/source/composer.py): the face dips, springs with a blink and its
    /// corner flips. Its still frame is the design; without the file the button keeps the drawn mark.
    private lazy var stickerMotion: LottieAnimationView? = {
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/pairx-composer-sticker.json").path ?? ""
        guard let animation = LottieAnimation.filepath(path) else { return nil }
        let view = LottieAnimationView(animation: animation)
        view.isUserInteractionEnabled = false
        view.contentMode = .scaleAspectFit
        view.loopMode = .playOnce
        view.backgroundBehavior = .stop
        view.translatesAutoresizingMaskIntoConstraints = false
        stickerButton.addSubview(view)
        // The 24 pt mark in a canvas a tenth larger each side (composer.py's room for the motion).
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: stickerButton.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: stickerButton.centerYAnchor),
            view.widthAnchor.constraint(equalToConstant: 24 * 1.2),
            view.heightAnchor.constraint(equalToConstant: 24 * 1.2),
        ])
        return view
    }()
    private func playStickerMotion() {
        guard let motion = stickerMotion, !UIAccessibility.isReduceMotionEnabled else { return }
        motion.play(fromProgress: 0, toProgress: 1, loopMode: .playOnce)
    }

    private func styleStickerButton() {
        // The owner's sticker mark (PairxGlyph.stickers); a tap on it while the panel is open goes back to the keyboard.
        var config = UIButton.Configuration.plain()
        // The owner's two colours: #1852CC while the panel is open; at rest the label colour (#1C1C1E in the light theme).
        let tint: UIColor = stickerPanelOpen ? UIColor(red: 0x18 / 255, green: 0x52 / 255, blue: 0xCC / 255, alpha: 1) : .label
        if let motion = stickerMotion {
            // The animated mark draws itself, in the button's colour for this theme.
            let color = tint.resolvedColor(with: traitCollection)
            motion.setValueProvider(ColorValueProvider(color.lottieColorValue), keypath: AnimationKeypath(keypath: "**.Color"))
            config.image = nil
        } else {
            config.image = PairxGlyph.stickers.image(side: 24)
        }
        config.baseForegroundColor = tint
        // No symbol transition: the mark is a plain image (or none, under the animation), which such a change can blank.
        if #available(iOS 26.0, *) {
            stickerButton.configuration = config
        } else {
            UIView.transition(with: stickerButton, duration: 0.18, options: .transitionCrossDissolve) { self.stickerButton.configuration = config }
        }
        stickerButton.accessibilityLabel = stickerPanelOpen ? Strings.Composer.keyboard : Strings.Composer.stickers
    }
    /// The calendar and the sticker button at the field's end, and the room the text leaves them.
    private func layoutFieldButtons() {
        let calendar = scheduledCount > 0, stickers = stickersShown && restriction == nil && !textOnly
        let commands = showsCommands
        let botKeyboard = botKeyboardState != nil && restriction == nil && !textOnly
        scheduledTrailing.constant = stickers ? -40 : -4
        commandsTrailing.constant = -4 - (stickers ? 36 : 0) - (calendar ? 36 : 0)
        botKeyboardTrailing.constant = -4 - (stickers ? 36 : 0) - (calendar ? 36 : 0) - (commands ? 36 : 0)
        textTrailing.constant = -8 - (calendar ? 36 : 0) - (stickers ? 36 : 0) - (commands ? 36 : 0) - (botKeyboard ? 36 : 0)
        setNeedsLayout()
    }

    /// Pairx: held «Отправить» with words in the field offers «Отправить без звука» and «Отправить позже» (in «Избранное» —
    /// «Напомнить»).
    var sendOptions: (silent: Bool, schedule: Bool, saved: Bool) = (false, false, false) {
        didSet { if sendOptions != oldValue { updateSendMenu() } }
    }
    /// Pairx: my messages waiting in this chat: a calendar at the field's end opens them.
    var scheduledCount = 0 {
        didSet {
            guard scheduledCount != oldValue else { return }
            let shown = scheduledCount > 0
            scheduledButton.isHidden = !shown
            layoutFieldButtons()
            scheduledButton.accessibilityLabel = (sendOptions.saved ? Strings.Composer.remindersPrefix : Strings.Composer.scheduledPrefix) + String(scheduledCount)
            setNeedsLayout()
        }
    }

    /// The held «Отправить»'s menu, only for words: not an attachment, not an edit, and where the server takes it.
    private func updateSendMenu() {
        let offered = (sendOptions.silent || sendOptions.schedule) && canSend && !hasPendingAttachment && !isEditingMessage && !isRecording
        guard offered else { if sendButton.menu != nil { sendButton.menu = nil }; return }
        guard sendButton.menu == nil || sendMenuOptions != sendOptions else { return }
        sendMenuOptions = sendOptions
        var items: [UIMenuElement] = []
        if sendOptions.schedule {
            items.append(UIAction(title: sendOptions.saved ? Strings.Chat.remind : Strings.Scheduled.sendLater, image: UIImage(systemName: "clock")) { [weak self] _ in
                self?.delegate?.inputToolbarDidChooseSend(silent: false, later: true)
            })
        }
        if sendOptions.silent {
            items.append(UIAction(title: Strings.Composer.sendSilent, image: UIImage(systemName: "bell.slash")) { [weak self] _ in
                self?.delegate?.inputToolbarDidChooseSend(silent: true, later: false)
            })
        }
        sendButton.menu = UIMenu(children: items)
        sendButton.showsMenuAsPrimaryAction = false
    }
    private var sendMenuOptions: (silent: Bool, schedule: Bool, saved: Bool) = (false, false, false)
    private var pillTrailingToEdge: NSLayoutConstraint!   // active when send hidden

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        setupConstraints()
        setupGestures()
        updateButtonStates(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The height counts the bottom safe area once; a stale inset (the message menu closing over the toolbar) would
    /// stay inside the pill as an empty line, so the height is taken again whenever the inset changes.
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        invalidateIntrinsicContentSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = textView.bounds.width
        guard width > 0, abs(width - lastMeasuredTextWidth) > 0.5 else { return }
        lastMeasuredTextWidth = width
        invalidateIntrinsicContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // The animated sticker mark takes a resolved colour: the theme changed, so it is painted again.
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle { styleStickerButton() }
        guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory else { return }
        textView.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        fitTextInsetsToLine()
        invalidateIntrinsicContentSize()
        delegate?.inputToolbarDidChangeHeight()
    }

    // MARK: - Setup

    private func setupViews() {
        backgroundColor = .clear

        // iOS 26 groups the individual glass controls. The host owns the
        // fading edge backdrop; an older-iOS full-width blur creates a slab.
        if #available(iOS 26.0, *) {
            let glassContainer = UIVisualEffectView(effect: UIGlassContainerEffect())
            glassContainer.translatesAutoresizingMaskIntoConstraints = false
            insertSubview(glassContainer, at: 0)
            glassContainerView = glassContainer
        }

        // Plus button — Signal: glass capsule, 40×40
        configurePlusButton()

        // Trash button — red, hidden by default
        var trashConfig = PairxGlass.prominent(tint: .systemRed)
        trashConfig.image = UIImage(systemName: "trash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        trashButton.configuration = trashConfig
        trashButton.addTarget(self, action: #selector(trashTapped), for: .touchUpInside)
        trashButton.isHidden = true
        trashButton.alpha = 0

        // Pill view — Signal: interactive glass, 20pt radius
        if #available(iOS 26.0, *) {
            pillView.backgroundColor = .clear
            let glassEffect = UIGlassEffect()
            glassEffect.isInteractive = true
            let glass = UIVisualEffectView(effect: glassEffect)
            glass.translatesAutoresizingMaskIntoConstraints = false
            // The system's own corner shape: half the one-line height, so one line is a capsule and more lines a
            // rounded box; the glass is not clipped by hand, so its light and swell under the finger show.
            glass.cornerConfiguration = .uniformCorners(radius: .fixed(minTextHeight / 2))
            pillView.insertSubview(glass, at: 0)
            pillGlassView = glass
        } else {
            pillView.backgroundColor = .clear
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
            blur.translatesAutoresizingMaskIntoConstraints = false
            pillView.insertSubview(blur, at: 0)
            pillGlassView = blur
        }
        pillView.layer.cornerRadius = Self.glassLayout ? 0 : 20
        pillView.layer.cornerCurve = .continuous
        pillView.clipsToBounds = !Self.glassLayout

        // Text view
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textColor = .label
        textView.backgroundColor = .clear
        // A normal 17pt body line is about 20.3pt. Nine-point vertical insets
        // keep it below the 40pt visual pill minimum; the intrinsic-size
        // clamp below supplies the remaining room without making the pill 44pt.
        fitTextInsetsToLine()
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.showsVerticalScrollIndicator = false
        // Follows the chat's theme (its override reaches the text view): a dark keyboard under a light chat looked broken.
        textView.keyboardAppearance = .default
        // Keep the caret and selection handles distinct on the glass, in either theme.
        textView.tintColor = .systemBlue
        textView.delegate = self
        textView.onFormatChanged = { [weak self] in self?.refreshFormatAttributes() }
        textView.onRequestLinkEditor = { [weak self] in self?.presentLinkEditor() }
        textView.onPasteImage = { [weak self] image in
            guard let self, self.mediaAllowed else { return }
            self.onPasteImage?(image)
        }
        textView.applyDecorationTheme(accentColor: accentColor, textColor: .label)
        textView.accessibilityLabel = L10n.chat.messagePlaceholder
        plusButton.accessibilityLabel = Strings.Composer.addAttachment
        sendButton.accessibilityLabel = Strings.Chat.send
        trashButton.accessibilityLabel = Strings.Composer.deleteRecording

        // Placeholder
        placeholderLabel.text = L10n.chat.messagePlaceholder
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.textColor = .secondaryLabel
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.adjustsFontSizeToFitWidth = true
        placeholderLabel.minimumScaleFactor = 0.6

        // Send button — Signal: prominent glass, accent tint, capsule
        if #available(iOS 26.0, *) {
            var sendConfig = UIButton.Configuration.prominentGlass()
            sendConfig.image = UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
            sendConfig.baseForegroundColor = .pairxOnAccentFill
            sendConfig.cornerStyle = .capsule
            sendButton.configuration = sendConfig
            sendButton.tintColor = .pairxAccentFill
        } else {
            var sendConfig = UIButton.Configuration.filled()
            sendConfig.image = UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
            sendConfig.baseForegroundColor = .pairxOnAccentFill
            sendConfig.baseBackgroundColor = .pairxAccentFill
            sendConfig.cornerStyle = .capsule
            sendButton.configuration = sendConfig
        }
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        // The calendar of the chat's scheduled messages, at the field's end.
        var calendar = UIButton.Configuration.plain()
        calendar.image = UIImage(systemName: "calendar.badge.clock", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular))
        scheduledButton.configuration = calendar
        scheduledButton.tintColor = .pairxAccentFill
        scheduledButton.isHidden = true
        scheduledButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.delegate?.inputToolbarDidTapScheduled()
        }, for: .touchUpInside)
        styleStickerButton()
        var commands = UIButton.Configuration.plain()
        // Command mark: «/» in a rounded square (a slashed circle reads as «forbidden»).
        commands.image = Self.commandsMark
        commands.baseForegroundColor = .label
        commandsButton.configuration = commands
        commandsButton.accessibilityLabel = Strings.Bots.commandsButton
        botKeyboardButton.configuration = { var c = UIButton.Configuration.plain(); c.baseForegroundColor = .label; return c }()
        botKeyboardButton.isHidden = true
        botKeyboardButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onBotKeyboardToggle?()
        }, for: .touchUpInside)
        commandsButton.isHidden = true
        commandsButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onCommands?()
        }, for: .touchUpInside)
        stickerButton.tintColor = .label
        stickerButton.isHidden = true
        stickerButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.playStickerMotion()
            self?.delegate?.inputToolbarDidTapStickers()
        }, for: .touchUpInside)
        sendButton.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
        sendButton.alpha = 0

        // Recording bar
        recordingBar.isHidden = true
        recordingBar.alpha = 0
        recordingDot.backgroundColor = .systemRed
        recordingDot.layer.cornerRadius = 4
        recordingTimeLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        recordingTimeLabel.textColor = .label
        recordingTimeLabel.text = "0:00"
        recordControl.configuration = .plain()
        recordControl.tintColor = .label
        recordControl.isHidden = true
        recordControl.alpha = 0
        recordControl.addAction(UIAction { [weak self] _ in self?.recordControlTapped() }, for: .touchUpInside)
        voiceDraftPanel.isHidden = true
        voiceDraftPanel.alpha = 0

        // Banner (inside pill, above text input)
        bannerView.alpha = 0
        bannerView.backgroundColor = .clear
        bannerView.clipsToBounds = true
        // 2pt wide accent bar with rounded pill caps
        bannerBar.backgroundColor = accentColor
        bannerBar.layer.cornerRadius = 1
        // 15pt medium title in accent color
        bannerTitleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        bannerTitleLabel.textColor = accentColor
        // 15pt regular text in primary color (white in dark mode)
        bannerTextLabel.font = .systemFont(ofSize: 15)
        bannerTextLabel.textColor = .pairxText
        bannerTextLabel.lineBreakMode = .byTruncatingTail
        // X icon in muted color
        let xConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        bannerDismissButton.setImage(UIImage(systemName: "xmark", withConfiguration: xConfig), for: .normal)
        bannerDismissButton.tintColor = .pairxMuted
        bannerDismissButton.accessibilityLabel = Strings.Common.close
        bannerDismissButton.addTarget(self, action: #selector(bannerDismissTapped), for: .touchUpInside)

        bannerThumb.contentMode = .scaleAspectFill
        bannerThumb.clipsToBounds = true
        bannerThumb.layer.cornerRadius = 5
        bannerThumb.layer.cornerCurve = .continuous
        bannerThumb.isHidden = true
        bannerView.addSubview(bannerThumb)
        bannerView.addSubview(bannerBar)
        bannerView.addSubview(bannerTitleLabel)
        bannerView.addSubview(bannerTextLabel)
        bannerView.addSubview(bannerDismissButton)
        bannerView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(bannerTapped)))
        albumStrip.showsHorizontalScrollIndicator = false
        albumStrip.alwaysBounceHorizontal = true
        albumStrip.isHidden = true
        albumStack.axis = .horizontal
        albumStack.spacing = 6
        albumStack.alignment = .center
        albumStack.translatesAutoresizingMaskIntoConstraints = false
        albumStrip.addSubview(albumStack)
        bannerView.addSubview(albumStrip)

        // Signal-style Voice UI setup
        slideCancelLabel.text = Strings.Composer.slideCancel
        slideCancelLabel.font = .systemFont(ofSize: 15, weight: .regular)
        slideCancelLabel.textColor = .secondaryLabel
        slideCancelLabel.alpha = 0
        
        largeMicCircle.backgroundColor = .systemRed
        largeMicCircle.layer.cornerRadius = 35
        largeMicCircle.alpha = 0
        
        largeMicIcon.tintColor = .white
        largeMicIcon.contentMode = .scaleAspectFit
        
        lockContainer.layer.cornerRadius = 20
        lockContainer.clipsToBounds = true
        lockContainer.alpha = 0
        lockIcon.tintColor = .label
        lockArrow.tintColor = .secondaryLabel
        
        largeMicCircle.addSubview(largeMicIcon)
        lockContainer.contentView.addSubview(lockIcon)
        lockContainer.contentView.addSubview(lockArrow)

        // Add subviews

        controlsHost.addSubview(plusContainer)
        controlsHost.addSubview(trashButton)
        controlsHost.addSubview(botMenuButton)
        controlsHost.addSubview(pillView)
        controlsHost.addSubview(sendButton)
        botMenuButton.maximumContentSizeCategory = .accessibilityMedium
        botMenuButton.isHidden = true
        botMenuButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        botMenuButton.setContentHuggingPriority(.required, for: .horizontal)
        botMenuButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onBotMenu?()
        }, for: .touchUpInside)

        pillContent.addSubview(bannerView)
        pillContent.addSubview(textView)
        pillContent.addSubview(placeholderLabel)
        pillContent.addSubview(scheduledButton)
        pillContent.addSubview(stickerButton)
        pillContent.addSubview(commandsButton)
        pillContent.addSubview(botKeyboardButton)
        pillContent.addSubview(recordingBar)
        pillContent.addSubview(voiceDraftPanel)
        pillContent.addSubview(recordControl)

        recordingBar.addSubview(recordingDot)
        recordingBar.addSubview(recordingTimeLabel)
        
        addSubview(slideCancelLabel)
        addSubview(lockContainer)
        addSubview(largeMicCircle)
    }

    private func configurePlusButton() {
        // The animated mark draws itself over the glass; the symbol only when the file is missing.
        // The animated mark's resting frame; the symbol only when the file is missing.
        let symbol = plusImage(0) ?? UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        DispatchQueue.main.async { [weak self] in self?.prewarmPlus() }
        if #available(iOS 26.0, *) {
            var config = UIButton.Configuration.glass()
            config.image = symbol
            config.baseForegroundColor = .label
            config.cornerStyle = .capsule
            plusButton.configuration = config
        } else {
            var config = UIButton.Configuration.filled()
            config.image = symbol
            config.baseForegroundColor = .label
            config.baseBackgroundColor = UIColor.pairxSurface
            config.cornerStyle = .capsule
            plusButton.configuration = config
        }
        plusButton.addTarget(self, action: #selector(plusTapped), for: .touchUpInside)
        plusButton.addTarget(self, action: #selector(plusDown), for: .touchDown)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(plusHeld(_:)))
        hold.minimumPressDuration = 0.3
        // A tap answers at once: by default the recognizer held the lifted finger back from «+» for ~0.15 s.
        hold.delaysTouchesEnded = false
        plusButton.addGestureRecognizer(hold)

        // Add button inside container (container rotates, glass button stays intact)
        plusContainer.addSubview(plusButton)
        plusButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            plusButton.centerXAnchor.constraint(equalTo: plusContainer.centerXAnchor),
            plusButton.centerYAnchor.constraint(equalTo: plusContainer.centerYAnchor),
            plusButton.widthAnchor.constraint(equalToConstant: Self.controlSide),
            plusButton.heightAnchor.constraint(equalToConstant: Self.controlSide),
        ])
    }

    @objc private func bannerDismissTapped() {
        if case .urlPreview(let url) = bannerKind {
            hideBanner()
            onURLPreviewDismiss?(url)
            return
        }
        hideBanner()
        onBannerDismiss?()
    }

    private func setupConstraints() {
        for v: UIView in [albumStrip, bannerView, bannerBar, bannerThumb, bannerTitleLabel, bannerTextLabel, bannerDismissButton, plusContainer, trashButton, botMenuButton, pillView, sendButton, textView, placeholderLabel, recordingBar, voiceDraftPanel, recordControl, recordingDot, recordingTimeLabel, slideCancelLabel, largeMicCircle, largeMicIcon, lockContainer, lockIcon, lockArrow, scheduledButton, stickerButton, commandsButton, botKeyboardButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        glassContainerView?.translatesAutoresizingMaskIntoConstraints = false

        bannerHeightConstraint = bannerView.heightAnchor.constraint(equalToConstant: 0)
        textTrailing = textView.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -8)
        scheduledTrailing = scheduledButton.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -4)
        commandsTrailing = commandsButton.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -4)
        botKeyboardTrailing = botKeyboardButton.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -4)

        var constraints = [
            // Banner (inside pill, above text view)
            bannerView.topAnchor.constraint(equalTo: pillView.topAnchor),
            bannerView.leadingAnchor.constraint(equalTo: pillView.leadingAnchor),
            bannerView.trailingAnchor.constraint(equalTo: pillView.trailingAnchor),
            bannerHeightConstraint!,

            // Bar x=12, y=8, 2pt wide, height = 45-10 = 35pt
            bannerBar.leadingAnchor.constraint(equalTo: bannerView.leadingAnchor, constant: 12),
            bannerBar.topAnchor.constraint(equalTo: bannerView.topAnchor, constant: 8),
            bannerBar.heightAnchor.constraint(equalToConstant: 29),
            bannerBar.widthAnchor.constraint(equalToConstant: 2),
            // Title at y=7, 10pt after bar
            bannerTitleLabel.topAnchor.constraint(equalTo: bannerView.topAnchor, constant: 7),
            bannerTitleLabel.trailingAnchor.constraint(equalTo: bannerDismissButton.leadingAnchor, constant: -4),
            // Text at y≈25
            bannerThumb.leadingAnchor.constraint(equalTo: bannerBar.trailingAnchor, constant: 8),
            bannerThumb.centerYAnchor.constraint(equalTo: bannerBar.centerYAnchor),
            bannerThumb.widthAnchor.constraint(equalToConstant: 29),
            bannerThumb.heightAnchor.constraint(equalToConstant: 29),
            bannerTextLabel.topAnchor.constraint(equalTo: bannerView.topAnchor, constant: 25),
            bannerTextLabel.trailingAnchor.constraint(equalTo: bannerDismissButton.leadingAnchor, constant: -4),
            // Keep the full 44x45 dismiss target inside the 45pt banner so it
            // is not clipped by bannerView.
            bannerDismissButton.trailingAnchor.constraint(equalTo: bannerView.trailingAnchor),
            bannerDismissButton.topAnchor.constraint(equalTo: bannerView.topAnchor),
            bannerDismissButton.widthAnchor.constraint(equalToConstant: 44),
            bannerDismissButton.heightAnchor.constraint(equalToConstant: 45),

            // Pairx: the album's strip, beside the banner's «×».
            albumStrip.leadingAnchor.constraint(equalTo: bannerView.leadingAnchor, constant: 8),
            albumStrip.trailingAnchor.constraint(equalTo: bannerDismissButton.leadingAnchor),
            albumStrip.topAnchor.constraint(equalTo: bannerView.topAnchor, constant: 8),
            albumStrip.heightAnchor.constraint(equalToConstant: 56),
            albumStack.leadingAnchor.constraint(equalTo: albumStrip.contentLayoutGuide.leadingAnchor),
            albumStack.trailingAnchor.constraint(equalTo: albumStrip.contentLayoutGuide.trailingAnchor),
            albumStack.topAnchor.constraint(equalTo: albumStrip.contentLayoutGuide.topAnchor),
            albumStack.bottomAnchor.constraint(equalTo: albumStrip.contentLayoutGuide.bottomAnchor),
            albumStack.heightAnchor.constraint(equalTo: albumStrip.frameLayoutGuide.heightAnchor),

            // Plus container (40×40 Signal size) — rotates while glass button inside stays intact
            // Keep the 44pt hit container 6pt from the edge so its centered
            // 40pt visual control sits exactly 8pt from the edge.
            plusContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.glassLayout ? Self.edgeMargin : 6),
            plusContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: Self.glassLayout ? -Self.clearance : -6),
            plusContainer.widthAnchor.constraint(equalToConstant: 44),
            plusContainer.heightAnchor.constraint(equalToConstant: 44),

            // Trash button (same position)
            trashButton.centerXAnchor.constraint(equalTo: plusContainer.centerXAnchor),
            trashButton.centerYAnchor.constraint(equalTo: plusContainer.centerYAnchor),
            trashButton.widthAnchor.constraint(equalToConstant: 40),
            trashButton.heightAnchor.constraint(equalToConstant: 40),

            // Bot menu capsule (left of pill, right of plus)
            botMenuButton.leadingAnchor.constraint(equalTo: plusContainer.trailingAnchor, constant: Self.glassLayout ? 6 : 4),
            botMenuButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.clearance),
            botMenuButton.heightAnchor.constraint(equalToConstant: Self.controlSide),
            botMenuButton.widthAnchor.constraint(lessThanOrEqualToConstant: 108),

            // Pill (banner is inside the pill)
            // Container ends at x=50; +4 gives pill x=54 and a 6pt gap from
            // the centered visual control ending at x=48.
            pillView.topAnchor.constraint(equalTo: topAnchor, constant: Self.glassLayout ? Self.clearance : 4),
            pillView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.clearance),

            // Text view inside pill, below banner
            textView.topAnchor.constraint(equalTo: bannerView.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: pillView.leadingAnchor),
            textView.bottomAnchor.constraint(equalTo: pillView.bottomAnchor),
            textTrailing!,
            scheduledTrailing!,
            // Centred on the last line.
            scheduledButton.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: -(minTextHeight - 40) / 2),
            stickerButton.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -4),
            stickerButton.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: -(minTextHeight - 40) / 2),
            stickerButton.widthAnchor.constraint(equalToConstant: 40),
            stickerButton.heightAnchor.constraint(equalToConstant: 40),
            scheduledButton.widthAnchor.constraint(equalToConstant: 40),
            scheduledButton.heightAnchor.constraint(equalToConstant: 40),
            commandsTrailing!,
            botKeyboardTrailing!,
            botKeyboardButton.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: -(minTextHeight - 40) / 2),
            botKeyboardButton.widthAnchor.constraint(equalToConstant: 40),
            botKeyboardButton.heightAnchor.constraint(equalToConstant: 40),
            commandsButton.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: -(minTextHeight - 40) / 2),
            commandsButton.widthAnchor.constraint(equalToConstant: 40),
            commandsButton.heightAnchor.constraint(equalToConstant: 40),

            // Placeholder — centered on textView, not pill (pill includes banner)
            placeholderLabel.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 14),
            // A long notice in place of the text ends where the text would, before the field's buttons.
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),

            // Send button (40×40) — trailing & width only, leading managed dynamically
            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.edgeMargin),
            sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.clearance),
            sendButton.widthAnchor.constraint(equalToConstant: Self.controlSide),
            sendButton.heightAnchor.constraint(equalToConstant: Self.controlSide),

            // Recording bar
            recordingBar.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 14),
            recordingBar.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -14),
            // On the text's line, under a reply's or an edit's banner: centred on the whole pill it ran over the banner.
            recordingBar.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            recordingBar.heightAnchor.constraint(equalToConstant: 20),
            recordingDot.leadingAnchor.constraint(equalTo: recordingBar.leadingAnchor),
            recordingDot.centerYAnchor.constraint(equalTo: recordingBar.centerYAnchor),
            recordingDot.widthAnchor.constraint(equalToConstant: 8),
            recordingDot.heightAnchor.constraint(equalToConstant: 8),
            recordingTimeLabel.leadingAnchor.constraint(equalTo: recordingDot.trailingAnchor, constant: 10),
            recordingTimeLabel.centerYAnchor.constraint(equalTo: recordingBar.centerYAnchor),
            recordControl.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -4),
            recordControl.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            recordControl.widthAnchor.constraint(equalToConstant: 36),
            recordControl.heightAnchor.constraint(equalToConstant: 36),
            voiceDraftPanel.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 6),
            voiceDraftPanel.trailingAnchor.constraint(equalTo: recordControl.leadingAnchor, constant: -2),
            voiceDraftPanel.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            voiceDraftPanel.heightAnchor.constraint(equalToConstant: 36),
            
            // Signal-style Voice UI constraints
            largeMicCircle.widthAnchor.constraint(equalToConstant: 70),
            largeMicCircle.heightAnchor.constraint(equalToConstant: 70),
            largeMicCircle.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor),
            largeMicCircle.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            
            largeMicIcon.centerXAnchor.constraint(equalTo: largeMicCircle.centerXAnchor),
            largeMicIcon.centerYAnchor.constraint(equalTo: largeMicCircle.centerYAnchor),
            // The owner's mark on its canvas a tenth larger each side: as large as the system symbol was.
            largeMicIcon.widthAnchor.constraint(equalToConstant: 30),
            largeMicIcon.heightAnchor.constraint(equalToConstant: 30),
            
            slideCancelLabel.trailingAnchor.constraint(equalTo: largeMicCircle.leadingAnchor, constant: -20),
            slideCancelLabel.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            
            lockContainer.widthAnchor.constraint(equalToConstant: 40),
            lockContainer.heightAnchor.constraint(equalToConstant: 120),
            lockContainer.centerXAnchor.constraint(equalTo: largeMicCircle.centerXAnchor),
            lockContainer.bottomAnchor.constraint(equalTo: largeMicCircle.topAnchor, constant: -10),
            
            lockIcon.centerXAnchor.constraint(equalTo: lockContainer.centerXAnchor),
            lockIcon.topAnchor.constraint(equalTo: lockContainer.topAnchor, constant: 16),
            lockArrow.centerXAnchor.constraint(equalTo: lockContainer.centerXAnchor),
            lockArrow.bottomAnchor.constraint(equalTo: lockContainer.bottomAnchor, constant: -16)
        ]

        // Glass container / blur background
        if let glass = glassContainerView {
            constraints.append(contentsOf: [
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 50),
            ])
        }

        // Pill glass effect
        if let pillGlass = pillGlassView {
            constraints.append(contentsOf: [
                pillGlass.topAnchor.constraint(equalTo: pillView.topAnchor),
                pillGlass.leadingAnchor.constraint(equalTo: pillView.leadingAnchor),
                pillGlass.trailingAnchor.constraint(equalTo: pillView.trailingAnchor),
                pillGlass.bottomAnchor.constraint(equalTo: pillView.bottomAnchor),
            ])
        }

        NSLayoutConstraint.activate(constraints)

        // The title and text start after the accent bar, or after the photo when there is one.
        bannerTextBesideBar = [bannerTitleLabel.leadingAnchor.constraint(equalTo: bannerBar.trailingAnchor, constant: 10),
                               bannerTextLabel.leadingAnchor.constraint(equalTo: bannerBar.trailingAnchor, constant: 10)]
        bannerTextBesideThumb = [bannerTitleLabel.leadingAnchor.constraint(equalTo: bannerThumb.trailingAnchor, constant: 8),
                                 bannerTextLabel.leadingAnchor.constraint(equalTo: bannerThumb.trailingAnchor, constant: 8)]
        NSLayoutConstraint.activate(bannerTextBesideBar)

        // Dynamic pill trailing: Send/Mic button is always visible on the right outside the pill
        pillLeadingToPlus = pillView.leadingAnchor.constraint(equalTo: plusContainer.trailingAnchor, constant: Self.glassLayout ? Self.controlGap : 4)
        pillLeadingToBotMenu = pillView.leadingAnchor.constraint(equalTo: botMenuButton.trailingAnchor, constant: Self.glassLayout ? 6 : 4)
        pillLeadingToEdge = pillView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.edgeMargin)
        applyFieldOnly()
        pillTrailingToSend = pillView.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -Self.controlGap)
        pillTrailingToEdge = pillView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.edgeMargin)
        pillTrailingToEdge.isActive = false
        pillTrailingToSend.isActive = true
    }

    private func setupGestures() {
        longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleMicLongPress(_:)))
        // Signal uses an effectively immediate long-press, but our trailing button still
        // supports a regular tap to switch mic/video mode, so we keep a very short
        // non-zero threshold to avoid accidental recording on taps.
        longPressGesture.minimumPressDuration = Self.recordGestureMinimumPressDuration
        micGestureDelegate = MicLongPressDelegate(toolbar: self)
        longPressGesture.delegate = micGestureDelegate
        sendButton.addGestureRecognizer(longPressGesture)

        impactHaptic.prepare()
    }

    // MARK: - Layout

    /// One line of text fills the field's 44 pt exactly, as tall as the buttons beside it, whatever the system text
    /// size: fixed 11 pt insets made a larger text size's line 47-48 pt tall on an iPhone. Only
    /// an accessibility size whose line cannot fit with 6 pt above and below makes the field taller.
    private func fitTextInsetsToLine() {
        guard Self.glassLayout else {
            textView.textContainerInset = UIEdgeInsets(top: 9, left: 12, bottom: 9, right: 0)
            return
        }
        let line = (textView.font ?? .preferredFont(forTextStyle: .body)).lineHeight
        let vertical = max(6, floor((minTextHeight - ceil(line)) / 2 * 2) / 2)
        textView.textContainerInset = UIEdgeInsets(top: vertical, left: 14, bottom: vertical, right: 0)
    }

    /// The text scrolls inside the field once it is taller than the field may grow. The text view's own height is
    /// dropped as it starts scrolling: UIKit kept the full text's height it had measured, and a long pasted text held
    /// the field far above its 120 pt.
    private func setFieldScrolls(_ scrolls: Bool) {
        guard textView.isScrollEnabled != scrolls else { return }
        textView.isScrollEnabled = scrolls
        textView.invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        let fittingWidth = textView.bounds.width > 0 ? textView.bounds.width : 200
        let measuredTextHeight = textView.sizeThatFits(
            CGSize(width: fittingWidth, height: .greatestFiniteMagnitude)
        ).height
        let inputHeight = min(max(ceil(measuredTextHeight), minTextHeight), maxTextHeight)
        setFieldScrolls(measuredTextHeight > maxTextHeight)

        // The banner lives inside the pill and therefore must be included in
        // the pill's intrinsic height. The 4pt/8pt outer insets are the same
        // for the 40pt input. The safe area is the screen's to keep: it rests the
        // toolbar part of the way into the home indicator's area (lowerComposer).
        let pillHeight = inputHeight + (bannerIsShown ? bannerHeightConstraint.constant : 0)
        let toolbarHeight = pillHeight + (Self.glassLayout ? 2 * Self.clearance : 4 + 8)
        return CGSize(width: UIView.noIntrinsicMetric, height: toolbarHeight)
    }

    // MARK: - Button States

    fileprivate var canSend: Bool {
        let trimmed = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty || hasPendingAttachment
    }

    /// The symbol the trailing button shows now, to pop it only when it changes.
    private var shownSendIcon: String?

    @available(iOS 26.0, *)
    /// `morph`: the symbols' own change, only between two system symbols (the arrow and the tick). The microphone and the
    /// round are the owner's marks, plain images: a symbol transition to or from one left the button empty now and then.
    private static func sendConfiguration(icon: String, prominent: Bool, image: UIImage? = nil, morph: Bool = false) -> UIButton.Configuration {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        let weight: UIImage.SymbolWeight = prominent ? .bold : .medium
        config.image = image ?? UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: prominent ? 16 : 18, weight: weight))
        config.baseForegroundColor = prominent ? .pairxOnAccentFill : .label
        config.cornerStyle = .capsule
        if morph, image == nil { symbolTransition(&config) }
        return config
    }
    /// The button's pictures that are system symbols; the microphone and the round are marks unless their file is missing.
    private static func isSymbolIcon(_ icon: String?) -> Bool { icon == "arrow.up" || icon == "checkmark" }

    private func updateButtonStates(animated: Bool) {
        updateSendMenu()
        let showSend = canSend
        let showInField = !canSend && !isRecording

        // Disable mic long press when in send mode — prevents gesture from
        // delaying touchUpInside delivery on the send button.
        longPressGesture?.isEnabled = !showSend && !fieldOnly

        // Toggle pill trailing constraint: words only, the field runs to the edge until there is something to send.
        let sendShown = !fieldOnly || showSend
        // The one going off first: both on at once is a conflict for a moment.
        if sendShown { pillTrailingToEdge.isActive = false; pillTrailingToSend.isActive = true }
        else { pillTrailingToSend.isActive = false; pillTrailingToEdge.isActive = true }

        // Video recording uses a fullscreen overlay for all UI — hide the
        // entire toolbar (including send button) so it doesn't double up
        // with the overlay's controls.
        let isVideoRecording = isRecording && actionMode == .video
        let isVoiceRecording = isRecording && actionMode == .audio
        // The button turns into «send» or starts recording: a move between the two marks has nothing left to draw on.
        if showSend || isRecording || isRecordingLocked { recordPlayer.stop() }
        // The button turns from the microphone into «send» and back with a short pop, not a swap.
        // An edit is saved with a tick; anything else is sent with the arrow.
        let sendIcon = isRecordingLocked ? "arrow.up" : showSend ? (isEditingMessage ? "checkmark" : "arrow.up") : actionMode == .audio ? "mic.fill" : "video.fill"
        if animated, sendIcon != shownSendIcon, shownSendIcon != nil, !UIAccessibility.isReduceMotionEnabled {
            sendButton.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        }
        let morph = Self.isSymbolIcon(shownSendIcon) && Self.isSymbolIcon(sendIcon)
        let drawn = shownSendIcon == sendIcon && showSend && drawnToSend
        shownSendIcon = sendIcon
        drawnToSend = showSend && !isRecordingLocked
        // The one button is four: VoiceOver said «Отправить» over the microphone too.
        sendButton.accessibilityLabel = ["checkmark": Strings.Common.save, "mic.fill": Strings.Chat.previewVoice, "video.fill": Strings.Composer.videoMessage][sendIcon] ?? Strings.Chat.send
        sendButton.accessibilityHint = sendIcon == "mic.fill" || sendIcon == "video.fill"
            ? (videoModeAvailable ? Strings.Composer.holdHintSwitch : Strings.Composer.holdHint) : nil

        // What is shown and what is not, each by its alpha. A part that comes is unhidden before the motion and one
        // that goes is hidden only after it: hidden inside the animation, the recording bar and the bin vanished in
        // one frame while «+» and the field were still fading in over their place.
        let shown: [(view: UIView, on: Bool)] = [
            (sendButton, sendShown), (plusContainer, !(isVoiceRecording || fieldOnly)),
            (trashButton, isVoiceRecording), (recordingBar, isVoiceRecording && !isVoiceDraftShown),
            (voiceDraftPanel, isVoiceRecording && isVoiceDraftShown), (recordControl, isVoiceRecording && isRecordingLocked),
        ]
        updateRecordControl()
        buttonStateGeneration &+= 1
        let generation = buttonStateGeneration
        if animated { for part in shown where part.on { part.view.isHidden = false } }

        let changes = {
            self.alpha = isVideoRecording ? 0 : 1

            self.sendButton.transform = .identity
            for part in shown { part.view.alpha = part.on ? 1 : 0 }

            if self.isRecordingLocked {
                if #available(iOS 26.0, *) {
                    self.sendButton.configuration = Self.sendConfiguration(icon: "arrow.up", prominent: true, morph: morph)
                    self.sendButton.tintColor = .pairxAccentFill
                } else {
                    self.sendButton.configuration?.image = UIImage(systemName: "arrow.up")
                    self.sendButton.configuration?.baseBackgroundColor = .pairxAccentFill
                }
            } else if showSend {
                if #available(iOS 26.0, *) {
                    // The arrow already drawn stays as it is: glass given anew with every letter, while a finger was on
                    // the button, lost its colour and stayed dark.
                    if !drawn {
                        self.sendButton.configuration = Self.sendConfiguration(icon: sendIcon, prominent: true, morph: morph)
                        self.sendButton.tintColor = .pairxAccentFill
                    }
                } else {
                    self.sendButton.configuration?.image = UIImage(systemName: sendIcon)
                    self.sendButton.configuration?.baseBackgroundColor = .pairxAccentFill
                }
            } else {
                let icon = self.actionMode == .audio ? "mic.fill" : "video.fill"
                if #available(iOS 26.0, *) {
                    // The microphone is a plain glass button like «+», not a grey filled disc: only «send» is prominent.
                    // A move between the two marks under way is left to finish (`recordPlayer`).
                    if !self.recordPlayer.playing {
                        self.sendButton.configuration = Self.sendConfiguration(icon: icon, prominent: false, image: self.recordMark(self.actionMode))
                    }
                    self.sendButton.tintColor = nil
                } else {
                    self.sendButton.configuration?.image = self.recordMark(self.actionMode)
                    self.sendButton.configuration?.baseBackgroundColor = .pairxSurface
                }
            }

            // Voice-only chrome (red-dot recording bar + trash) shouldn't leak
            // into video recording, since the overlay owns those controls.
            // The field's own buttons step aside for the timer and «slide to cancel».
            self.stickerButton.alpha = isVoiceRecording ? 0 : 1
            self.commandsButton.alpha = isVoiceRecording ? 0 : 1
            self.botKeyboardButton.alpha = isVoiceRecording ? 0 : 1
            self.botMenuButton.alpha = isVoiceRecording ? 0 : 1
            self.scheduledButton.alpha = isVoiceRecording ? 0 : 1
            self.textView.alpha = self.isRecording ? 0 : 1
            self.placeholderLabel.alpha = self.isRecording ? 0 : (self.textView.text.isEmpty ? 1 : 0)
        }

        // Only the latest change hides anything: an earlier one ending late must not hide what came back since.
        let settle = { [weak self] in
            guard let self, self.buttonStateGeneration == generation else { return }
            for part in shown { part.view.isHidden = !part.on }
        }
        if animated {
            let animator = UIViewPropertyAnimator(duration: 0.25, dampingRatio: 0.645) {
                changes()
                self.layoutIfNeeded()
            }
            animator.addCompletion { _ in settle() }
            animator.startAnimation()
        } else {
            changes()
            settle()
        }
    }
    private var buttonStateGeneration: UInt = 0
    /// The button was last drawn as «send», with `shownSendIcon`.
    private var drawnToSend = false

    private func updatePlaceholder() {
        placeholderLabel.isHidden = !textView.text.isEmpty || isRecording
        // The first letter takes the bot's menu button away, the last one brings it back.
        if botMenuTitle != nil, botMenuButton.isHidden == showsBotMenu { applyFieldOnly(); setNeedsLayout() }
    }

    // Plus button animation is handled directly in setAttachmentMode (Signal pattern)

    // MARK: - Actions

    /// When «send» turned into the microphone, and the bin into «+», by a tap on them. A second quick tap was meant for the
    /// button that was there: it changed the microphone to the camera, or opened the attachments.
    private var sentAt: CFTimeInterval = 0, binnedAt: CFTimeInterval = 0
    private static func justNow(_ time: CFTimeInterval) -> Bool { CACurrentMediaTime() - time < 0.35 }

    @objc private func plusDown() { if !isPlusRotated { onPlusDown?() } }
    @objc private func plusTapped() {
        guard !Self.justNow(binnedAt) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        delegate?.inputToolbarDidTapPlus()
    }

    /// «Пауза» while recording, «Продолжить запись» on a paused one.
    private func updateRecordControl() {
        let name = isVoiceDraftShown ? "mic.fill" : "pause.fill"
        recordControl.configuration?.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        recordControl.tintColor = isVoiceDraftShown ? .pairxAccentFill : .label
        recordControl.accessibilityLabel = isVoiceDraftShown ? Strings.Composer.recordMore : Strings.Composer.pauseRecording
    }

    private func recordControlTapped() {
        guard isRecording, isRecordingLocked, actionMode == .audio else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if isVoiceDraftShown {
            voiceDraftPanel.stop()
            delegate?.inputToolbarDidResumeVoiceRecording()
        } else {
            // The clock stops at once; the panel comes when the host has closed the piece recorded so far.
            stopRecordingTimer()
            stopDotPulse()
            recordingDot.backgroundColor = .systemGray
            recordControl.isEnabled = false
            delegate?.inputToolbarDidPauseVoiceRecording()
        }
    }

    /// The paused recording, ready to be heard and trimmed: it takes the clock's place in the field.
    func showVoiceDraft(asset: AVAsset, duration: TimeInterval, levels: [Float]) {
        guard isRecording, actionMode == .audio else { return }
        stopRecordingTimer()
        stopDotPulse()
        if !isRecordingLocked { lockRecording() }
        recordControl.isEnabled = true
        voiceDraftPanel.show(asset: asset, duration: duration, levels: levels)
        isVoiceDraftShown = true
        updateButtonStates(animated: true)
    }

    /// Recording goes on after a pause; the clock carries on from `elapsed`.
    func resumeVoiceRecording(from elapsed: TimeInterval) {
        guard isRecording, actionMode == .audio else { return }
        voiceDraftPanel.clear()
        isVoiceDraftShown = false
        recordControl.isEnabled = true
        recordingDot.backgroundColor = .systemRed
        recordingStartTime = Date().addingTimeInterval(-elapsed)
        updateRecordingTime()
        startRecordingTimer()
        startDotPulse()
        updateButtonStates(animated: true)
    }

    /// The recording could not go on (the microphone failed): the paused one stays to send or delete.
    func resumeVoiceRecordingFailed() {
        recordControl.isEnabled = true
    }

    @objc private func trashTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        binnedAt = CACurrentMediaTime()
        cancelRecording()
    }

    @objc private func toggleActionMode() {
        guard !isRecording && !isRecordingLocked else { return }
        // No recording where the person may not attach: the tap says so, instead of teaching a hold that does nothing.
        guard mediaAllowed else { onHoldHint?(Strings.Composer.noRecordingsHere); return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        actionMode = videoModeAvailable && actionMode == .audio ? .video : .audio
        // «Удерживайте, чтобы записать» only the first time the button is tapped on this phone:
        // after that a tap just switches the mode.
        if !UserDefaults.standard.bool(forKey: Self.holdHintShownKey) {
            UserDefaults.standard.set(true, forKey: Self.holdHintShownKey)
            onHoldHint?(actionMode == .video ? Strings.Composer.holdVideo : Strings.Chat.holdToRecord)
        }
    }

    @objc private func sendTapped() {
        // The same words still in the field are those just sent, on their way out of it.
        if Self.justNow(sentAt), !canSend || textView.text == tappedWords { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if isRecordingLocked {
            sentAt = CACurrentMediaTime()
            finishRecording()
            return
        }
        guard canSend else {
            toggleActionMode()
            return
        }
        tellUntold()
        let message = outgoing()
        tappedWords = textView.text
        sentAt = CACurrentMediaTime()
        delegate?.inputToolbarDidTapSend(text: message.text, entities: message.entities)
    }

    // MARK: - Voice Recording Gesture

    @objc private func handleMicLongPress(_ gesture: UILongPressGestureRecognizer) {

        switch gesture.state {
        case .began:
            longPressStartLocation = gesture.location(in: self)
            didLockDuringGesture = false
            impactHaptic.impactOccurred()
            impactHaptic.prepare()
            startRecording()

        case .changed:
            guard isRecording, !isRecordingLocked else { return }
            let loc = gesture.location(in: self)
            let dy = loc.y - longPressStartLocation.y
            let dx = loc.x - longPressStartLocation.x

            if actionMode == .video {
                // Video mode: forward drag to ChatViewController so it can
                // move the inline circular preview (no voice UI involved).
                let clampedX = min(0, dx)
                let clampedY = min(0, dy)
                delegate?.inputToolbarDidUpdateVideoRecordingDrag(
                    translation: CGPoint(x: clampedX, y: clampedY)
                )
            } else {
                // The circle goes one way at a time, towards «cancel» or towards the lock, by how far the finger is
                // further along that way than along the other: on the slant between them it rests, and it leaves the
                // slant from rest. Given the whole of the larger distance, a slanting drag threw it from one axis to
                // the other, tens of points between two frames.
                let left = max(0, -dx), up = max(0, -dy)
                let x = -max(0, left - up), y = -max(0, up - left)
                let lockAlpha = max(0, min(1, -y / 80))
                let cancelAlpha = max(0, min(1, -x / 100))
                largeMicCircle.transform = CGAffineTransform(translationX: x, y: y)
                slideCancelLabel.transform = CGAffineTransform(translationX: x, y: 0)
                slideCancelLabel.alpha = 1 - cancelAlpha
                if x < 0 { lockContainer.alpha = 1 - cancelAlpha }
                lockArrow.alpha = 1 - lockAlpha * 2
            }

            if dy < -80 && !didLockDuringGesture {
                didLockDuringGesture = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                lockRecording()
            }

        case .cancelled, .failed:
            // The system took the touch (a call, Control Centre, an alert): the finger did not let go, so nothing is
            // sent. A voice recording stops listening and stays, locked, for the person to send or delete.
            guard isRecording, !didLockDuringGesture, !isRecordingLocked else { return }
            if actionMode == .audio { delegate?.inputToolbarDidInterruptVoiceRecording() } else { lockRecording() }

        case .ended:
            guard isRecording else { return }
            if didLockDuringGesture || isRecordingLocked { return }

            let loc = gesture.location(in: self)
            let dx = loc.x - longPressStartLocation.x

            if dx < -100 {
                cancelRecording()
            } else {
                finishRecording()
            }

        default: break
        }
    }

    // MARK: - Recording State

    private func resetVoiceUIAnimations() {
        UIView.animate(withDuration: 0.2) {
            self.largeMicCircle.alpha = 0
            self.lockContainer.alpha = 0
            self.slideCancelLabel.alpha = 0
            self.largeMicCircle.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
        }
    }

    func startRecording() {
        isRecording = true
        isRecordingLocked = false
        recordingDot.backgroundColor = .systemRed
        recordingStartTime = Date()
        recordingTimeLabel.text = "0:00"
        updateButtonStates(animated: true)
        startRecordingTimer()
        startDotPulse()

        // Voice mode shows the mic pulse + slide-to-lock/cancel hints in the toolbar.
        // Video mode hands control to the full-screen video circle overlay, so we
        // skip the in-toolbar voice UI.
        if actionMode == .audio {
            UIView.performWithoutAnimation {
                self.largeMicCircle.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
                self.lockContainer.transform = .identity
                self.slideCancelLabel.transform = .identity
                self.lockArrow.alpha = 1
            }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) {
                self.largeMicCircle.alpha = 1
                self.largeMicCircle.transform = .identity
                self.slideCancelLabel.alpha = 1
            }
            UIView.animate(withDuration: 0.2, delay: 0.8) {
                self.lockContainer.alpha = 1
            }
            delegate?.inputToolbarDidBeginVoiceRecording()
        } else {
            delegate?.inputToolbarDidBeginVideoRecording()
        }
    }

    /// A voice recording with no finger on the button («Голосовое сообщение» after an unanswered call): locked from its start.
    /// Nothing where the person may not record, or records already.
    func startLockedVoiceRecording() {
        guard !isRecording, restriction == nil, mediaAllowed, !textOnly, !isHidden else { return }
        actionMode = .audio
        startRecording()
        // The host turns it down while a call has the microphone.
        if isRecording { lockRecording() }
    }

    func lockRecording() {
        isRecordingLocked = true
        updateButtonStates(animated: true)
        resetVoiceUIAnimations()
        if actionMode == .audio {
            delegate?.inputToolbarDidLockVoiceRecording()
        } else {
            delegate?.inputToolbarDidLockVideoRecording()
        }
    }

    func cancelRecording() {
        stopRecordingTimer()
        stopDotPulse()
        endVoiceDraft()
        isRecording = false
        isRecordingLocked = false
        updateButtonStates(animated: true)
        resetVoiceUIAnimations()
        if actionMode == .audio {
            delegate?.inputToolbarDidCancelVoiceRecording()
        } else {
            delegate?.inputToolbarDidCancelVideoRecording()
        }
    }

    func finishRecording() {
        stopRecordingTimer()
        stopDotPulse()
        endVoiceDraft()
        isRecording = false
        isRecordingLocked = false
        updateButtonStates(animated: true)
        resetVoiceUIAnimations()
        if actionMode == .audio {
            delegate?.inputToolbarDidFinishVoiceRecording()
        } else {
            delegate?.inputToolbarDidFinishVideoRecording()
        }
    }

    /// The voice recording stopped listening (the app left the screen, a call, the time limit, the system took the
    /// touch): the clock and the red dot stop, and what was said stays, locked, until the person sends or deletes it.
    /// A recording never goes out by itself.
    func pauseVoiceRecording() {
        guard isRecording, actionMode == .audio else { return }
        stopRecordingTimer()
        stopDotPulse()
        recordingDot.backgroundColor = .systemGray
        if !isRecordingLocked { lockRecording() }
    }

    /// «Отправить» was refused (slow mode): the recording is not given up with the buttons, it stays paused in the field
    /// until it is sent or deleted.
    func keepVoiceRecording() {
        guard actionMode == .audio else { return }
        isRecording = true
        isRecordingLocked = true
        recordingDot.backgroundColor = .systemGray
        updateButtonStates(animated: true)
    }

    /// External reset used when the video overlay's own X / stop buttons end
    /// the session (outside of the long-press gesture). Returns the toolbar
    /// to its idle visual state without firing any delegate recording callbacks.
    func forceResetRecordingUI() {
        stopRecordingTimer()
        stopDotPulse()
        endVoiceDraft()
        isRecording = false
        isRecordingLocked = false
        didLockDuringGesture = false
        updateButtonStates(animated: true)
        resetVoiceUIAnimations()
    }

    private func endVoiceDraft() {
        voiceDraftPanel.stop()
        isVoiceDraftShown = false
        recordControl.isEnabled = true
    }

    private func startRecordingTimer() {
        recordingTimer = CADisplayLink(target: self, selector: #selector(updateRecordingTime))
        recordingTimer?.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 15)
        recordingTimer?.add(to: .main, forMode: .common)
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    @objc private func updateRecordingTime() {
        guard let start = recordingStartTime else { return }
        let elapsed = Date().timeIntervalSince(start)
        let mins = Int(elapsed) / 60
        let secs = Int(elapsed) % 60
        recordingTimeLabel.text = String(format: "%d:%02d", mins, secs)
    }

    private func startDotPulse() {
        recordingDot.alpha = 1
        dotPulseTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            UIView.animate(withDuration: 0.3) {
                self?.recordingDot.alpha = self?.recordingDot.alpha == 1 ? 0 : 1
            }
        }
    }

    private func stopDotPulse() {
        dotPulseTimer?.invalidate()
        dotPulseTimer = nil
        recordingDot.alpha = 1
    }

    // Flag to distinguish programmatic becomeFirstResponder from user tap
    private var isProgrammaticActivation = false

    // MARK: - Custom Input View

    func setCustomInputView(_ customView: UIView?) {
        let wasFR = textView.isFirstResponder
        textView.inputView = customView
        if wasFR {
            textView.reloadInputViews()
        }
    }

    /// Call BEFORE setCustomInputView/activateTextInput to prevent textViewShouldBeginEditing delegate
    func markProgrammatic() {
        isProgrammaticActivation = true
    }

    func activateTextInput() {
        isProgrammaticActivation = true
        textView.becomeFirstResponder()
    }

    func deactivateTextInput() {
        textView.resignFirstResponder()
    }

    func viewDidAppear() {
        updateButtonStates(animated: false)
        setAttachmentMode(isAttachmentMode, animated: false)
    }

    var recordingDuration: TimeInterval {
        guard let start = recordingStartTime else { return 0 }
        return Date().timeIntervalSince(start)
    }

    private func updateTextViewTapGesture() {
        if isAttachmentMode {
            if textViewTapGesture.view == nil {
                textView.addGestureRecognizer(textViewTapGesture)
            }
        } else if textViewTapGesture.view != nil {
            textView.removeGestureRecognizer(textViewTapGesture)
        }
    }

    @objc private func textViewTapped() {
        guard isAttachmentMode else { return }
        delegate?.inputToolbarDidTapTextView()
    }
}

// MARK: - UITextViewDelegate

extension ChatInputToolbar: UITextViewDelegate {
    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
        isProgrammaticActivation = false
        return true
    }

    func textViewDidBeginEditing(_ textView: UITextView) { onBeginEditing?() }

    func textViewDidChange(_ textView: UITextView) {
        guard !cutting else { return }
        untold = false
        defer { keepCaretClearOfEdge() }
        if sentWords != nil { sentWords = nil; textView.alpha = 1 }
        refreshFormatAttributes()
        updatePlaceholder()
        updateButtonStates(animated: true)
        delegate?.inputToolbarTextDidChange(textView.text ?? "")

        let oldHeight = currentTextHeight
        let newSize = textView.sizeThatFits(CGSize(width: textView.frame.width, height: .greatestFiniteMagnitude))
        let newHeight = min(max(newSize.height, minTextHeight), maxTextHeight)
        setFieldScrolls(newSize.height > maxTextHeight)

        if abs(newHeight - oldHeight) > 1 {
            currentTextHeight = newHeight
            invalidateIntrinsicContentSize()
            Self.heightAnimator { self.superview?.layoutIfNeeded() }.startAnimation()
            delegate?.inputToolbarDidChangeHeight()
        }
    }

    /// Typing at the end of a field that has reached its height: the text scrolls to its very end, bottom inset
    /// included, so the last line keeps its margin instead of sitting on the field's edge.
    fileprivate func keepCaretClearOfEdge() {
        guard textView.isScrollEnabled, textView.selectedRange.location >= (textView.text as NSString).length else { return }
        let bottom = max(0, textView.contentSize.height - textView.bounds.height)
        if abs(textView.contentOffset.y - bottom) > 0.5 { textView.setContentOffset(CGPoint(x: 0, y: bottom), animated: false) }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        delegate?.inputToolbarDidEndEditing()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        ComposerFormatter.refreshTypingAttributes(in: textView, theme: composerTheme)
    }

    /// «Форматирование» second in the selection's menu, where Telegram puts it.
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard formattingEnabled, range.length > 0, let input = textView as? ChatInputTextView else { return nil }
        var actions = suggestedActions
        actions.insert(input.formatMenu(), at: min(1, actions.count))
        return UIMenu(children: actions)
    }

    fileprivate var composerTheme: ComposerFormatter.Theme { ChatInputTextView.formatTheme }

    fileprivate func refreshFormatAttributes() {
        ComposerFormatter.refreshAttributes(in: textView, theme: composerTheme)
    }

    fileprivate func presentLinkEditor() {
        let selection = textView.selectedRange
        guard selection.length > 0 else { return }
        let current = textView.attributedText?.attribute(MessageTextAttributes.textUrl, at: selection.location, effectiveRange: nil) as? String
        delegate?.inputToolbarRequestsLinkEditor(currentUrl: current) { [weak self] url in
            guard let self else { return }
            ComposerFormatter.applyTextUrl(url, in: self.textView, theme: self.composerTheme)
        }
    }
}

// MARK: - Mic Long Press Delegate

/// Prevents the mic long-press gesture from recognizing when the button is in send mode.
/// This ensures touchUpInside (send tap) isn't swallowed by the gesture recognizer.
private final class MicLongPressDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var toolbar: ChatInputToolbar?

    init(toolbar: ChatInputToolbar) {
        self.toolbar = toolbar
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let toolbar else { return false }
        // «Send» of a locked recording pressed a little longer is a tap too: taken for a new hold, it dropped the buttons
        // while the microphone went on, and none could be started again.
        return !toolbar.canSend && !toolbar.isRecording
    }
}
