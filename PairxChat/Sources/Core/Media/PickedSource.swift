import Foundation

/// How a picked photo or video is to be made ready to be sent, as it is remembered over a restart (PickedRecord).
public struct PickedSource: Codable, Equatable, Sendable {
    public var video: Bool
    /// The photo library's own name of it, where it can be asked for again; otherwise the record has a clone of the file.
    public var asset: String?
    public var name: String?
    public var edit: MediaEdit
    public var quality: VideoQuality?
    public var cover: Double?
    public var hd: Bool
    public var asFiles: Bool
    public init(video: Bool, asset: String?, name: String?, edit: MediaEdit = MediaEdit(), quality: VideoQuality? = nil, cover: Double? = nil, options: MediaSendOptions = MediaSendOptions()) {
        self.video = video; self.asset = asset; self.name = name; self.edit = edit; self.quality = quality; self.cover = cover; hd = options.hd; asFiles = options.asFiles
    }
    public var options: MediaSendOptions { MediaSendOptions(hd: hd, asFiles: asFiles) }
    public var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public init?(_ data: Data) { guard let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }; self = value }
}
