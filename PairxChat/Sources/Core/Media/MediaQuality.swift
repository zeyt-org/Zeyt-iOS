import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How large a video goes: 480p, 720p, 1080p or the original as it is.
public enum VideoQuality: String, CaseIterable, Codable, Sendable {
    case p480, p720, p1080, original

    /// The long edge it is made at; nil keeps the original's.
    public var longEdge: Int? {
        switch self {
        case .p480: return 854
        case .p720: return 1280
        case .p1080: return 1920
        case .original: return nil
        }
    }

    public var title: String {
        switch self {
        case .p480: return "480p"
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .original: return Strings.Attach.qualityOriginal
        }
    }

    /// What the encoder is told to write per second at that size, sound included (VideoEncoder).
    public var bitsPerSecond: Double {
        switch self {
        case .p480: return 1_300_000
        case .p720: return 2_800_000
        case .p1080: return 6_000_000
        case .original: return 0
        }
    }

    /// A video goes at 720p unless the person chooses otherwise.
    public static let usual = VideoQuality.p720
    /// How much heavier than a quality a video may be and still go as it is: encoding anew would win little and cost some of the picture.
    static let slack = 1.25
    /// The sound's part of a quality's rate; the picture has the rest.
    static let soundBits: Double = 128_000

    /// The picture's bitrate when the whole file may take `total` a second.
    static func pictureBits(of total: Double) -> Double { min(20_000_000, max(300_000, total - soundBits)) }

    /// Whether a video of `bytes` and `duration` is noticeably heavier than this quality is.
    public func isExceeded(bytes: Int64, duration: Double) -> Bool {
        guard self != .original, bytes > 0, duration > 0 else { return false }
        return Double(bytes) * 8 / duration > bitsPerSecond * Self.slack
    }

    /// The qualities worth offering for a video whose long edge is `source`: those that make its picture smaller; for one that is
    /// heavy for its size, the first that holds its picture, and 720p, which make only its bitrate smaller; and the original.
    public static func choices(sourceLongEdge source: Int, originalBytes bytes: Int64 = 0, duration: Double = 0) -> [VideoQuality] {
        let holding = allCases.first { quality in quality.longEdge.map { $0 >= source } ?? false }
        return allCases.filter { quality in
            guard let edge = quality.longEdge else { return true }
            return edge < source || (quality == holding || quality == usual) && quality.isExceeded(bytes: bytes, duration: duration)
        }
    }

    /// What a video goes at when nothing was chosen: 720p, or as it is when it is no larger and no heavier than that.
    public static func initial(sourceLongEdge source: Int, originalBytes bytes: Int64, duration: Double) -> VideoQuality {
        choices(sourceLongEdge: source, originalBytes: bytes, duration: duration).contains(usual) ? usual : .original
    }

    /// About how large the video sent is: the original's bytes for its part kept, or the encoder's rate for the length,
    /// never more than the original would be.
    public func estimatedBytes(duration: Double, originalBytes: Int64, originalDuration: Double) -> Int64 {
        let share = originalDuration > 0 ? min(1, duration / originalDuration) : 1
        let kept = Int64((Double(originalBytes) * share).rounded(.up))
        guard self != .original else { return kept }
        let encoded = Int64((bitsPerSecond / 8 * duration).rounded(.up))
        return originalBytes > 0 ? min(encoded, kept) : encoded
    }
}

/// What the review screen sends besides the items: HD photos, and the originals as files.
public struct MediaSendOptions: Equatable, Sendable {
    public var hd = false
    public var asFiles = false
    public init(hd: Bool = false, asFiles: Bool = false) { self.hd = hd; self.asFiles = asFiles }
}

extension MediaLimits {
    /// An HD photo's long edge: where the media storage takes it.
    public static let photoHDLongEdge = 2560
}

extension MediaEditRendering {
    /// A JPEG of `image` no larger than `maxBytes`: the quality steps down until it fits, as a large detailed HD photo
    /// would otherwise pass the chat's limit; nil if even the lowest step does not fit.
    public static func jpeg(_ image: CGImage, maxBytes: Int, qualities: [Double] = [0.86, 0.78, 0.7, 0.6, 0.5]) -> Data? {
        for quality in qualities {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if data.length <= maxBytes { return data as Data }
        }
        return nil
    }
}
