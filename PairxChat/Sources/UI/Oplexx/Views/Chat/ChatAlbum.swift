import UIKit

/// One photo or video of an album (`send_album`), as its bubble draws it. `id` is the item's
/// own message: the viewer, a reply to it and the read mark go by it.
struct AlbumTile: Hashable {
    let id: Int
    let url: String?
    let thumbURL: String?
    let width: Int?
    let height: Int?
    let video: Bool
    let duration: Float?
}

/// The messages of an album are drawn as one bubble: the first carries the caption, the reply and the
/// reactions, and holds every item as a tile. A run is folded only where its items stand together.
enum AlbumFold {
    static func fold(_ messages: [MessageData]) -> [MessageData] {
        var result: [MessageData] = []
        var index = 0
        while index < messages.count {
            let first = messages[index]
            guard let album = first.albumId else { result.append(first); index += 1; continue }
            var end = index + 1
            while end < messages.count, messages[end].albumId == album, end - index < 10 { end += 1 }
            let items = messages[index..<end]
            guard items.count > 1 else { result.append(first); index = end; continue }
            var host = first
            host.album = items.map(tile)
            // Made of several messages: measured anew each time.
            host.revision = nil
            // Read once its last item is.
            host.isRead = items.last?.isRead ?? host.isRead
            result.append(host)
            index = end
        }
        return result
    }

    static func tile(_ message: MessageData) -> AlbumTile {
        AlbumTile(id: message.id, url: message.attachmentUrl, thumbURL: message.attachmentThumbUrl, width: message.attachmentWidth, height: message.attachmentHeight,
                  video: message.attachmentType == .video, duration: message.duration)
    }
}

/// Where the tiles of an album stand in its bubble. Pairx's own rule: every way to cut the items into rows of one to
/// four (in their order), and for three or four items one tall picture beside a column of the rest, is scored by how
/// close its height comes to the bubble's width and how small its tiles get; the best one wins. Tiles keep their
/// pictures' proportions where they can and are cropped to fit the maximum height.
enum AlbumLayout {
    struct Result: Equatable {
        var frames: [CGRect]
        var size: CGSize
    }

    static let spacing: CGFloat = 2

    static func layout(_ sizes: [CGSize], width: CGFloat, maxHeight: CGFloat) -> Result {
        guard !sizes.isEmpty, width > 0 else { return Result(frames: [], size: .zero) }
        // Proportions within 1:2 and 2:1, so that no tile becomes a sliver.
        let ratios = sizes.map { size -> CGFloat in
            guard size.width > 0, size.height > 0 else { return 1 }
            return min(max(size.width / size.height, 0.5), 2)
        }
        if ratios.count == 1 {
            let height = min(width / ratios[0], maxHeight)
            return Result(frames: [CGRect(x: 0, y: 0, width: width, height: height)], size: CGSize(width: width, height: height))
        }
        // Each way is scored as it would stand at full height, and the winner is laid out again within the maximum.
        var best: (score: CGFloat, layout: (CGFloat) -> Result?)?
        func consider(_ layout: @escaping (CGFloat) -> Result?) {
            guard let candidate = layout(.infinity) else { return }
            let score = Self.score(candidate, width: width, maxHeight: maxHeight)
            if best == nil || score < best!.score { best = (score, layout) }
        }
        for rows in partitions(ratios.count, maxRow: ratios.count > 4 ? 4 : 3) { consider { rowsLayout(ratios, rows: rows, width: width, maxHeight: $0) } }
        if ratios.count == 3 || ratios.count == 4 { consider { columnLayout(ratios, width: width, maxHeight: $0) } }
        return best?.layout(maxHeight) ?? Result(frames: [], size: .zero)
    }

    /// Lower is better: the height near the width, no tile under a fifth of the width, earlier rows no fuller than later.
    private static func score(_ result: Result, width: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let target = min(width, maxHeight)
        var score = pow((result.size.height - target) / width, 2)
        if result.size.height > maxHeight { score += (result.size.height - maxHeight) / width }
        for frame in result.frames where min(frame.width, frame.height) < width * 0.2 { score += 0.5 }
        let rows = Dictionary(grouping: result.frames, by: { $0.minY.rounded() }).sorted { $0.key < $1.key }.map(\.value.count)
        for (upper, lower) in zip(rows, rows.dropFirst()) where upper > lower { score += 0.08 }
        return score
    }

    /// Every way to write `count` as a sum of rows of 1…`maxRow`, in order.
    static func partitions(_ count: Int, maxRow: Int) -> [[Int]] {
        guard count > 0 else { return [[]] }
        return (1...min(maxRow, count)).flatMap { first in partitions(count - first, maxRow: maxRow).map { [first] + $0 } }
    }

    /// Heights that fit `maxHeight` with their gaps: too tall, each gives up the same share and the pictures are
    /// cropped, not shrunk; the last takes what rounding left, so the whole is exactly as tall as allowed.
    private static func fitted(_ heights: [CGFloat], maxHeight: CGFloat) -> [CGFloat] {
        let gaps = spacing * CGFloat(heights.count - 1), natural = heights.reduce(0, +)
        guard natural + gaps > maxHeight, natural > 0 else { return heights.map { $0.rounded() } }
        let scale = (maxHeight - gaps) / natural
        var result = heights.dropLast().map { ($0 * scale).rounded() }
        result.append((maxHeight - gaps - result.reduce(0, +)).rounded())
        return result
    }

