import Foundation

/// Where an MP4 or QuickTime file keeps its index (`moov`), without which no frame can be shown. The camera of an iPhone
/// writes it after the picture data (`mdat`): a player then has to fetch the end of the file before the first frame.
///
/// A video is sent with its index in front (`faststart`): the same bytes in
/// another order, nothing encoded anew. One sent with its index at the end is found out from its first bytes
/// (`indexOffset`), so that the end is fetched at once and not after the player has read into the picture data.
enum MovieFile {
    private struct Box { var type: String; var start: Int64; var header: Int64; var size: Int64; var end: Int64 { start + size } }

    /// A box's type and size at `start` from its first bytes (`bytes`, up to 16 of them); a size of 0 runs to `limit`.
    private static func box(_ bytes: Data, at start: Int64, limit: Int64) -> Box? {
        guard bytes.count >= 8 else { return nil }
        let bytes = [UInt8](bytes.prefix(16))
        guard bytes[4..<8].allSatisfy({ (0x20...0x7e).contains($0) || $0 == 0xa9 }) else { return nil }
        let type = String(decoding: bytes[4..<8], as: UTF8.self)
        var size = bytes[0..<4].reduce(Int64(0)) { $0 << 8 | Int64($1) }, header: Int64 = 8
        if size == 1 {
            guard bytes.count == 16, bytes[8] < 0x80 else { return nil }
            size = bytes[8..<16].reduce(Int64(0)) { $0 << 8 | Int64($1) }; header = 16
        } else if size == 0 { size = limit - start }
        guard size >= header, size <= limit - start else { return nil }
        return Box(type: type, start: start, header: header, size: size)
    }

    /// Where the bytes after the picture data begin, when `head` (the file's first bytes) shows that the data come before
    /// the index; nil when the index is in front, or these are no movie's bytes.
    static func indexOffset(head: Data, size: Int64) -> Int64? {
        var position: Int64 = 0, first = true
        while position < Int64(head.count) {
            guard let box = box(head.dropFirst(Int(position)).prefix(16), at: position, limit: size) else { return nil }
            if first, !["ftyp", "wide", "mdat", "free", "skip", "moov"].contains(box.type) { return nil }
            first = false
            if box.type == "moov" { return nil }
            if box.type == "mdat" { return box.end < size ? box.end : nil }
            position = box.end
        }
        return nil
    }

    /// The largest index read into memory: an hour of video takes a few megabytes.
    private static let largestIndex: Int64 = 64 * 1024 * 1024

    /// A copy of the movie with its index before the picture data, in a new temporary file; nil when it is so already, or
    /// when the file is not one this can put in order for certain — it then goes as it is.
    static func indexedFirst(_ source: URL) -> URL? {
        guard let input = try? FileHandle(forReadingFrom: source), let length = try? input.seekToEnd() else { return nil }
        defer { try? input.close() }
        let size = Int64(length)
        var boxes: [Box] = [], position: Int64 = 0
        while position < size {
            guard (try? input.seek(toOffset: UInt64(position))) != nil, let bytes = try? input.read(upToCount: 16),
                  let box = box(bytes, at: position, limit: size), boxes.count < 1024 else { return nil }
            boxes.append(box)
            position = box.end
        }
        let indexes = boxes.filter { $0.type == "moov" }
        // A fragmented movie (`moof`) keeps offsets in its fragments, too.
        guard indexes.count == 1, let index = indexes.first, let data = boxes.first(where: { $0.type == "mdat" }), data.start < index.start,
              !boxes.contains(where: { ["moof", "mfra", "sidx", "meta"].contains($0.type) }), index.size <= largestIndex else { return nil }
        let place = boxes.first.flatMap { $0.type == "ftyp" ? $0.end : nil } ?? 0
        guard (try? input.seek(toOffset: UInt64(index.start))) != nil, let bytes = try? input.read(upToCount: Int(index.size)), Int64(bytes.count) == index.size else { return nil }
        var moved = [UInt8](bytes)
        // What lay between the index's new and old places moves back by its length.
        guard shift(&moved, from: Int(index.header), to: moved.count, moving: place..<index.start, by: index.size) else { return nil }
        let destination = EncryptedMedia.temporary("source")
        do {
            #if os(iOS)
            let attributes: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            #else
            let attributes: [FileAttributeKey: Any]? = nil
            #endif
            guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: attributes) else { return nil }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            try copy(input, 0..<place, to: output)
            try output.write(contentsOf: Data(moved))
            try copy(input, place..<index.start, to: output)
            try copy(input, index.end..<size, to: output)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
    }

    private static func copy(_ input: FileHandle, _ range: Range<Int64>, to output: FileHandle) throws {
        try input.seek(toOffset: UInt64(range.lowerBound))
        var left = range.upperBound - range.lowerBound
        while left > 0 {
            let done = try autoreleasepool { () -> Int in
                guard let piece = try input.read(upToCount: Int(min(left, 1024 * 1024))), !piece.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                try output.write(contentsOf: piece)
                return piece.count
            }
            left -= Int64(done)
        }
    }

    /// Moves the chunk offsets (`stco`, `co64`) of the boxes in `from..<to` of the index that point into `moving`. False when
    /// something in there is not known for certain: a compressed index, media kept in another file, an offset out of place.
    private static func shift(_ bytes: inout [UInt8], from: Int, to: Int, moving: Range<Int64>, by distance: Int64) -> Bool {
        func number(_ at: Int, _ count: Int) -> UInt64 { bytes[at..<at + count].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        var position = from
        // QuickTime may end a list of boxes with four zero bytes.
        while position + 8 <= to {
            var size = Int(number(position, 4)), header = 8
            if size == 1 {
                guard position + 16 <= to, number(position + 8, 8) <= UInt64(Int.max) else { return false }
                size = Int(number(position + 8, 8)); header = 16
            } else if size == 0 { return to - position <= 8 }
            guard size >= header, size <= to - position else { return false }
            let body = position + header, end = position + size
            switch String(decoding: bytes[position + 4..<position + 8], as: UTF8.self) {
            case "trak", "mdia", "minf", "stbl", "dinf":
                guard shift(&bytes, from: body, to: end, moving: moving, by: distance) else { return false }
            case "cmov", "mvex", "saio":
                return false
            case "dref":
                guard body + 8 <= end else { return false }
                var entry = body + 8
                for _ in 0..<number(body + 4, 4) {
                    guard entry + 12 <= end, number(entry + 8, 4) & 1 == 1 else { return false }
                    let length = Int(number(entry, 4))
                    guard length >= 12 else { return false }
                    entry += length
                }
            case let type where type == "stco" || type == "co64":
                let width = type == "stco" ? 4 : 8
                guard body + 8 <= end else { return false }
                let count = Int(number(body + 4, 4))
                guard count <= (end - body - 8) / width else { return false }
                for entry in 0..<count {
                    let at = body + 8 + entry * width
                    let raw = number(at, width)
                    guard raw <= UInt64(Int64.max / 2) else { return false }
                    var offset = Int64(raw)
                    guard offset >= moving.lowerBound else { return false }
                    if moving.contains(offset) { offset += distance }
                    guard width == 8 || offset <= Int64(UInt32.max) else { return false }
                    for byte in 0..<width { bytes[at + byte] = UInt8(truncatingIfNeeded: offset >> Int64(8 * (width - 1 - byte))) }
                }
            default: break
            }
            position = end
        }
        return true
    }
}
