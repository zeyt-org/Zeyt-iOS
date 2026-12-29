import CryptoKit
import Foundation
import ZeytCrypto

// What replacing the account key asks of the server: the account's groups, what became of the requests an earlier device left, and the archive its earlier
// groups are read with.

/// A group the account is in, as the server lists it.
public struct SealedOwnedGroup: Sendable, Equatable {
    public var group: Data
    public var purpose: String
    /// The chat whose generation it is or was.
    public var conversation: String?
    /// It is the chat's generation now.
    public var newest: Bool
    public init(group: Data, purpose: String, conversation: String?, newest: Bool) {
        self.group = group; self.purpose = purpose; self.conversation = conversation; self.newest = newest
    }
}

/// A request an earlier device left without an answer: a commit, by the epoch it was made in and the SHA-256 of its
/// message, or a new group, without one.
public struct SealedUnanswered: Sendable, Equatable {
    public var group: Data
    public var epoch: UInt64
    public var commit: Data?
    public init(group: Data, epoch: UInt64, commit: Data?) { self.group = group; self.epoch = epoch; self.commit = commit }
}

public enum SealedAnswer: String, Sendable {
    case accepted
    /// It will never be accepted.
    case refused
    /// The group is not there, or not this account's.
    case gone
    /// It may still come: nothing is decided yet. So is any answer this app does not know.
    case unknown
}

/// A record of the archive (libzeyt, `zeyt_keys::archive`): sealed to a newer account key, opened by its devices only.
public struct KeyRecord: Sendable, Equatable {
    /// 1: a past group, `name` is its id. 2: the copy key of an earlier account key, `name` is that key's version.
    public var kind: UInt32
    public var name: Data
    public var sealed: Data
    public init(kind: UInt32, name: Data, sealed: Data) { self.kind = kind; self.name = name; self.sealed = sealed }

    static func group(_ id: Data, _ sealed: Data) -> KeyRecord { KeyRecord(kind: 1, name: id, sealed: sealed) }
    static func copyKey(_ version: UInt32, _ sealed: Data) -> KeyRecord {
        KeyRecord(kind: 2, name: withUnsafeBytes(of: version.bigEndian) { Data($0) }, sealed: sealed)
    }
    var digest: Data { Data(SHA256.hash(data: sealed)) }
}

public struct KeyRecordPart: Sendable, Equatable {
    /// The record's number on the server; 0 on the way there.
    public var record: Int64 = 0
    public var kind: UInt32
    public var name: Data
    public var digest: Data
    /// Of the whole record.
    public var size: Int
    public var start: Int
    public var bytes: Data
}

public struct KeyArchivePage: Sendable {
    public struct Place: Sendable, Equatable {
        public var record: Int64
        public var start: Int
        public init(record: Int64, start: Int) { self.record = record; self.start = start }
    }
    public var parts: [KeyRecordPart]
    /// Where the rest begins; nil: there is nothing more.
    public var next: Place?
    public init(parts: [KeyRecordPart], next: Place?) { self.parts = parts; self.next = next }
}

/// Records on their way to the server: several in a request and a large one in parts.
struct KeyRecordUpload {
    /// What one request carries: with what goes around the parts it is to fit into 32 KB,
    /// as JSON too.
    static let bytesAtOnce = 20_000
    private static let partsAtOnce = 50
    /// What goes around a part, as JSON: its name and digest, the numbers and the words.
    private static let around = 300
    /// A part that does not end its record has at least this many bytes: the server takes no smaller ones.
    private static let partLeast = 4096
    /// How many times a record may have to begin anew: the server drops one whose parts do not add up to its digest.
    private static let tries = 3

    private var left: [(record: KeyRecord, digest: Data, start: Int, tries: Int)]
    private var sent = 0

    init(_ records: [KeyRecord]) { left = records.map { ($0, $0.digest, 0, Self.tries) } }

    /// The next request's parts, each of another record; none once all the records are kept.
    mutating func next() -> [KeyRecordPart] {
        var parts: [KeyRecordPart] = [], room = Self.bytesAtOnce
        for item in left.prefix(Self.partsAtOnce) {
            let rest = item.record.sealed.count - item.start, length = min(rest, room - Self.around)
            guard length > 0, length == rest || length >= Self.partLeast else { break }
            room -= length + Self.around
            let from = item.record.sealed.startIndex + item.start
            parts.append(KeyRecordPart(kind: item.record.kind, name: item.record.name, digest: item.digest, size: item.record.sealed.count, start: item.start,
                                       bytes: item.record.sealed.subdata(in: from..<from + length)))
        }
        sent = parts.count
        return parts
    }

    /// How much of each of those records the server has now.
    mutating func received(_ received: [Int]) throws {
        guard received.count == sent else { throw SealedFailure.unavailable }
        for (index, here) in received.enumerated() {
            let item = left[index]
            guard (0...item.record.sealed.count).contains(here) else { throw SealedFailure.unavailable }
            if here <= item.start {
                // It lost some of the record, or goes on from where it says. Either way not for ever.
                left[index].tries -= 1
                guard left[index].tries > 0 else { throw SealedFailure.unavailable }
            }
            left[index].start = here
        }
        left.removeAll { $0.start == $0.record.sealed.count }
        sent = 0
    }
}

/// Records on their way back, put together from their parts.
struct KeyRecordDownload {
    private(set) var records: [(number: Int64, record: KeyRecord)] = []
    private var digest = Data()
    private var size = 0

    /// What is there is whole or of no use: a part out of its place, or a record that is not its digest's, ends it all.
    mutating func take(_ part: KeyRecordPart) throws {
        if part.start == 0 {
            guard isWhole, part.record > records.last?.number ?? 0 else { throw SealedFailure.unavailable }
            records.append((part.record, KeyRecord(kind: part.kind, name: part.name, sealed: Data())))
            digest = part.digest; size = part.size
        }
        guard let last = records.last, last.number == part.record, last.record.sealed.count == part.start, !part.bytes.isEmpty,
              part.start + part.bytes.count <= size else { throw SealedFailure.unavailable }
        records[records.count - 1].record.sealed += part.bytes
        guard part.start + part.bytes.count < size || records[records.count - 1].record.digest == digest else { throw SealedFailure.unavailable }
    }

    var isWhole: Bool { records.last.map { $0.record.sealed.count == size } ?? true }
}