    /// Rows across the whole width, each as tall as its pictures allow side by side.
    private static func rowsLayout(_ ratios: [CGFloat], rows: [Int], width: CGFloat, maxHeight: CGFloat) -> Result {
        var natural: [CGFloat] = [], start = 0
        for count in rows {
            let row = ratios[start..<start + count]
            natural.append((width - spacing * CGFloat(count - 1)) / row.reduce(0, +))
            start += count
        }
        let heights = fitted(natural, maxHeight: maxHeight)
        var frames: [CGRect] = [], y: CGFloat = 0
        start = 0
        for (index, count) in rows.enumerated() {
            let row = ratios[start..<start + count]
            let height = heights[index]
            // Widths keep the proportions of the row at its full height.
            let unit = natural[index]
            var x: CGFloat = 0
            for (offset, ratio) in row.enumerated() {
                // The last tile takes what rounding left, so the row ends at the edge.
                let tileWidth = offset == count - 1 ? width - x : (unit * ratio).rounded()
                frames.append(CGRect(x: x, y: y, width: tileWidth, height: height))
                x += tileWidth + spacing
            }
            y += height + spacing
            start += count
        }
        return Result(frames: frames, size: CGSize(width: width, height: y - spacing))
    }

    /// The first picture tall on the left, the rest one above another on the right, both columns of one height.
    private static func columnLayout(_ ratios: [CGFloat], width: CGFloat, maxHeight: CGFloat) -> Result? {
        let rest = Array(ratios.dropFirst())
        let inverse = rest.reduce(0) { $0 + 1 / $1 }
        let gaps = spacing * CGFloat(rest.count - 1)
        // height = right width × Σ(1/r) + gaps, left width = height × r₀, left + spacing + right = width.
        let natural = ((width - spacing) * inverse + gaps) / (1 + ratios[0] * inverse)
        let left = (natural * ratios[0]).rounded(), right = width - spacing - left
        guard left >= width * 0.4, right >= width * 0.25 else { return nil }
        let heights = fitted(rest.map { right / $0 }, maxHeight: min(natural.rounded(), maxHeight))
        let height = heights.reduce(0, +) + gaps
        var frames = [CGRect(x: 0, y: 0, width: left, height: height)]
        var y: CGFloat = 0
        for tileHeight in heights {
            frames.append(CGRect(x: left + spacing, y: y, width: right, height: tileHeight))
            y += tileHeight + spacing
        }
        return Result(frames: frames, size: CGSize(width: width, height: height))
    }
}

/// The tiles of an album in its bubble: each picture in its place, a video with a play mark and its length.
final class AlbumMosaicView: UIView {
    private var tiles: [UIImageView] = []
    private var plays: [UIImageView] = []
    private var durations: [UILabel] = []
    private(set) var items: [AlbumTile] = []
    private var tasks: [Task<Void, Never>] = []
    /// The beginnings of the videos on screen, fetched ahead.
    private var warming: [Task<Void, Never>] = []
    private var hiddenID: Int?
    /// Under the tile that is out in the viewer: the chat's own background, as where a single photo has left. The
    /// bubble's colour showed there as a bright patch in my album in the dark theme.
    private let hole = UIView()
    var onTap: ((AlbumTile) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        hole.backgroundColor = .appBackground
        hole.isHidden = true
        addSubview(hole)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ items: [AlbumTile]) {
        reset()
        self.items = items
        while tiles.count < items.count {
            let tile = UIImageView()
            tile.contentMode = .scaleAspectFill
            tile.clipsToBounds = true
            tile.backgroundColor = UIColor.black.withAlphaComponent(0.08)
            tile.isUserInteractionEnabled = true
            tile.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            let play = UIImageView(image: UIImage(systemName: "play.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30)))
            play.tintColor = UIColor.white.withAlphaComponent(0.9)
            play.contentMode = .scaleAspectFit
            let duration = UILabel()
            duration.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            duration.textColor = .white
            duration.textAlignment = .center
            duration.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            duration.clipsToBounds = true
            tile.addSubview(play); tile.addSubview(duration)
            addSubview(tile)
            tiles.append(tile); plays.append(play); durations.append(duration)
        }
        for (index, tile) in tiles.enumerated() {
            tile.isHidden = index >= items.count
            tile.tag = index
        }
        for (index, item) in items.enumerated() {
            plays[index].isHidden = !item.video
            durations[index].isHidden = !item.video || (item.duration ?? 0) <= 0
            durations[index].text = item.duration.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) }
            tiles[index].accessibilityLabel = item.video ? Strings.Chat.previewVideo : Strings.Chat.previewPhoto
            load(item, into: index)
        }
        applyHidden()
    }

