import CoreGraphics
import Foundation
import ImageIO

/// A person's photo decoded no larger than the circle it is drawn in (AvatarThumbnails).
enum AvatarThumbnail {
    /// The sides a photo is decoded at, in pixels: circles of nearly one size share a picture.
    static let steps = [132, 192, 384]
    static func step(_ pixels: Int) -> Int { steps.first { $0 >= pixels } ?? pixels }

    /// The longest side to decode a photo at so that its short one fills `side`: the circle is filled, not fitted. Never
    /// larger than the photo.
    static func longSide(width: Int, height: Int, side: Int) -> Int {
        let short = min(width, height), long = max(width, height)
        guard short > side else { return long }
        return Int((Double(side) * Double(long) / Double(short)).rounded(.up))
    }

    /// The file inside a data URL, at most 512 KB.
    static func bytes(of address: String) -> Data? {
        guard let encoded = address.split(separator: ",", maxSplits: 1).last, let bytes = Data(base64Encoded: String(encoded)),
              bytes.count <= 512 * 1024 else { return nil }
        return bytes
    }

    static func image(_ data: Data, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide(width: width, height: height, side: side),
        ] as [CFString: Any] as CFDictionary)
    }
}
