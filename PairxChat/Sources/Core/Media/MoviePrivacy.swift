import AVFoundation
import Foundation

/// Takes out of a video what its camera wrote beside the picture and the sound: the place it was filmed at, the device, the
/// dates. Phones, drones and action cameras keep them in `udta`, `meta` and
/// `uuid` boxes and in tracks of their own, which may hold the whole way travelled.
///
/// The picture and the sound are not touched: those boxes become empty space (`free`, zeros) of the same length, so nothing in
/// the file moves. A movie put together in a way not known here is written anew by the system with its picture and sound only.
enum MoviePrivacy {
    private struct Unknown: Error {}
    private struct Box { let type: String; let start: Int64; let header: Int64; let end: Int64 }
    /// A track that is not sent: its number, and where its samples lie in the file.
    private struct Dropped { let id: UInt32; let samples: [Range<Int64>] }

    private static let largestIndex: Int64 = 64 * 1024 * 1024
    private static let hidden: Set<String> = ["udta", "meta", "uuid"]

    /// A copy of the video without its metadata, in a new temporary file; nil when the file is no movie (then nothing of this
    /// kind is known in it). Throws when it is one, and neither this nor the system can take them out: it is not sent so.
    static func cleaned(_ source: URL, quickTime: Bool) async throws -> URL? {
        guard try isMovie(source) else { return nil }
        if let copy = try? blanked(source) { return copy }
        try Task.checkCancellation()
        let ext = quickTime ? "mov" : "mp4"
        let named = EncryptedMedia.temporary("source").appendingPathExtension(ext), rewritten = EncryptedMedia.temporary("source").appendingPathExtension(ext)
        defer { for file in [named, rewritten] { try? FileManager.default.removeItem(at: file) } }
        do {
            // The system tells the format by the extension.
            try FileManager.default.copyItem(at: source, to: named)
            try await MediaEditRendering.export(AVURLAsset(url: named), edit: MediaEdit(), to: rewritten)
            return try blanked(rewritten)
        } catch {
            try Task.checkCancellation()
            // The system ends an export of an app that is away: that one may succeed later.
            throw ChatError.server(code: 0, message: Strings.Media.attachmentUnreadable, reason: MediaUploads.shared.away ? nil : ChatError.lasting)
        }
    }

    /// Whether the file begins as an MP4 or QuickTime movie does.
    private static func isMovie(_ source: URL) throws -> Bool {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard let head = try input.read(upToCount: 8), head.count == 8 else { return false }
        return ["ftyp", "wide", "mdat", "free", "skip", "moov", "pnot"].contains(String(decoding: head.suffix(4), as: UTF8.self))
    }

