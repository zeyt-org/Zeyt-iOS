import Foundation

/// A link a message carries, as «Ссылки» of a chat's profile lists it: the card's page, or the first address of the text or of what was forwarded.
/// Port of SharedLink.kt.
public struct SharedLink: Equatable, Sendable {
    public var url: String
    public var title: String
    public var site: String

    private static let address = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}@])(https?://|www\.)[^\s<>«»"]+"#, options: .caseInsensitive)

    public static func of(_ m: Message) -> SharedLink? {
        of(card: m.link_preview, entities: m.entities, text: m.text, forward: m.forward_text)
    }

    public static func of(card: LinkPreview?, entities: [TextEntity]?, text: String, forward: String?) -> SharedLink? {
        guard let raw = card?.url ?? entities?.first(where: { $0.type == "text_link" })?.url ?? first(in: text) ?? forward.flatMap(first(in:)) else { return nil }
        // A sentence's last mark is not the address's.
        var trimmed = Substring(raw)
        while let last = trimmed.last, ".,)!?:;".contains(last) { trimmed = trimmed.dropLast() }
        let url = trimmed.lowercased().hasPrefix("www.") ? "https://" + trimmed : String(trimmed)
        var host = URLComponents(string: url)?.host ?? ""
        if host.lowercased().hasPrefix("www.") { host = String(host.dropFirst(4)) }
        if host.isEmpty { host = url }
        let title = card?.title.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? host
        let site = card?.site_name.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? host
        return SharedLink(url: url, title: title, site: site)
    }

    /// Where it leads, without the scheme: the second line of its row.
    public var shown: String {
        for scheme in ["https://", "http://"] where url.lowercased().hasPrefix(scheme) { return String(url.dropFirst(scheme.count)) }
        return url
    }

    private static func first(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = address.firstMatch(in: text, range: range), let found = Range(match.range, in: text) else { return nil }
        return String(text[found])
    }
}
