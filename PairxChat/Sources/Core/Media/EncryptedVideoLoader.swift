import AVFoundation
import Foundation

/// Gives a player the bytes of a video of the media storage as they come (EncryptedStream). The player asks through a
/// scheme of its own, the documented way to answer its requests (AVAssetResourceLoaderDelegate). Must live as long as the
/// asset.
public final class EncryptedVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public let stream: EncryptedStream
    private let object: EncryptedObject
    private let queue = DispatchQueue(label: "org.pairx.encrypted-video")
    /// Requests being served, by request; touched on `queue` only.
    private var serving: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let lock = NSLock()
    private var broken = false, tell: (@Sendable () -> Void)?

    /// A request of the player came to nothing and it has asked for nothing since. Once a video has begun, the player does
    /// not say so itself: it waits for ever, and asks no more.
    public var failed: Bool { lock.withLock { broken } }
    /// Called when that happens, on any thread.
    public var onFailure: (@Sendable () -> Void)? {
        get { lock.withLock { tell } }
        set { lock.withLock { tell = newValue } }
    }

    public init(_ object: EncryptedObject, stream: EncryptedStream) {
        self.object = object; self.stream = stream
    }
    deinit { serving.values.forEach { $0.cancel() } }

    /// The asset to play.
    public func asset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "zeyt-stream://video/\(object.object).\(object.mime == "video/quicktime" ? "mov" : "mp4")")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loading: AVAssetResourceLoadingRequest) -> Bool {
        let total = object.size
        if let info = loading.contentInformationRequest {
            info.contentType = object.mime == "video/quicktime" ? AVFileType.mov.rawValue : AVFileType.mp4.rawValue
            info.contentLength = total
            info.isByteRangeAccessSupported = true
        }
        guard let data = loading.dataRequest else { loading.finishLoading(); return true }
        let key = ObjectIdentifier(loading), stream = stream
        lock.withLock { broken = false }
        serving[key] = Task { [weak self] in
            do {
                let offset = max(data.currentOffset, data.requestedOffset)
                let end = data.requestsAllDataToEndOfResource ? total : min(total, data.requestedOffset + Int64(data.requestedLength))
                try await stream.deliver(from: offset, to: end) { data.respond(with: $0) }
                if !Task.isCancelled, !loading.isCancelled { loading.finishLoading() }
            } catch {
                if !Task.isCancelled, !loading.isCancelled {
                    loading.finishLoading(with: error)
                    self?.lock.withLock { self?.broken = true }
                    self?.onFailure?()
                }
            }
            self?.queue.async { self?.serving[key] = nil }
        }
        return true
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loading: AVAssetResourceLoadingRequest) {
        serving.removeValue(forKey: ObjectIdentifier(loading))?.cancel()
    }
}

extension AVPlayer {
    /// Shows the picture as soon as there is something to show: by itself the player first gathers what it takes for a
    /// whole play without a stop, seconds of a slow line. It still waits, by its own rule, when it runs dry.
    @MainActor public func playAtOnce(rate: Float = 1) {
        guard let item = currentItem, item.status == .readyToPlay, !item.isPlaybackBufferEmpty else { play(); return }
        playImmediately(atRate: rate)
    }
}
