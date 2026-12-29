import UIKit

/// The grey hints of an empty document: «Заголовок» in the first line, in the style
/// «Название», and «Начните писать…» in the second — the second one also when the title is written and the line under
/// it is still empty and the last. Drawn over the text, not in it: nothing of them reaches the model, VoiceOver reads them
/// as the text view's hint. Gone while something is being composed (marked text) or the role cannot edit.
extension DocEditorView {
    func refreshHints() {
        let text = storage.string as NSString
        let edits = store.role.edits && textView.markedTextRange == nil && !store.preview
        var title: CGRect?, body: CGRect?
        var titleFont = UIFont.preferredFont(forTextStyle: .title1), bodyFont = UIFont.preferredFont(forTextStyle: .body)
        if edits {
            let first = text.length > 0 ? text.paragraphRange(for: NSRange(location: 0, length: 0)) : NSRange(location: 0, length: 0)
            let firstEmpty = first.length <= 1
            if let font = text.length > 0 ? storage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil { titleFont = font }
            if firstEmpty, NSMaxRange(first) >= text.length {
                // The whole document is empty: both hints, the second one a line under the title.
                let line = lineRect(at: 0)
                title = line
                body = CGRect(x: line.minX, y: line.maxY + DocTextStyle.paragraphGap, width: line.width, height: bodyFont.lineHeight)
            } else if !firstEmpty, NSMaxRange(first) < text.length {
                let second = text.paragraphRange(for: NSRange(location: NSMaxRange(first), length: 0))
                if second.length <= 1, NSMaxRange(second) >= text.length {
                    if let font = storage.attribute(.font, at: second.location, effectiveRange: nil) as? UIFont { bodyFont = font }
                    body = lineRect(at: second.location)
                }
            }
        }
        place(titleHint, Strings.Docs.titlePlaceholder, titleFont, title)
        place(bodyHint, Strings.Docs.bodyHint, bodyFont, body)
        textView.accessibilityHint = title != nil ? Strings.Docs.titlePlaceholder : body != nil ? Strings.Docs.bodyHint : nil
    }

    /// The line at a UTF-16 offset, in the text view's coordinates, from the text's left margin to the right one.
    private func lineRect(at offset: Int) -> CGRect {
        guard let position = textView.position(from: textView.beginningOfDocument, offset: offset) else { return .zero }
        let caret = textView.caretRect(for: position)
        let left = textView.textContainerInset.left + textView.textContainer.lineFragmentPadding
        let width = textView.bounds.width - left - textView.textContainerInset.right - textView.textContainer.lineFragmentPadding
        return CGRect(x: max(caret.minX, left), y: caret.minY, width: max(0, width), height: caret.height)
    }

    private func place(_ label: UILabel, _ text: String, _ font: UIFont, _ rect: CGRect?) {
        guard let rect else { label.isHidden = true; return }
        if label.superview == nil {
            label.textColor = .pairxMuted
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            label.numberOfLines = 0
            textView.addSubview(label)
        }
        label.text = text
        label.font = font
        label.isHidden = false
        // One line sits centred on the caret's line; on the largest text a hint wraps and hangs from the line's top.
        let line = max(rect.height, font.lineHeight)
        let fitted = ceil(label.sizeThatFits(CGSize(width: rect.width, height: .greatestFiniteMagnitude)).height)
        let y = fitted > line ? rect.minY : rect.minY + (rect.height - line) / 2
        label.frame = CGRect(x: rect.minX, y: y, width: rect.width, height: max(line, fitted))
    }
}
