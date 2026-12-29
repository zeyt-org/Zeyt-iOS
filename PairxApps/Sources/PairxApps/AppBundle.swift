import Foundation

/// The files of one app version, as the sandbox serves them.
public struct AppBundle: Sendable {
    public struct File: Sendable {
        public let data: Data
        public let mimeType: String
    }

    public let files: [String: File]
    public let entry: String

    /// `files` maps paths inside the bundle ("index.html", "js/app.js") to their bytes; paths that leave the bundle are dropped.
    public init(files: [String: Data], entry: String = "index.html") {
        var normalized: [String: File] = [:]
        for (path, data) in files {
            guard let path = Self.normalize(path) else { continue }
            normalized[path] = File(data: data, mimeType: Self.mimeType(for: path))
        }
        self.files = normalized
        self.entry = Self.normalize(entry) ?? "index.html"
    }

    /// A quick artifact: one HTML file.
    public static func singleFile(html: String) -> AppBundle {
        AppBundle(files: ["index.html": Data(html.utf8)])
    }

    public func file(at path: String) -> File? {
        Self.normalize(path).flatMap { files[$0] }
    }

    /// "a/./b.js" → "a/b.js"; nil for "..", empty names, backslashes and control characters.
    static func normalize(_ path: String) -> String? {
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.contains("\\"), decoded.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else { return nil }
        var parts: [Substring] = []
        for part in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return nil }
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    static func mimeType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "js", "mjs": return "text/javascript"
        case "css": return "text/css"
        case "json": return "application/json"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "woff2": return "font/woff2"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wasm": return "application/wasm"
        default: return "application/octet-stream"
        }
    }
}