    /// The videos of the album ahead of the tap, as far as the rules let them (MediaAutoload). The first few at once, the others
    /// after them: an album may hold ten.
    func loadAhead() {
        rest()
        let videos = videoURLs
        let first = videos.prefix(3).compactMap { VideoStream.warm($0) }
        warming = first
        guard videos.count > 3 else { return }
        warming.append(Task {
            for task in first { await task.value }
            for url in videos.dropFirst(3) {
                guard !Task.isCancelled, let next = VideoStream.warm(url) else { continue }
                await withTaskCancellationHandler { await next.value } onCancel: { next.cancel() }
            }
        })
    }
    func rest() {
        warming.forEach { $0.cancel() }
        warming.removeAll()
    }
    private func address(_ item: AlbumTile) -> URL? { item.url.flatMap { URL(string: $0, relativeTo: PairxChatMedia.baseURL)?.absoluteURL } }
    var videoURLs: [URL] { items.filter { $0.video && $0.id >= 0 }.compactMap(address) }
    /// Its photos that wait for a tap.
    var photosLeft: [URL] { items.filter { !$0.video && $0.id >= 0 }.compactMap(address).filter { !BubblePhoto.comes($0) } }
    /// The person tapped the album: all of it comes.
    func askPhotos() {
        let left = photosLeft
        guard !left.isEmpty else { return }
        left.forEach(BubblePhoto.ask)
        reconsider()
    }
    /// Photos the rules did not let in may come now.
    func reconsider() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        for (index, item) in items.enumerated() { load(item, into: index) }
    }

    func layout(frames: [CGRect]) {
        for (index, frame) in frames.enumerated() where index < tiles.count {
            tiles[index].frame = frame
            plays[index].frame = CGRect(x: (frame.width - 36) / 2, y: (frame.height - 36) / 2, width: 36, height: 36)
            let label = durations[index]
            let size = label.sizeThatFits(CGSize(width: 80, height: 18))
            label.frame = CGRect(x: 6, y: 6, width: size.width + 10, height: 18)
            label.layer.cornerRadius = 9
        }
        applyHidden()
    }

    func reset() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        rest()
        tiles.forEach { $0.image = nil }
        items = []
        hiddenID = nil
        hole.isHidden = true
    }

    /// The tile of one item, for the viewer's flight out of the bubble and back; nil for a video whose
    /// first frame has not come yet.
    func imageView(for id: Int) -> UIImageView? {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].video || tiles[index].image != nil else { return nil }
        return tiles[index]
    }

    /// Empties the tile whose photo the viewer shows.
    func setHidden(_ id: Int?) { hiddenID = id; applyHidden() }
    private func applyHidden() {
        for (index, tile) in tiles.enumerated() { tile.alpha = index < items.count && items[index].id == hiddenID ? 0 : 1 }
        let out = hiddenID.flatMap { id in items.firstIndex { $0.id == id } }
        hole.isHidden = out == nil
        if let out { hole.frame = tiles[out].frame }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let index = gesture.view?.tag, index < items.count else { return }
        onTap?(items[index])
    }

    /// As a single photo loads: from the memory cache (where a queued one already is), else over the media transport.
    private func load(_ item: AlbumTile, into index: Int) {
        guard let string = item.thumbURL ?? (item.video ? nil : item.url), let url = URL(string: string, relativeTo: PairxChatMedia.baseURL) else { return }
        let key = url.absoluteString, id = item.id, whole = item.thumbURL == nil && id >= 0
        // A sent photo is then shown itself, made the bubble's size: its thumbnail is 320 px (BubblePhoto).
        let sharp = item.video || id < 0 || item.thumbURL == nil || item.thumbURL == item.url ? nil : item.url.flatMap { URL(string: $0, relativeTo: PairxChatMedia.baseURL) }
        if let sharp, let held = BubblePhoto.held(sharp) { tiles[index].image = held; return }
        let cached = ImageCache.shared.getFromMemory(key)
        // One that waits for a tap is blurred, as a single photo.
        let waits = sharp.map { !BubblePhoto.comes($0) } ?? false
        if let cached { tiles[index].image = waits ? BubblePhoto.veiled(cached, key: key) : cached; if sharp == nil { return } }
        tasks.append(Task { [weak self] in
            // Without a thumbnail this is the photo itself, for the rules to decide.
            if cached == nil, let data = try? await (whole ? BubblePhoto.bytes(url) : PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)).0), !Task.isCancelled,
               let decoded = UIImage(data: data) {
                let image = await decoded.byPreparingForDisplay() ?? decoded
                await ImageCache.shared.set(image, for: key)
                await MainActor.run { self?.show(waits ? BubblePhoto.veiled(image, key: key) : image, at: index, for: id) }
            }
            guard let sharp, !Task.isCancelled, let image = await BubblePhoto.await(sharp), !Task.isCancelled else { return }
            await MainActor.run { self?.show(image, at: index, for: id, sharp: true) }
        })
    }
    private func show(_ image: UIImage, at index: Int, for id: Int, sharp: Bool = false) {
        // The cell may hold another album by now.
        guard index < items.count, items[index].id == id else { return }
        if sharp { BubblePhoto.sharpen(tiles[index], with: image) } else { tiles[index].image = image }
    }
}