    private static func blanked(_ source: URL) throws -> URL {
        let copy = EncryptedMedia.temporary("source")
        do {
            // On the phone's file system a copy shares its bytes with the original until they change: a big video costs no room.
            try FileManager.default.copyItem(at: source, to: copy)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: copy.path)
            #endif
            let file = try FileHandle(forUpdating: copy)
            defer { try? file.close() }
            try blank(file)
            try file.synchronize()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    private static func blank(_ file: FileHandle) throws {
        let size = Int64(try file.seekToEnd())
        var boxes: [Box] = [], position: Int64 = 0
        while position < size {
            try file.seek(toOffset: UInt64(position))
            guard boxes.count < 100_000, let head = try file.read(upToCount: 16) else { throw Unknown() }
            let box = try Self.box([UInt8](head), at: 0, start: position, limit: size)
            boxes.append(box)
            position = box.end
        }
        let indexes = boxes.filter { $0.type == "moov" }, fragments = boxes.filter { $0.type == "moof" }, media = boxes.filter { $0.type == "mdat" }
        guard indexes.count == 1, let index = indexes.first, index.end - index.start <= largestIndex else { throw Unknown() }
        var bytes = try read(file, index)
        var dropped: [Dropped] = []
        try clean(&bytes, from: Int(index.header), to: bytes.count, dropped: &dropped)
        // The samples of a fragmented movie are listed in its fragments.
        guard dropped.isEmpty || fragments.isEmpty else { throw Unknown() }
        for samples in dropped.flatMap(\.samples) {
            guard media.contains(where: { $0.start + $0.header <= samples.lowerBound && samples.upperBound <= $0.end }) else { throw Unknown() }
            try zero(file, samples)
        }
        forgetReferences(&bytes, from: Int(index.header), to: bytes.count, to: Set(dropped.map(\.id)))
        try file.seek(toOffset: UInt64(index.start))
        try file.write(contentsOf: Data(bytes))
        for fragment in fragments {
            guard fragment.end - fragment.start <= largestIndex else { throw Unknown() }
            var bytes = try read(file, fragment), none: [Dropped] = []
            try clean(&bytes, from: Int(fragment.header), to: bytes.count, dropped: &none)
            try file.seek(toOffset: UInt64(fragment.start))
            try file.write(contentsOf: Data(bytes))
        }
        for box in boxes where !["ftyp", "styp", "moov", "moof", "mdat", "mfra", "sidx", "wide"].contains(box.type) {
            try file.seek(toOffset: UInt64(box.start + 4))
            try file.write(contentsOf: Data("free".utf8))
            try zero(file, box.start + box.header..<box.end)
        }
    }

    private static func read(_ file: FileHandle, _ box: Box) throws -> [UInt8] {
        try file.seek(toOffset: UInt64(box.start))
        guard let data = try file.read(upToCount: Int(box.end - box.start)), Int64(data.count) == box.end - box.start else { throw Unknown() }
        return [UInt8](data)
    }

    private static func zero(_ file: FileHandle, _ range: Range<Int64>) throws {
        try file.seek(toOffset: UInt64(range.lowerBound))
        var left = range.upperBound - range.lowerBound
        let empty = Data(count: Int(min(left, 1024 * 1024)))
        while left > 0 {
            try file.write(contentsOf: empty.prefix(Int(min(left, Int64(empty.count)))))
            left -= min(left, Int64(empty.count))
        }
    }

    // MARK: The index

    private static func number(_ bytes: [UInt8], _ at: Int, _ count: Int) throws -> UInt64 {
        guard at >= 0, count <= bytes.count - at else { throw Unknown() }
        return bytes[at..<at + count].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// The box whose first bytes are at `at`; its place is counted from `start`, and it ends no later than `limit`.
    private static func box(_ bytes: [UInt8], at: Int, start: Int64, limit: Int64) throws -> Box {
        var size = Int64(try number(bytes, at, 4)), header: Int64 = 8
        guard at + 8 <= bytes.count else { throw Unknown() }
        let type = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
        if size == 1 {
            let long = try number(bytes, at + 8, 8)
            guard long <= UInt64(Int64.max) else { throw Unknown() }
            size = Int64(long); header = 16
        } else if size == 0 { size = limit - start }
        guard size >= header, size <= limit - start else { throw Unknown() }
        return Box(type: type, start: start, header: header, end: start + size)
    }

    private static func children(_ bytes: [UInt8], from: Int, to: Int) throws -> [Box] {
        var all: [Box] = [], position = from
        while position + 8 <= to {
            // QuickTime may end a list of boxes with four zero bytes.
            if try number(bytes, position, 4) == 0 { break }
            let box = try box(bytes, at: position, start: Int64(position), limit: Int64(to))
            all.append(box)
            position = Int(box.end)
        }
        return all
    }

    private static func empty(_ bytes: inout [UInt8], _ box: Box) {
        bytes.replaceSubrange(Int(box.start) + 4..<Int(box.start) + 8, with: Array("free".utf8))
        for at in Int(box.start + box.header)..<Int(box.end) { bytes[at] = 0 }
    }

    private static func clean(_ bytes: inout [UInt8], from: Int, to: Int, dropped: inout [Dropped]) throws {
        for box in try children(bytes, from: from, to: to) {
            let body = Int(box.start + box.header), end = Int(box.end)
            switch box.type {
            case _ where hidden.contains(box.type): empty(&bytes, box)
            // A compressed index, or one that points to other files.
            case "cmov", "rmra": throw Unknown()
            case "mvhd", "tkhd", "mdhd":
                // The dates of making and of the last change.
                let length = try number(bytes, body, 1) == 1 ? 16 : 8
                guard body + 4 + length <= end else { throw Unknown() }
                for at in body + 4..<body + 4 + length { bytes[at] = 0 }
            case "trak":
                if let track = try droppedTrack(bytes, from: body, to: end) { dropped.append(track); empty(&bytes, box) } else {
                    try clean(&bytes, from: body, to: end, dropped: &dropped)
                }
            case "mdia", "minf", "stbl", "traf", "mvex", "edts": try clean(&bytes, from: body, to: end, dropped: &dropped)
            default: break
            }
        }
    }

    private static func find(_ bytes: [UInt8], _ path: [String], from: Int, to: Int) throws -> (body: Int, end: Int)? {
        var place = (body: from, end: to)
        for type in path {
            guard let box = try children(bytes, from: place.body, to: place.end).first(where: { $0.type == type }) else { return nil }
            place = (Int(box.start + box.header), Int(box.end))
        }
        return place
    }

    /// A track that is neither picture nor sound (places, movements, a drone's subtitles), with its samples; nil for the others.
    private static func droppedTrack(_ bytes: [UInt8], from: Int, to: Int) throws -> Dropped? {
        guard let handler = try find(bytes, ["mdia", "hdlr"], from: from, to: to), handler.body + 12 <= handler.end,
              let head = try find(bytes, ["tkhd"], from: from, to: to) else { throw Unknown() }
        if ["vide", "soun"].contains(String(decoding: bytes[handler.body + 8..<handler.body + 12], as: UTF8.self)) { return nil }
        let id = UInt32(try number(bytes, head.body + (try number(bytes, head.body, 1) == 1 ? 20 : 12), 4))
        guard let table = try find(bytes, ["mdia", "minf", "stbl"], from: from, to: to) else { throw Unknown() }
        let boxes = try children(bytes, from: table.body, to: table.end)
        func list(_ type: String) -> Int? { boxes.first { $0.type == type }.map { Int($0.start + $0.header) } }
        guard let sizes = list("stsz"), let groups = list("stsc"), let offsets = list("stco") ?? list("co64") else { throw Unknown() }
        let wide = list("stco") == nil ? 8 : 4
        let same = Int64(try number(bytes, sizes + 4, 4)), samples = Int(try number(bytes, sizes + 8, 4))
        let chunks = Int(try number(bytes, offsets + 4, 4)), runs = Int(try number(bytes, groups + 4, 4))
        guard chunks <= bytes.count / wide, runs <= bytes.count / 12, same > 0 || samples <= bytes.count / 4 else { throw Unknown() }
        var ranges: [Range<Int64>] = [], sample = 0, run = 0
        for chunk in 0..<chunks {
            while run + 1 < runs, Int(try number(bytes, groups + 8 + (run + 1) * 12, 4)) <= chunk + 1 { run += 1 }
            guard run < runs else { throw Unknown() }
            let count = min(Int(try number(bytes, groups + 8 + run * 12 + 4, 4)), samples - sample)
            var length: Int64 = 0
            if same > 0 { length = Int64(count) * same } else {
                for at in sample..<sample + count { length += Int64(try number(bytes, sizes + 12 + at * 4, 4)) }
            }
            sample += count
            let raw = try number(bytes, offsets + 8 + chunk * wide, wide)
            guard raw < UInt64(Int64.max / 2) else { throw Unknown() }
            if length > 0 { ranges.append(Int64(raw)..<Int64(raw) + length) }
        }
        guard sample == samples else { throw Unknown() }
        return Dropped(id: id, samples: ranges)
    }

    /// The tracks left no longer name those that are gone (`tref`): a number of 0 is an unused entry.
    private static func forgetReferences(_ bytes: inout [UInt8], from: Int, to: Int, to gone: Set<UInt32>) {
        guard !gone.isEmpty, let tracks = try? children(bytes, from: from, to: to).filter({ $0.type == "trak" }) else { return }
        for track in tracks {
            guard let list = try? find(bytes, ["tref"], from: Int(track.start + track.header), to: Int(track.end)),
                  let kinds = try? children(bytes, from: list.body, to: list.end) else { continue }
            for kind in kinds {
                for at in stride(from: Int(kind.start + kind.header), to: Int(kind.end) - 3, by: 4) {
                    if let id = try? number(bytes, at, 4), gone.contains(UInt32(id)) { bytes.replaceSubrange(at..<at + 4, with: [0, 0, 0, 0]) }
                }
            }
        }
    }
}
