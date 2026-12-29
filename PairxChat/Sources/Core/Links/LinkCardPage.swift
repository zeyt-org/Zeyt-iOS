import Foundation

/// What a web page says of itself for a link's card: in a protected chat the
/// sender's app reads the page itself — the server would otherwise learn the address — and takes what the page's
/// Open Graph and title tags give, as the server's `links.rs` does for an open chat.
public enum LinkCardPage {
    public struct Card: Equatable, Sendable {
        public var title: String?
        public var description: String?
        public var siteName: String?
        /// The page's picture, an https address; nil when it names none.
        public var image: URL?
        public var isEmpty: Bool { title == nil && description == nil && image == nil }
    }

    /// The limits of a page and of its picture, as the relay's tunnel and the server's own fetches hold them.
    public static let pageBytes = 1024 * 1024, imageBytes = 5 * 1024 * 1024

    public static func card(html data: Data, page: URL) -> Card {
        // Only the head matters, and a page is bytes of a site's choosing: bounded, read as UTF-8 with what does not
        // decode replaced.
        let text = String(decoding: data.prefix(pageBytes), as: UTF8.self)
        let head = text.range(of: "</head", options: .caseInsensitive).map { String(text[..<$0.lowerBound]) } ?? text
        var found: [String: String] = [:]
        for tag in tags(named: "meta", in: head) {
            guard let key = (tag["property"] ?? tag["name"])?.lowercased(), let value = tag["content"], found[key] == nil else { continue }
            found[key] = value
        }
        let title = found["og:title"] ?? found["twitter:title"] ?? inner("title", in: head)
        let description = found["og:description"] ?? found["twitter:description"] ?? found["description"]
        let picture = (found["og:image:secure_url"] ?? found["og:image"] ?? found["twitter:image"]).flatMap { address -> URL? in
            guard let url = URL(string: clean(address, limit: 2048), relativeTo: page)?.absoluteURL, url.scheme?.lowercased() == "https", url.host != nil else { return nil }
            return url
        }
        return Card(title: words(title, 200), description: words(description, 400), siteName: words(found["og:site_name"], 80), image: picture)
    }

    private static func words(_ value: String?, _ limit: Int) -> String? {
        guard let value else { return nil }
        let text = clean(decoded(value), limit: limit)
        return text.isEmpty ? nil : text
    }

    /// One line without control characters, cut at `limit`.
    private static func clean(_ value: String, limit: Int) -> String {
        let flat = value.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }.joined()
        let squeezed = flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(squeezed.prefix(limit))
    }

    private static let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "laquo": "«", "raquo": "»", "mdash": "—", "ndash": "–", "hellip": "…"]

    /// The character references a title commonly carries; anything else stays as written.
    static func decoded(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var out = "", rest = Substring(value)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let end = after.prefix(10).firstIndex(of: ";") else { out += "&"; rest = after; continue }
            let name = String(after[..<end])
            var scalar: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") { scalar = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map(String.init) }
            else if name.hasPrefix("#") { scalar = UInt32(name.dropFirst(), radix: 10).flatMap(Unicode.Scalar.init).map(String.init) }
            else { scalar = named[name] }
            if let scalar { out += scalar; rest = after[after.index(after: end)...] } else { out += "&"; rest = after }
        }
        return out + rest
    }

    /// The attributes of every `<name …>` tag, lower-cased names; values with or without quotes.
    static func tags(named name: String, in html: String) -> [[String: String]] {
        var result: [[String: String]] = []
        var rest = Substring(html)
        while let open = rest.range(of: "<" + name, options: .caseInsensitive), result.count < 200 {
            let after = rest[open.upperBound...]
            guard let close = after.firstIndex(of: ">") else { break }
            defer { rest = after[after.index(after: close)...] }
            // `<metadata>` is not `<meta>`.
            guard let first = after.first, first.isWhitespace || first == "/" else { continue }
            result.append(attributes(after[..<close]))
        }
        return result
    }

    private static func attributes(_ body: Substring) -> [String: String] {
        var out: [String: String] = [:]
        var index = body.startIndex
        func skipSpace() { while index < body.endIndex, body[index].isWhitespace || body[index] == "/" { index = body.index(after: index) } }
        while index < body.endIndex {
            skipSpace()
            let start = index
            while index < body.endIndex, !body[index].isWhitespace, body[index] != "=", body[index] != "/" { index = body.index(after: index) }
            let key = body[start..<index].lowercased()
            skipSpace()
            guard index < body.endIndex, body[index] == "=" else { if key.isEmpty { break }; continue }
            index = body.index(after: index)
            skipSpace()
            guard index < body.endIndex else { break }
            var value: Substring
            if body[index] == "\"" || body[index] == "'" {
                let quote = body[index]
                let from = body.index(after: index)
                let to = body[from...].firstIndex(of: quote) ?? body.endIndex
                value = body[from..<to]
                index = to < body.endIndex ? body.index(after: to) : to
            } else {
                let from = index
                while index < body.endIndex, !body[index].isWhitespace { index = body.index(after: index) }
                value = body[from..<index]
            }
            if !key.isEmpty, out[key] == nil { out[key] = String(value) }
        }
        return out
    }

    private static func inner(_ name: String, in html: String) -> String? {
        guard let open = html.range(of: "<" + name, options: .caseInsensitive), let start = html[open.upperBound...].firstIndex(of: ">"),
              let close = html.range(of: "</" + name, options: .caseInsensitive, range: start..<html.endIndex) else { return nil }
        return String(html[html.index(after: start)..<close.lowerBound])
    }
}
