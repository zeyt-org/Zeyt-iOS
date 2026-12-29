import Foundation

/// How a chat file opens (DocumentReaderController): what it is by its name, as the sender named it.
public enum DocumentKind: Equatable, Sendable {
    /// Pages to scroll through, with a page count and a search.
    case pdf
    /// Plain text and sources: shown as text in the reader's own type, whose size the reader changes.
    case text(monospaced: Bool)
    /// Word, Excel, PowerPoint and RTF: laid out by the system's web view.
    case office
    /// A picture sent as a file: the photo viewer's.
    case image
    /// Everything else: the system's preview where it has one, a card with «Открыть в…» where it has not.
    case other

    /// A text file past this is left to the system's preview: the reader holds its text whole.
    public static let textLimit: Int64 = 3 * 1024 * 1024
    /// A picture past this is left to the system's preview: the photo viewer decodes it whole.
    public static let imageLimit: Int64 = 16 * 1024 * 1024

    private static let prose: Set<String> = ["txt", "text", "md", "markdown", "rst", "srt", "vtt"]
    private static let sources: Set<String> = [
        "log", "csv", "tsv", "json", "xml", "yml", "yaml", "toml", "ini", "conf", "cfg", "properties", "gradle", "plist",
        "swift", "kt", "kts", "java", "py", "js", "mjs", "ts", "tsx", "jsx", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs",
        "go", "rs", "rb", "php", "sh", "zsh", "bash", "sql", "css", "scss", "tex", "lua", "dart", "proto", "diff", "patch",
    ]
    private static let offices: Set<String> = ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf"]
    private static let images: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp"]

    public static func of(name: String, size: Int64? = nil) -> DocumentKind {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if offices.contains(ext) { return .office }
        if images.contains(ext) { return (size ?? 0) <= imageLimit ? .image : .other }
        if prose.contains(ext) || sources.contains(ext) {
            return (size ?? 0) <= textLimit ? .text(monospaced: sources.contains(ext)) : .other
        }
        return .other
    }
}

/// A text file's bytes as text, and the page the reader shows it on.
public enum DocumentText {
    /// UTF-8 and UTF-16 by their marks, then UTF-8 without one, then what the bytes look like — a Russian file from
    /// Windows is as often in its own code page — and Windows Cyrillic when nothing fits. Nil only for no bytes.
    public static func decode(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        var converted: NSString?
        let guess = NSString.stringEncoding(for: data, encodingOptions: [
            .suggestedEncodingsKey: [String.Encoding.windowsCP1251.rawValue, String.Encoding.utf16.rawValue],
            .allowLossyKey: false,
        ], convertedString: &converted, usedLossyConversion: nil)
        if guess != 0, let converted { return converted as String }
        return String(data: data, encoding: .windowsCP1251) ?? String(decoding: data, as: UTF8.self)
    }

    /// The text as it stands, in a page that carries nothing of its own: the text is escaped, so a file is never
    /// markup. `size` is a percentage of the reading size; the colours are CSS colours of the app's theme.
    public static func page(_ text: String, monospaced: Bool, size: Int, background: String, ink: String) -> String {
        let family = monospaced ? "ui-monospace, Menlo, monospace" : "-apple-system, system-ui, sans-serif"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html { font-size: \(size)%; -webkit-text-size-adjust: none; }
        body { margin: 0; padding: 12px 16px 40px; background: \(background); color: \(ink);
               font: \(monospaced ? "0.82rem/1.5" : "1rem/1.5") \(family);
               white-space: pre-wrap; overflow-wrap: anywhere; }
        </style></head><body>\(escape(text))</body></html>
        """
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count + 64)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(character)
            }
        }
        return out
    }
}
