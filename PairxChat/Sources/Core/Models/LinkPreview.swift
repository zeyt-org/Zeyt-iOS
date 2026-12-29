import Foundation

/// A web page's card, as the server fetched it (`link_preview`): the reader's address never
/// reaches the site. `id` names its picture at /chat/photos/link/{id}; `photo` is nil when the page has none.
public struct LinkPreview: Codable, Equatable, Hashable, Sendable {
    public struct Photo: Codable, Equatable, Hashable, Sendable {
        public var width: Int
        public var height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }
    public var id: String
    public var url: String
    public var site_name: String?
    public var title: String?
    public var description: String?
    public var photo: Photo?

    public init(id: String, url: String, site_name: String? = nil, title: String? = nil, description: String? = nil, photo: Photo? = nil) {
        self.id = id; self.url = url; self.site_name = site_name; self.title = title; self.description = description; self.photo = photo
    }

    /// Something to show: a title, a description or a picture. A card in a message without any is left out.
    public var showable: Bool { title != nil || description != nil || photo != nil }

    /// The first web link of a text, as the composer offers its card: a written `https://…` or a bare `pairx.org`.
    /// A bare link becomes `https://` on every system: the data detector itself gives it `http` on older systems
    /// and `https` on newer ones, and the same text must not give different links on different phones.
    public static func firstLink(in text: String) -> String? {
        guard !text.isEmpty, let detector = Self.detector else { return nil }
        var found: String?
        // The composer asks with every key: the search stops at the first web link instead of listing them all.
        detector.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            guard let match, let url = match.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
            let written = Range(match.range, in: text).map { text[$0].lowercased() } ?? ""
            if !written.hasPrefix(scheme + "://"), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                components.scheme = "https"
                if let secure = components.url { found = secure.absoluteString; stop.pointee = true; return }
            }
            found = url.absoluteString; stop.pointee = true
        }
        return found
    }
    /// Made once: building a detector compiles its rules, and matching with one is safe from any thread.
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}

/// `link_preview`: nil when the page gives nothing to show.
public struct LinkPreviewResult: Codable, Equatable, Sendable {
    public var preview: LinkPreview?
}
