import CryptoKit
import Foundation

/// App Store review cannot sign in through the university SSO. These credentials open the built-in demonstration instead: fixtures only, no request to the Pairx API or to the university. The build carries a digest, not the credentials.
enum ReviewAccess {
    private static let digest = ""
    static func sha256(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    /// The login is matched without case or surrounding spaces, the password exactly.
    static func digest(login: String, password: String) -> String {
        sha256("pairx-review\n\(login.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())\n\(password)")
    }
    static func matches(login: String, password: String) -> Bool { digest(login: login, password: password) == digest }
}
/// The Markdown subset the legal documents use: `#`, `##`, `- ` items, `**bold**` and paragraphs.
enum LegalText {
    enum Kind: Equatable { case title, heading, bullet, paragraph }
    struct Span: Equatable { let text: String; let bold: Bool }
    struct Block: Equatable { let kind: Kind; let spans: [Span] }
    static func parse(_ source: String) -> [Block] {
        source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { line in
            if line.hasPrefix("## ") { return Block(kind: .heading, spans: spans(String(line.dropFirst(3)))) }
            if line.hasPrefix("# ") { return Block(kind: .title, spans: spans(String(line.dropFirst(2)))) }
            if line.hasPrefix("- ") { return Block(kind: .bullet, spans: spans(String(line.dropFirst(2)))) }
            return Block(kind: .paragraph, spans: spans(line))
        }
    }
    private static func spans(_ text: String) -> [Span] {
        text.components(separatedBy: "**").enumerated().map { Span(text: $1, bold: $0 % 2 == 1) }.filter { !$0.text.isEmpty }
    }
}
