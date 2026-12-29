import AVFoundation
import Photos
import UIKit

/// Makes ready again what was sent when the app was closed (Core's PickedRecord): the photo library gives its own photos and
/// videos once more, the rest is read from the clones the record kept.
@MainActor final class PickedFiles: PickedMedia {
    /// `item` as the record keeps it.
    static func picked(_ item: MediaPickItem, options: MediaSendOptions) -> PickedItem {
        let asset = item.assetID.flatMap { found($0) != nil ? $0 : nil }
        var file: URL?
        if asset == nil {
            switch item.source { case .photo(let url): file = url; case .video(_, let url): file = url }
        }
        return PickedItem(source: PickedSource(video: item.isVideo, asset: asset, name: item.name, edit: item.edit, quality: item.chosenQuality, cover: item.cover, options: options).data, original: file)
    }
    static func picked(_ asset: PHAsset) -> PickedItem {
        PickedItem(source: PickedSource(video: asset.mediaType == .video, asset: asset.localIdentifier, name: nil).data, original: nil)
    }
    /// Without a word to the person: only where the app may read the library already.
    private static func found(_ id: String) -> PHAsset? {
        guard [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite)) else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    private func item(_ source: PickedSource, _ original: URL?, into folder: MediaPickFolder) async -> MediaPickItem? {
        var item: MediaPickItem?
        if let original {
            item = source.video ? await MediaPickLoader.video(AVURLAsset(url: original), file: original, name: source.name) : MediaPickLoader.photo(original, name: source.name)
        } else if let asset = source.asset.flatMap(Self.found) { item = await MediaPickLoader.load(asset, into: folder) }
        item?.history = MediaEditHistory(source.edit)
        item?.chosenQuality = source.quality; item?.cover = source.cover
        return item
    }

    func shown(_ key: String, _ data: Data, original: URL?) async -> AlbumItemDraft? {
        guard let source = PickedSource(data), !source.asFiles else { return nil }
        if source.edit == MediaEdit(), original == nil, let asset = source.asset.flatMap(Self.found) { return await MediaPickLoader.placeholder(asset, key: key) }
        // Edited, a photo of the library is not fetched twice only for its picture.
        guard original != nil || source.video else { return nil }
        let folder = MediaPickFolder()
        defer { folder.remove() }
        guard let item = await item(source, original, into: folder) else { return nil }
        return await MediaPrepare.placeholder(item, options: source.options, key: key)
    }

    func make(_ data: Data, original: URL?, big: Bool, turns: MakingTurns, progress: @escaping @Sendable (Double) -> Void) async throws -> AlbumItemDraft {
        guard let source = PickedSource(data) else { throw ChatError.server(code: 0, message: Strings.Attach.someFailed) }
        let folder = MediaPickFolder(), time = BackgroundTime("media-send")
        defer { time.end(); folder.remove() }
        return try await Self.make(video: source.video, turns: turns, load: { await self.item(source, original, into: folder) }) { item in
            try await MediaPrepare.draft(item, options: source.options, big: big, folder: folder, progress: progress)
        }
    }

    /// Fetches the item and makes it ready in its turn. A video may be long in coming from iCloud and holds no other up
    /// meanwhile; a photo comes into memory, so it is fetched in its turn too.
    static func make(video: Bool, turns: MakingTurns, load: @escaping @MainActor () async -> MediaPickItem?,
                     draft: @escaping @MainActor (MediaPickItem) async throws -> AlbumItemDraft) async throws -> AlbumItemDraft {
        func loaded() async throws -> MediaPickItem {
            guard let item = await load() else { throw MediaPickError.unreadable }
            return item
        }
        do {
            return try await PickerCoordinator.untilMade {
                guard video else { return try await turns.take(video: false) { try await draft(try await loaded()) } }
                let item = try await loaded()
                return try await turns.take(video: true) { try await draft(item) }
            }
        } catch MediaPickError.tooLarge { throw ChatError.server(code: 0, message: Strings.Attach.tooLarge) }
    }
}
