import UIKit

/// Reply options: the message's text, where the reader selects the words
/// to quote, and under it «Цитировать», «Ответить в другом чате» and, when a quote is chosen, «Убрать цитату».
/// The selection is the quote; the whole text answered elsewhere is a plain reply.
final class QuoteSheetController: UIViewController, UITextViewDelegate {
    var onQuote: ((QuoteDraft) -> Void)?
    var onElsewhere: ((QuoteDraft?) -> Void)?
    var onUnquote: (() -> Void)?

    private let sender: String
    private let body: String
    private let entities: [MessageTextEntity]
    private let initial: NSRange?
    private let quoted: Bool
    private let elsewhere: Bool
    private let textView = UITextView()
    private let hint = UILabel()
    /// The text's height: all of it, or as much as half the screen, the rest scrolling.
    private lazy var textHeight = textView.heightAnchor.constraint(equalToConstant: 44)
    private lazy var quoteButton = button(Strings.Quote.quote, symbol: "quote.opening", primary: true, action: #selector(quoteTapped))
    private lazy var elsewhereButton = button(Strings.Quote.replyElsewhere, symbol: "arrowshape.turn.up.right", primary: false, action: #selector(elsewhereTapped))
    private lazy var unquoteButton = button(Strings.Quote.unquote, symbol: "xmark", primary: false, action: #selector(unquoteTapped))

    /// `current`: the quote the reply has now, selected again; `selectAll`: «Цитировать» from the message's menu, the
    /// whole text to narrow down. `elsewhere`: whether the message may be answered in another chat from here.
    init(sender: String, body: String, entities: [MessageTextEntity], current: QuoteDraft?, selectAll: Bool, elsewhere: Bool) {
        self.sender = sender; self.body = body; self.entities = entities; self.elsewhere = elsewhere
        let length = (body as NSString).length
        if let current, current.offset + current.text.utf16.count <= length,
           (body as NSString).substring(with: NSRange(location: current.offset, length: current.text.utf16.count)) == current.text {
            initial = NSRange(location: current.offset, length: current.text.utf16.count)
        } else {
            initial = selectAll && length > 0 ? NSRange(location: 0, length: length) : nil
        }
        quoted = current != nil
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 20
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .appBackground

        let title = UILabel()
        title.text = Strings.Quote.title
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textAlignment = .center
        title.textColor = .pairxText
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        close.tintColor = .pairxMuted
        close.accessibilityLabel = Strings.Common.close
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        // The message, as a bubble shows it: its author over its text.
        let card = UIView()
        card.backgroundColor = .pairxSurface
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        let author = UILabel()
        author.text = sender
        author.font = .systemFont(ofSize: 15, weight: .semibold)
        author.textColor = .pairxAccent
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.attributedText = ChatMessageCell.previewAttributed(text: body, entities: entities, font: ChatMessageCell.textFont, color: .pairxText, linkColor: .pairxAccent)
        textView.tintColor = .pairxAccent
        textView.delegate = self
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .pairxMuted
        hint.numberOfLines = 0
        hint.textAlignment = .center

        let buttons = UIStackView(arrangedSubviews: [quoteButton] + (elsewhere ? [elsewhereButton] : []) + (quoted ? [unquoteButton] : []))
        buttons.axis = .vertical
        buttons.spacing = 8
        for view in [title, close, card, author, textView, hint, buttons] { view.translatesAutoresizingMaskIntoConstraints = false }
        card.addSubview(author); card.addSubview(textView)
        for view in [title, close, card, hint, buttons] { self.view.addSubview(view) }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 22),
            title.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            card.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            card.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            author.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            author.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            author.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            textView.topAnchor.constraint(equalTo: author.bottomAnchor, constant: 4),
            textView.leadingAnchor.constraint(equalTo: author.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: author.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            hint.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 14),
            buttons.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            buttons.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -12),
            textHeight,
        ])
        if let initial { textView.selectedRange = initial }
        update()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = textView.bounds.width
        guard width > 0 else { return }
        let fit = ceil(textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let height = min(fit, max(88, view.bounds.height * 0.4))
        if textHeight.constant != height { textHeight.constant = height }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The handles show only on a text view that is first responder.
        if let initial {
            textView.becomeFirstResponder()
            textView.selectedRange = initial
        }
    }

    func textViewDidChangeSelection(_ textView: UITextView) { update() }

    /// The selection without the spaces at its edges, as a quote; nil without words or over the limit.
    private var selection: QuoteDraft? {
        QuoteDraft.selected(textView.selectedRange, in: body).flatMap { $0.valid ? $0 : nil }
    }

    private var tooLong: Bool { textView.selectedRange.length > QuoteDraft.maxUnits }

    private func update() {
        quoteButton.isEnabled = selection != nil
        hint.text = tooLong ? Strings.Quote.tooLong : Strings.Quote.hint
    }

    @objc private func quoteTapped() {
        guard let draft = selection, !isBeingDismissed else { return }
        dismiss(animated: true) { [onQuote] in onQuote?(draft) }
    }

    @objc private func elsewhereTapped() {
        guard !isBeingDismissed else { return }
        // The whole text is the message itself: a plain reply, not a quote of all of it.
        let draft = selection.flatMap { $0.text == body.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : $0 }
        dismiss(animated: true) { [onElsewhere] in onElsewhere?(draft) }
    }

    @objc private func unquoteTapped() { if !isBeingDismissed { dismiss(animated: true) { [onUnquote] in onUnquote?() } } }
    @objc private func closeTapped() { if !isBeingDismissed { dismiss(animated: true) } }

    private func button(_ title: String, symbol: String, primary: Bool, action: Selector) -> UIButton {
        var configuration = primary ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        configuration.title = title
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        configuration.imagePadding = 8
        configuration.cornerStyle = .capsule
        configuration.buttonSize = .large
        configuration.baseBackgroundColor = primary ? .pairxAccentFill : .pairxSurface
        configuration.baseForegroundColor = primary ? .pairxOnAccentFill : (symbol == "xmark" ? .systemRed : .pairxAccent)
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }
}
