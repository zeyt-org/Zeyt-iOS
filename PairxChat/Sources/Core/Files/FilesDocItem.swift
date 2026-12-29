import Foundation

/// Where a Zeyt Docs node is among the extension's items (isomorph/crates/bridge/src/docs.rs `doc_text`): its 16 bytes are the
/// engine's id as two big-endian halves (`Uuid::from_u64_pair`), shown as `d<a>-<b>` in the person's own files and as
/// `s<share>/d<a>-<b>` in a share.
enum FilesDocItem {
    /// The node as Docs and the shortcut write it — a UUID («4f1c…-…») or 32 hex digits — as the engine's two halves.
    static func halves(_ node: String) -> (UInt64, UInt64)? {
        let hex: String
        if let uuid = UUID(uuidString: node) {
            hex = withUnsafeBytes(of: uuid.uuid) { Data($0) }.map { String(format: "%02x", $0) }.joined()
        } else {
            hex = node.lowercased()
        }
        guard hex.count == 32, let a = UInt64(hex.prefix(16), radix: 16), let b = UInt64(hex.suffix(16), radix: 16) else { return nil }
        return (a, b)
    }

    /// The items the node can be: in the person's own files first, then in each of the given shares.
    static func items(node: String, shares: [String]) -> [String] {
        guard let (a, b) = halves(node) else { return [] }
        let own = "d\(a)-\(b)"
        return [own] + shares.map { "s\($0)/\(own)" }
    }
}
