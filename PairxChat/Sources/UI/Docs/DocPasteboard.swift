import UIKit
import UniformTypeIdentifiers

/// What Word, Google Docs, Pages and Notes put on the iPhone's pasteboard, read into DocPaste's pieces. The source is untrusted: HTML is stripped of everything that could load something before UIKit reads it, RTF
/// is read without attachments, and more than `maxData` is refused. Plain text goes the text view's own way (it is one
/// replacement of the model either way).
enum DocPasteboard {
    /// What is read at most from the pasteboard (the text itself is limited again by the model: DocPaste.maxBytes).
    static let maxData = 4 * 1024 * 1024

    enum Read { case none, tooLarge, items([DocPaste.Item]) }

    /// Whether the pasteboard has formatted text for us (RTF or HTML).
    static func hasRich(_ pasteboard: UIPasteboard) -> Bool {
        pasteboard.contains(pasteboardTypes: [UTType.rtf.identifier, UTType.html.identifier, UTType.flatRTFD.identifier])
    }

    static func read(_ pasteboard: UIPasteboard) -> Read {
        let html = pasteboard.data(forPasteboardType: UTType.html.identifier)
            ?? (pasteboard.value(forPasteboardType: UTType.html.identifier) as? String)?.data(using: .utf8)
        let rtf = pasteboard.data(forPasteboardType: UTType.rtf.identifier)
        // Tables come whole from HTML (Google Docs, Word): prefer it when it has one; otherwise RTF, the richer of the two
        // in Word and Pages.
        if let html, let source = String(data: html, encoding: .utf8), source.range(of: "<table", options: .caseInsensitive) != nil {
            guard html.count <= maxData else { return .tooLarge }
            return items(html: source)
        }
        if let rtf {
            guard rtf.count <= maxData else { return .tooLarge }
            return items(rtf: rtf)
        }
        if let html, let source = String(data: html, encoding: .utf8) {
            guard html.count <= maxData else { return .tooLarge }
            return items(html: source)
        }
        return .none
    }

    static func items(rtf: Data) -> Read {
        guard let text = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                 documentAttributes: nil), text.length > 0 else { return .none }
        return .items(DocPasteReader.items(text, platform: platform))
    }

    static func items(html source: String) -> Read {
        let clean = DocPasteReader.sanitized(source)
        guard let text = try? NSAttributedString(data: Data(clean.utf8),
                                                 options: [.documentType: NSAttributedString.DocumentType.html,
                                                           .characterEncoding: String.Encoding.utf8.rawValue],
                                                 documentAttributes: nil), text.length > 0 else { return .none }
        return .items(DocPasteReader.items(text, platform: platform))
    }

    /// UIKit's half of the reading (Core/Docs' DocPasteReader stays on Foundation): UIFont, UIColor and
    /// NSParagraphStyle to plain facts, as the Mac's DocPasteboard.platform does with AppKit.
    static let platform = DocPasteReader.Platform(
        font: { value in
            guard let font = value as? UIFont else { return nil }
            let traits = font.fontDescriptor.symbolicTraits
            // Fonts named only by weight (Google Docs' «Arial» at 700) carry it in the descriptor's weight, not the trait.
            let weight = (font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat ?? 0
            return DocPasteReader.Font(bold: traits.contains(.traitBold) || weight >= UIFont.Weight.semibold.rawValue,
                                       italic: traits.contains(.traitItalic), mono: traits.contains(.traitMonoSpace),
                                       size: Double(font.pointSize))
        },
        rgb: { value in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard let color = value as? UIColor, color.getRed(&r, green: &g, blue: &b, alpha: &a), a > 0.1 else { return nil }
            func byte(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
            return byte(r) << 16 | byte(g) << 8 | byte(b)
        },
        paragraph: { value in
            guard let style = value as? NSParagraphStyle else { return nil }
            let cell = style.textBlocks.compactMap { $0 as? NSTextTableBlock }.last
            let align: DocAlign
            switch style.alignment {
            case .center: align = .center
            case .right: align = .right
            case .justified: align = .justify
            default: align = .left
            }
            return DocPasteReader.Paragraph(lists: style.textLists.map(\.markerFormat.rawValue),
                                            cell: cell.map { (ObjectIdentifier($0.table), $0.startingRow, $0.startingColumn) },
                                            headIndent: Double(style.headIndent), firstLineHeadIndent: Double(style.firstLineHeadIndent), align: align)
        })
}
