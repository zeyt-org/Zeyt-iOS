import Foundation

/// What the sandbox allows; Android keeps the same values in `SandboxPolicy.kt`.
public enum SandboxPolicy {
    public static let scheme = "pairx-app"

    /// `form-action` and `base-uri` do not fall back to `default-src`, so they are spelled out. Same-origin requests
    /// reach only the bundle through the scheme handler.
    public static let contentSecurityPolicy = "default-src 'none'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; "
        + "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; media-src 'self' data: blob:; "
        + "connect-src 'self'; frame-src 'none'; child-src 'none'; worker-src 'none'; form-action 'none'; base-uri 'none'"

    /// Blocks every load but the app's own scheme. WebKit checks DNS prefetch and preconnect against these rules, not
    /// against CSP, so this list is a required layer, not a spare one.
    static let blockRules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^pairx-app:"},"action":{"type":"ignore-previous-rules"}}]"#
    static let blockRulesIdentifier = "org.pairx.apps.block.v1"

    static let knownErrorCodes: Set<String> = ["unsupported", "forbidden", "consent_required", "rate_limited", "too_large",
                                                "conflict", "offline", "not_found", "internal"]

    static func headers(for file: AppBundle.File) -> [String: String] {
        let text = file.mimeType.hasPrefix("text/") || file.mimeType == "application/json" || file.mimeType == "image/svg+xml"
        return [
            "Content-Type": text ? "\(file.mimeType); charset=utf-8" : file.mimeType,
            "Content-Length": String(file.data.count),
            "Content-Security-Policy": contentSecurityPolicy,
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
            "Referrer-Policy": "no-referrer",
        ]
    }

    /// The same policy as the first `<meta>` of the document, in case the header of a custom scheme is not enforced:
    /// the page can only add restrictions to it.
    static func prepareHTML(_ data: Data) -> Data {
        let meta = Data(#"<meta http-equiv="Content-Security-Policy" content="\#(contentSecurityPolicy)">"#.utf8)
        var at = data.startIndex
        let head = String(decoding: data.prefix(64), as: UTF8.self)
        let trimmed = head.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        if trimmed.lowercased().hasPrefix("<!doctype"), let close = data.firstIndex(of: UInt8(ascii: ">")) {
            at = data.index(after: close)
        }
        var result = Data(data[data.startIndex..<at])
        result.append(meta)
        result.append(data[at...])
        return result
    }

    /// The page side of the bridge with the seed in place.
    static func bridgeScript(seed: [String: Any]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: seed, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return bridgeSource.replacingOccurrences(of: "/*PAIRX_SEED*/{}", with: json)
    }

    static let bridgeSource: String = {
        guard let url = Bundle.module.url(forResource: "pairx-bridge", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("pairx-bridge.js is missing from the PairxApps resources")
        }
        return source
    }()
}
