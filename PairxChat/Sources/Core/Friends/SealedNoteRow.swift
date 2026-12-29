import Foundation

/// One record of `notes` in `GET /account/contacts`: a personal name
/// and note one of my devices sealed with the account's own group — the server keeps the bytes and cannot read them.
/// A plain one (`legacy`, which no released build ever stored) is never taken: words the server gives in the open are
/// words the server could have written, and it would put a name of its choosing over a person.
public struct SealedNoteRow: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public var block: String
        public var entryID: String
        public var groupID: String
        public init(block: String, entryID: String, groupID: String) { self.block = block; self.entryID = entryID; self.groupID = groupID }
    }
    /// The person it is about (their account).
    public let id: String
    public var sealed: Block?
    /// When the server kept it, Unix seconds.
    public var updatedAt: Double
    public init(id: String, sealed: Block? = nil, updatedAt: Double = 0) {
        self.id = id; self.sealed = sealed; self.updatedAt = updatedAt
    }

    /// The sealed `notes` of the document; rows of another shape, plain ones among them, are left out.
    public static func rows(_ raw: Any?) -> [SealedNoteRow] {
        (raw as? [[String: Any]] ?? []).compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 64 else { return nil }
            let at = (row["updated_at"] as? NSNumber)?.doubleValue ?? 0
            guard let sealed = row["sealed"] as? [String: Any], let block = sealed["block"] as? String, let entry = sealed["entry_id"] as? String,
                  let group = sealed["group_id"] as? String else { return nil }
            return SealedNoteRow(id: id, sealed: Block(block: block, entryID: entry, groupID: group), updatedAt: at)
        }
    }
}
