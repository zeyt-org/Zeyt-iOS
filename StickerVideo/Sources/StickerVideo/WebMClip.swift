import Foundation

/// A video sticker's WebM as pairx-stickers writes it: one VP9 video track, each
/// frame's alpha a second VP9 frame in the block's BlockAdditional (id 1), as Matroska stores VP9 alpha. Only what a
/// sticker needs is read: the first VP9 track, its size, the frames in order with their times. Laced blocks, other
/// codecs and other tracks are not stickers and are refused or passed over.
public struct WebMClip: Sendable {
    public struct Frame: Sendable, Equatable {
        /// Milliseconds from the start.
        public let time: Int
        public let key: Bool
        public let data: Data
        /// The alpha plane's VP9 frame; nil for a frame without alpha (the whole frame shows).
        public let alpha: Data?
    }

    public let width: Int
    public let height: Int
    public let frames: [Frame]
    /// Milliseconds: the container's duration, else the last frame's time plus one frame.
    public let duration: Int

    public enum Failure: Error, Equatable {
        case notWebM
        case truncated
        case noVideo
        case unsupported(String)
    }

    public init(_ data: Data) throws {
        var parser = Parser(bytes: [UInt8](data))
        try parser.run()
        guard let track = parser.tracks.first(where: { $0.video && $0.codec == "V_VP9" }) else {
            throw parser.tracks.contains(where: \.video) ? Failure.unsupported("codec") : Failure.noVideo
        }
        let frames = parser.blocks.filter { $0.track == track.number }.map(\.frame)
        guard !frames.isEmpty, frames[0].key, track.width > 0, track.height > 0 else { throw Failure.noVideo }
        width = track.width
        height = track.height
        self.frames = frames
        if let duration = parser.duration, duration > 0 {
            self.duration = duration
        } else {
            let step = frames.count > 1 ? max(1, (frames[frames.count - 1].time - frames[0].time) / (frames.count - 1)) : 33
            self.duration = frames[frames.count - 1].time + step
        }
    }

    /// How long a frame shows: until the next one, the last until the end.
    public func length(of index: Int) -> Int {
        let next = index + 1 < frames.count ? frames[index + 1].time : duration
        return max(1, next - frames[index].time)
    }
}

private struct Track {
    var number: UInt64 = 0
    var codec = ""
    var video = false
    var width = 0
    var height = 0
}

private struct Block {
    let track: UInt64
    let frame: WebMClip.Frame
}

/// EBML: an element is its id (a variable-length integer with its marker), its size (without it; all ones — unknown)
/// and its data. Masters are walked into; everything else a sticker does not need is skipped by its size.
private struct Parser {
    let bytes: [UInt8]
    var tracks: [Track] = []
    var blocks: [Block] = []
    var duration: Int?
    private var scale: UInt64 = 1_000_000
    private var durationTicks: Double?
    private var clusterTime: Int64 = 0
    private var header = false
    // The BlockGroup being read.
    private var groupBlock: [UInt8]?
    private var groupReferenced = false
    private var groupAlpha: Data?
    private var moreID: UInt64 = 1
    private var moreData: Data?

    init(bytes: [UInt8]) { self.bytes = bytes }

    private enum ID {
        static let ebml: UInt64 = 0x1A45_DFA3
        static let docType: UInt64 = 0x4282
        static let segment: UInt64 = 0x1853_8067
        static let info: UInt64 = 0x1549_A966
        static let timecodeScale: UInt64 = 0x2A_D7B1
        static let duration: UInt64 = 0x4489
        static let tracks: UInt64 = 0x1654_AE6B
        static let trackEntry: UInt64 = 0xAE
        static let trackNumber: UInt64 = 0xD7
        static let trackType: UInt64 = 0x83
        static let codecID: UInt64 = 0x86
        static let video: UInt64 = 0xE0
        static let pixelWidth: UInt64 = 0xB0
        static let pixelHeight: UInt64 = 0xBA
        static let cluster: UInt64 = 0x1F43_B675
        static let timecode: UInt64 = 0xE7
        static let simpleBlock: UInt64 = 0xA3
        static let blockGroup: UInt64 = 0xA0
        static let block: UInt64 = 0xA1
        static let referenceBlock: UInt64 = 0xFB
        static let blockAdditions: UInt64 = 0x75A1
        static let blockMore: UInt64 = 0xA6
        static let blockAddID: UInt64 = 0xEE
        static let blockAdditional: UInt64 = 0xA5
        static let cues: UInt64 = 0x1C53_BB6B
    }

