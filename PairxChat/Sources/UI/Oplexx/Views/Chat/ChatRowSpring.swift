import UIKit

/// The slight give of the bubbles while the chat is scrolled, as in Messages (recorded at 60 fps: about
/// 1.3 pt between two bubbles at 400 pt/s, never closer than at rest, gone as the list slows down).
///
/// The rows beyond the finger, on the side the list is coming from, trail behind it, so the gaps there open. One number,
/// the opening of a single gap, follows the speed of the list; a row's shift is that number over the rows between it and
/// the finger. Rows only ever move away from the finger: none overlaps another and no edge of the list is laid bare.
///
/// The shift is the row's `sublayerTransform`: the rows' own frames, `transform` (selection, removal) and the additive
/// glides on their layers (ChatListMotion) are left to those who own them.
@MainActor
final class ChatRowSpring {
    /// Points of one gap per point per second of the list, and the most one gap opens.
    private static let give: CGFloat = 1.33 / 400
    private static let most: CGFloat = 2.5
    /// How soon the opening follows the speed, seconds.
    private static let response: CGFloat = 0.07
    /// Far from the finger the shifts stop adding up: the total nears this many gaps.
    private static let reach: CGFloat = 8

    private weak var list: UICollectionView?
    private var link: CADisplayLink?
    /// The row under the finger, by its place now (a page of history put above it moves it).
    private var anchor: (() -> Int?)?
    /// Where the finger took a list still open: the rows go on round the earlier place until they are closed, or they would
    /// jump to the new one.
    private var nextAnchor: (() -> Int?)?
    private var lastOffset: CGFloat = 0
    /// Signed: above zero the list goes up and the rows below the finger trail.
    private var opening: CGFloat = 0

    init(list: UICollectionView) { self.list = list }

    /// The finger starts moving the list.
    func begin(anchor place: @escaping () -> Int?) {
        guard let list, !UIAccessibility.isReduceMotionEnabled else { return }
        if anchor == nil || abs(opening) < 0.05 { anchor = place; nextAnchor = nil } else { nextAnchor = place }
        guard link == nil else { return }
        lastOffset = list.contentOffset.y
        let proxy = Proxy(self)
        let link = CADisplayLink(target: proxy, selector: #selector(Proxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// At once back at rest: the chat is left, or its rows are about to be moved by something else.
    func stop() {
        link?.invalidate()
        link = nil
        anchor = nil
        nextAnchor = nil
        opening = 0
        list?.visibleCells.forEach(Self.release)
    }

    static func release(_ cell: UICollectionViewCell) {
        if !CATransform3DIsIdentity(cell.layer.sublayerTransform) { cell.layer.sublayerTransform = CATransform3DIdentity }
    }

    /// The opening of one gap after `time`, the list having moved by `moved` points in it (nil: it is not being scrolled).
    nonisolated static func next(_ opening: CGFloat, moved: CGFloat?, in time: CGFloat) -> CGFloat {
        guard time > 0 else { return opening }
        let target = max(-most, min(most, (moved ?? 0) / time * give))
        return opening + (target - opening) * (1 - exp(-time / response))
    }

    /// The shift of a row `rows` below the finger (above it: negative).
    nonisolated static func shift(rows: Int, opening: CGFloat) -> CGFloat {
        // Only the side the list comes from; on the other the rows would close in.
        guard rows != 0, (rows > 0) == (opening > 0) else { return 0 }
        return opening * reach * (1 - exp(-CGFloat(abs(rows)) / reach))
    }

    private func tick(_ link: CADisplayLink) {
        guard let list, list.window != nil else { stop(); return }
        let time = CGFloat(link.targetTimestamp - link.timestamp)
        let offset = list.contentOffset.y
        let moved = offset - lastOffset
        lastOffset = offset
        let scrolling = list.isTracking || list.isDecelerating
        // A page of history put in above moves the offset by its height: that is no speed.
        if scrolling, abs(moved) > list.bounds.height / 2 { return }
        let before = opening
        opening = Self.next(opening, moved: scrolling ? moved : nil, in: time)
        if let next = nextAnchor, abs(opening) < 0.05 || (before > 0) != (opening > 0) { anchor = next; nextAnchor = nil }
        if !scrolling, abs(opening) < 0.02 { stop(); return }
        guard let place = anchor?() else { stop(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in list.visibleCells {
            guard let item = list.indexPath(for: cell)?.item else { continue }
            let y = Self.shift(rows: item - place, opening: opening)
            if abs(y) > 0.01 { cell.layer.sublayerTransform = CATransform3DMakeTranslation(0, y, 0) } else { Self.release(cell) }
        }
        CATransaction.commit()
    }

    /// The link holds its target; the chat must not be held by it.
    private final class Proxy {
        weak var spring: ChatRowSpring?
        init(_ spring: ChatRowSpring) { self.spring = spring }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let spring else { link.invalidate(); return }
            spring.tick(link)
        }
    }
}
