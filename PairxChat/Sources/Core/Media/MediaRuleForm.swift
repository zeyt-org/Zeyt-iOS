import Foundation

/// One network on «Автозагрузка»: what the switches show, and what a change of them
/// leaves in the person's choices. Put back to what the server offers, a field follows the server again.
public struct MediaRuleForm: Equatable, Sendable {
    /// The sizes offered, in bytes; a size the server set beside them is offered too.
    public static let sizes: [Int64] = [5, 20, 50, 100].map { $0 << 20 }
    /// What a kind switched on begins with, where the server gives it no size of its own.
    static let usual: Int64 = 20 << 20

    public let offered: MediaRules.Network
    public private(set) var choice: MediaChoices.Network

    public init(offered: MediaRules.Network, choice: MediaChoices.Network) { self.offered = offered; self.choice = choice }

    public var automatic: Bool {
        get { choice.off != true }
        set { choice.off = newValue ? nil : true }
    }
    public var photos: Bool {
        get { choice.photos ?? offered.photos }
        set { choice.photos = newValue == offered.photos ? nil : newValue }
    }
    /// 0 while videos are off.
    public var videoMax: Int64 {
        get { choice.videoMax ?? offered.videoMax }
        set { choice.videoMax = newValue == offered.videoMax ? nil : newValue }
    }
    public var fileMax: Int64 {
        get { choice.fileMax ?? offered.fileMax }
        set { choice.fileMax = newValue == offered.fileMax ? nil : newValue }
    }
    public var videos: Bool {
        get { videoMax > 0 }
        set { if newValue != videos { videoMax = newValue ? (offered.videoMax > 0 ? offered.videoMax : Self.usual) : 0 } }
    }
    public var files: Bool {
        get { fileMax > 0 }
        set { if newValue != files { fileMax = newValue ? (offered.fileMax > 0 ? offered.fileMax : Self.usual) : 0 } }
    }

    public var isChanged: Bool { !choice.isEmpty }
    public mutating func reset() { choice = MediaChoices.Network() }

    /// The sizes to choose from while `current` is one of them.
    public static func sizes(with current: Int64) -> [Int64] { sizes.contains(current) || current <= 0 ? sizes : (sizes + [current]).sorted() }

    /// What comes by itself on this network, in a few words; `size` words a size.
    public func summary(_ size: (Int64) -> String) -> String {
        guard automatic else { return Strings.Autoload.off }
        switch (photos, videos, files) {
        case (false, false, false): return Strings.Autoload.off
        case (true, false, false): return Strings.Autoload.sumPhotos
        case (false, true, false): return Strings.Autoload.sumVideos(size(videoMax))
        case (false, false, true): return Strings.Autoload.sumFiles(size(fileMax))
        case (true, true, false): return Strings.Autoload.sumPhotosVideos(size(videoMax))
        case (true, false, true): return Strings.Autoload.sumPhotosFiles(size(fileMax))
        case (false, true, true): return Strings.Autoload.sumVideosFiles(size(videoMax), size(fileMax))
        case (true, true, true): return Strings.Autoload.sumAll(size(videoMax), size(fileMax))
        }
    }
}

public extension MediaAutoload {
    func form(_ network: MediaNetwork) -> MediaRuleForm { MediaRuleForm(offered: offered[network], choice: choices[network]) }
    func save(_ form: MediaRuleForm, for network: MediaNetwork) { choices[network] = form.choice }
}