    mutating func run() throws {
        guard bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) else { throw WebMClip.Failure.notWebM }
        var at = 0
        try walk(&at, end: bytes.count, parent: 0)
        guard header else { throw WebMClip.Failure.notWebM }
        if let ticks = durationTicks { duration = Int((ticks * Double(scale) / 1_000_000).rounded()) }
    }

    /// A variable-length integer at `at`: with its marker (an id) or without (a size). Nil past the end.
    private func vint(_ at: inout Int, marker: Bool) -> (value: UInt64, unknown: Bool)? {
        guard at < bytes.count, bytes[at] != 0 else { return nil }
        let first = bytes[at]
        let length = first.leadingZeroBitCount + 1
        guard at + length <= bytes.count else { return nil }
        var value = UInt64(marker ? first : first & (0xFF >> length))
        for k in 1..<length { value = value << 8 | UInt64(bytes[at + k]) }
        at += length
        let unknown = !marker && value == (UInt64(1) << (7 * UInt64(length))) - 1
        return (value, unknown)
    }

    private func unsigned(_ from: Int, _ to: Int) -> UInt64 {
        bytes[from..<to].reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static let masters: Set<UInt64> = [ID.segment, ID.info, ID.tracks, ID.trackEntry, ID.video, ID.cluster, ID.blockGroup, ID.blockAdditions, ID.blockMore]
    /// Ids that close a cluster of unknown size: the next cluster, or what follows the clusters.
    private static let topLevel: Set<UInt64> = [ID.cluster, ID.cues, ID.info, ID.tracks]

    private mutating func walk(_ at: inout Int, end: Int, parent: UInt64) throws {
        while at < end {
            let start = at
            guard let (id, _) = vint(&at, marker: true), let (size, unknown) = vint(&at, marker: false) else {
                // Padding at the very end of a file is no element.
                if bytes[start..<end].allSatisfy({ $0 == 0 }) { at = end; return }
                throw WebMClip.Failure.truncated
            }
            if parent == ID.cluster && Self.topLevel.contains(id) { at = start; return }
            let dataEnd: Int
            if unknown {
                guard Self.masters.contains(id) else { throw WebMClip.Failure.unsupported("unknown size") }
                dataEnd = end
            } else {
                guard size <= UInt64(end - at) else { throw WebMClip.Failure.truncated }
                dataEnd = at + Int(size)
            }
            if !header && id != ID.ebml { throw WebMClip.Failure.notWebM }
            switch id {
            case ID.ebml:
                header = true
                var inner = at
                while inner < dataEnd {
                    guard let (child, _) = vint(&inner, marker: true), let (length, _) = vint(&inner, marker: false), length <= UInt64(dataEnd - inner) else { throw WebMClip.Failure.truncated }
                    if child == ID.docType, String(decoding: bytes[inner..<inner + Int(length)], as: UTF8.self) != "webm" && String(decoding: bytes[inner..<inner + Int(length)], as: UTF8.self) != "matroska" {
                        throw WebMClip.Failure.notWebM
                    }
                    inner += Int(length)
                }
                at = dataEnd
            case ID.trackEntry:
                tracks.append(Track())
                try walk(&at, end: dataEnd, parent: id)
            case ID.cluster:
                clusterTime = 0
                try walk(&at, end: dataEnd, parent: id)
            case ID.blockGroup:
                groupBlock = nil; groupReferenced = false; groupAlpha = nil
                try walk(&at, end: dataEnd, parent: id)
                if let block = groupBlock { try add(block, key: !groupReferenced, alpha: groupAlpha) }
            case ID.blockMore:
                moreID = 1; moreData = nil
                try walk(&at, end: dataEnd, parent: id)
                if moreID == 1, let data = moreData { groupAlpha = data }
            case _ where Self.masters.contains(id):
                try walk(&at, end: dataEnd, parent: id)
            default:
                try leaf(id, at, dataEnd, parent: parent)
                at = dataEnd
            }
        }
    }

    private mutating func leaf(_ id: UInt64, _ from: Int, _ to: Int, parent: UInt64) throws {
        switch (parent, id) {
        case (ID.info, ID.timecodeScale):
            let value = unsigned(from, to)
            if value > 0 { scale = value }
        case (ID.info, ID.duration):
            switch to - from {
            case 4: durationTicks = Double(Float(bitPattern: UInt32(unsigned(from, to))))
            case 8: durationTicks = Double(bitPattern: unsigned(from, to))
            default: break
            }
        case (ID.trackEntry, ID.trackNumber): tracks[tracks.count - 1].number = unsigned(from, to)
        case (ID.trackEntry, ID.trackType): tracks[tracks.count - 1].video = unsigned(from, to) == 1
        case (ID.trackEntry, ID.codecID): tracks[tracks.count - 1].codec = String(decoding: bytes[from..<to], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
        case (ID.video, ID.pixelWidth): if !tracks.isEmpty { tracks[tracks.count - 1].width = Int(clamping: unsigned(from, to)) }
        case (ID.video, ID.pixelHeight): if !tracks.isEmpty { tracks[tracks.count - 1].height = Int(clamping: unsigned(from, to)) }
        case (ID.cluster, ID.timecode): clusterTime = Int64(clamping: unsigned(from, to))
        case (ID.cluster, ID.simpleBlock): try add(Array(bytes[from..<to]), key: bytes[from..<to].count > 3 && simpleKey(from, to), alpha: nil)
        case (ID.blockGroup, ID.block): groupBlock = Array(bytes[from..<to])
        case (ID.blockGroup, ID.referenceBlock): groupReferenced = true
        case (ID.blockMore, ID.blockAddID): moreID = unsigned(from, to)
        case (ID.blockMore, ID.blockAdditional): moreData = Data(bytes[from..<to])
        default: break
        }
    }

    /// A SimpleBlock's keyframe flag: the byte after its track number and 16-bit time.
    private func simpleKey(_ from: Int, _ to: Int) -> Bool {
        var at = from
        guard vint(&at, marker: false) != nil, at + 2 < to else { return false }
        return bytes[at + 2] & 0x80 != 0
    }

    private mutating func add(_ block: [UInt8], key: Bool, alpha: Data?) throws {
        var at = 0
        let inside = Parser(bytes: block)
        guard let (track, _) = inside.vint(&at, marker: false), at + 3 <= block.count else { throw WebMClip.Failure.truncated }
        let relative = Int16(bitPattern: UInt16(block[at]) << 8 | UInt16(block[at + 1]))
        let flags = block[at + 2]
        guard flags & 0x06 == 0 else { throw WebMClip.Failure.unsupported("lacing") }
        let ticks = clusterTime + Int64(relative)
        let time = Int((Double(ticks) * Double(scale) / 1_000_000).rounded())
        blocks.append(Block(track: track, frame: .init(time: time, key: key, data: Data(block[(at + 3)...]), alpha: alpha)))
    }
}
