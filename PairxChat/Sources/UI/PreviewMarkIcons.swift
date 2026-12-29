import UIKit

/// SF Symbols in a line of text where emoji used to stand in for icons (`Core/Models/PreviewMark.swift`).
enum TextIcon {
    /// The symbol as a text attachment sized to `font` and painted in `color`, followed by a space.
    static func prefix(_ symbol: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        // One of Zeyt's own marks («pairx.apps», «pairx.views»…) by its SVG, sized and set on the line as a symbol is.
        if symbol.hasPrefix("pairx."), let mark = PairxGlyph.uiImage(symbol, pointSize: font.pointSize * 0.8) {
            let side = mark.size.width
            let attachment = NSTextAttachment(image: mark.withTintColor(color, renderingMode: .alwaysOriginal))
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: " ", attributes: [.font: font, .foregroundColor: color]))
            return result
        }
        let config = UIImage.SymbolConfiguration(font: font, scale: .small)
        if let image = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) {
            result.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
            result.append(NSAttributedString(string: " ", attributes: [.font: font, .foregroundColor: color]))
        }
        return result
    }

    /// `text` after the symbol, in one font and colour.
    static func line(_ symbol: String, _ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: prefix(symbol, font: font, color: color))
        result.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        return result
    }
}

extension PreviewMark {
    /// A preview line with its mark drawn as an icon; nil when the line has no mark.
    static func attributed(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString? {
        guard let (mark, rest) = split(text) else { return nil }
        return TextIcon.line(mark.symbol, rest.isEmpty ? plain(text) : rest, font: font, color: color)
    }
}
