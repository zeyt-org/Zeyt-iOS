// Adapted from Oplexx Views/Chat/ChatInputTextView.swift; upstream provenance: ../../../Upstream/manifest.json
import UIKit

/// UITextView subclass for the chat composer with:
///   - Selection-menu format actions (Bold/Italic/Strike/Code/Spoiler/Link)
///   - Markdown parsing on paste (`**bold**` → bold attribute)
///   - Honors typing-attribute inheritance so formatting continues as the user types
///
/// State is carried on `attributedText` via `MessageTextAttributes.*` keys;
/// `ComposerFormatter.refreshAttributes(in:)` rebuilds the rendered font/color
/// after every edit (called from the toolbar's `textViewDidChange`).
final class ChatInputTextView: UITextView {

    /// Called whenever the user picks a format action or pastes markdown,
    /// giving the toolbar a chance to run a refresh pass.
    var onFormatChanged: (() -> Void)?

    /// Called when the user wants to set a concealed URL on the current selection.
    /// The toolbar surfaces a URL-entry alert and calls `applyTextUrl(_:)` with the result.
    var onRequestLinkEditor: (() -> Void)?
    /// A copied picture pasted into the field (a screenshot, a photo): it goes to the chat as a photo.
    /// nil where the chat takes no media.
    var onPasteImage: ((UIImage) -> Void)?

    convenience init() {
        // TextKit 1 with our custom layout manager so formatted text gets
        // backgrounds (inline code pill, pre/quote panels).
        let storage = NSTextStorage()
        let layout = ChatTextLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
    }

    private var chatLayoutManager: ChatTextLayoutManager? {
        layoutManager as? ChatTextLayoutManager
    }

    /// Update the accent + base colors used by the layout manager when drawing.
    /// Called by the toolbar whenever theme changes.
    func applyDecorationTheme(accentColor: UIColor, textColor: UIColor) {
        chatLayoutManager?.accentColor = accentColor
        chatLayoutManager?.textForegroundColor = textColor
        setNeedsDisplay()
    }

    /// Pairx: the server keeps formatting (`entities`). Without it the composer stays plain text.
    var formattingEnabled = false

    /// Pairx: the composer's own style, as the toolbar sets it. Not `font`: once the text is formatted that is the
    /// font of its first character, and a bold first word would make the whole text bold on the next refresh.
    static var formatTheme: ComposerFormatter.Theme {
        ComposerFormatter.Theme(baseFont: .preferredFont(forTextStyle: .body), baseColor: .label, linkColor: ChatMessageCell.linkTextColor)
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        // UIKit's own «Format» sets fonts, which a message does not carry; «Форматирование» below sets the runs.
        builder.remove(menu: .format)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(_mtfBold), #selector(_mtfItalic), #selector(_mtfStrikethrough),
             #selector(_mtfCode), #selector(_mtfSpoiler), #selector(_mtfLink),
             #selector(_mtfUnderline), #selector(_mtfQuote):
            return false
        case #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)), #selector(toggleUnderline(_:)):
            return formattingEnabled && selectedRange.length > 0
        case #selector(paste(_:)):
            // «Вставить» is offered for a copied picture too; UIKit offers it for text only.
            if onPasteImage != nil, UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    // MARK: - Keyboard shortcuts (Cmd+B / I / U)
    override var keyCommands: [UIKeyCommand]? { super.keyCommands }
    override func toggleBoldface(_ sender: Any?) { if formattingEnabled { toggle(MessageTextAttributes.bold) } }
    override func toggleItalics(_ sender: Any?) { if formattingEnabled { toggle(MessageTextAttributes.italic) } }
    override func toggleUnderline(_ sender: Any?) { if formattingEnabled { toggle(MessageTextAttributes.underline) } }

    // MARK: - Format actions

    /// «Форматирование» for the selection, in Telegram's order. The toolbar puts it into the edit menu.
    func formatMenu() -> UIMenu {
        let item = { (title: String, key: NSAttributedString.Key) in UIAction(title: title) { [weak self] _ in self?.toggle(key) } }
        return UIMenu(title: L10n.chat.fmtFormat, children: [
            item(L10n.chat.fmtQuote, MessageTextAttributes.blockQuote),
            item(L10n.chat.fmtSpoiler, MessageTextAttributes.spoiler),
            item(L10n.chat.fmtBold, MessageTextAttributes.bold),
            item(L10n.chat.fmtItalic, MessageTextAttributes.italic),
            item(L10n.chat.fmtMonospace, MessageTextAttributes.code),
            UIAction(title: L10n.chat.fmtLink) { [weak self] _ in self?.onRequestLinkEditor?() },
            item(L10n.chat.fmtStrikethrough, MessageTextAttributes.strikethrough),
            item(L10n.chat.fmtUnderline, MessageTextAttributes.underline),
            item(L10n.chat.fmtCode, MessageTextAttributes.pre),
        ])
    }

    @objc private func _mtfBold() { toggle(MessageTextAttributes.bold) }
    @objc private func _mtfItalic() { toggle(MessageTextAttributes.italic) }
    @objc private func _mtfUnderline() { toggle(MessageTextAttributes.underline) }
    @objc private func _mtfStrikethrough() { toggle(MessageTextAttributes.strikethrough) }
    @objc private func _mtfCode() { toggle(MessageTextAttributes.code) }
    @objc private func _mtfSpoiler() { toggle(MessageTextAttributes.spoiler) }
    @objc private func _mtfQuote() { toggle(MessageTextAttributes.blockQuote) }

    @objc private func _mtfLink() {
        onRequestLinkEditor?()
    }

    private func toggle(_ key: NSAttributedString.Key) {
        let before = text
        let theme = Self.formatTheme
        ComposerFormatter.toggleAttribute(key, in: self, theme: theme)
        // A quote or a code block gets line breaks around it: the draft must hear of the new text.
        if text != before { delegate?.textViewDidChange?(self) }
        onFormatChanged?()
    }

    // MARK: - Paste (markdown → attributes)

    override func paste(_ sender: Any?) {
        // Only intercept plain-text pastes. Rich pastes (NSAttributedString with
        // images, etc.) pass through to UIKit unchanged.
        let pb = UIPasteboard.general
        // A picture alone becomes an attachment; a picture copied with its text (a page) pastes the text.
        if let onPasteImage, pb.hasImages, !pb.hasStrings, let image = pb.image {
            onPasteImage(image)
            return
        }
        guard let string = pb.string, pb.hasStrings, !pb.hasImages else {
            super.paste(sender)
            return
        }

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font ?? UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: textColor ?? UIColor.label
        ]
        let parsed = NSAttributedString(string: string, attributes: baseAttrs)

        // If no markdown was found the parsed string is identical to input —
        // still go through our insert path so attributes propagate consistently.
        let current = NSMutableAttributedString(attributedString: attributedText ?? NSAttributedString())
        let insertRange = selectedRange
        if insertRange.location + insertRange.length <= current.length {
            current.replaceCharacters(in: insertRange, with: parsed)
        } else {
            current.append(parsed)
        }
        attributedText = current
        selectedRange = NSRange(location: insertRange.location + parsed.length, length: 0)
        // Programmatic attributedText changes do NOT fire `textViewDidChange`,
        // so the toolbar's send/mic button toggle, placeholder visibility,
        // and intrinsic height never update after a paste — the user has to
        // type a character to "wake it up". Notify the delegate manually so
        // the paste path matches user-edit behaviour.
        delegate?.textViewDidChange?(self)
        onFormatChanged?()
    }
}
