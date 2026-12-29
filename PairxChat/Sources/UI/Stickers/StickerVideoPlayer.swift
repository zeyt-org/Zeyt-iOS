import QuartzCore
import StickerVideo
import UIKit

/// Where a video sticker plays, and how many play there at once: six in a chat,
/// twelve in the panel and sheets. The ones that asked last play; the others hold their frame.
enum StickerVideoPlace: CaseIterable {
    case chat, panel
    var limit: Int { self == .chat ? 6 : 12 }
}

/// One clock for every video sticker on screen: a display link at 30 frames a second while any wants to play, and two
/// decoding threads shared by all. A sticker plays only while motion is welcome — not in Low Power Mode, with video
/// autoplay off or with Reduce Motion — and then shows its first frame (the PNG) instead.
@MainActor final class StickerVideoClock {
    static let shared = StickerVideoClock()

    private var link: CADisplayLink?
    /// Every player that wants to play, in the order it asked.
    private var wanting: [StickerVideoPlayer] = []
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "StickerVideo"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// Views to tell when motion becomes welcome or not.
    private let watchers = NSHashTable<AnyObject>.weakObjects()

    private init() {
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, UIAccessibility.videoAutoplayStatusDidChangeNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { StickerVideoClock.shared.motionChanged() }
            }
        }
    }

    var motionWelcome: Bool {
        !ProcessInfo.processInfo.isLowPowerModeEnabled && UIAccessibility.isVideoAutoplayEnabled && !UIAccessibility.isReduceMotionEnabled
    }

    func watch(_ view: StickerView) { watchers.add(view) }

    private func motionChanged() {
        for case let view as StickerView in watchers.allObjects { view.motionChanged() }
    }

    func want(_ player: StickerVideoPlayer) {
        guard !wanting.contains(where: { $0 === player }) else { return }
        wanting.append(player)
        arrange()
    }

    func drop(_ player: StickerVideoPlayer) {
        wanting.removeAll { $0 === player }
        player.hold()
        arrange()
    }

    /// The last `limit` of each place play; the rest hold (and let go of their decoders).
    private func arrange() {
        for place in StickerVideoPlace.allCases {
            let here = wanting.filter { $0.place == place }
            for (index, player) in here.enumerated() {
                if index >= here.count - place.limit { player.resume() } else { player.hold() }
            }
        }
        if wanting.isEmpty {
            link?.invalidate(); link = nil
        } else if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        for player in wanting where player.playing { player.advance(now, on: queue) }
    }
}

/// One video sticker's frames on its way to a view: decoded on the clock's threads one at a time, shown when due.
@MainActor final class StickerVideoPlayer {
    let place: StickerVideoPlace
    private let clip: WebMClip
    private let show: (CGImage) -> Void
    private var decoder: Box?
    private var decoding = false
    private var due: CFTimeInterval = 0
    private var failures = 0
    private(set) var playing = false

    /// The decoder crosses to the decoding thread; only one frame of a player is decoded at a time.
    private final class Box: @unchecked Sendable {
        let decoder: StickerClipDecoder
        init(_ decoder: StickerClipDecoder) { self.decoder = decoder }
    }

    init(clip: WebMClip, place: StickerVideoPlace, show: @escaping (CGImage) -> Void) {
        self.clip = clip
        self.place = place
        self.show = show
    }

    func resume() {
        guard !playing else { return }
        playing = true
        due = 0
    }

    /// Stops and lets the decoder go; the frame shown stays. Playing again starts from the first frame.
    func hold() {
        playing = false
        if !decoding { decoder = nil }
    }

    func advance(_ now: CFTimeInterval, on queue: OperationQueue) {
        guard playing, !decoding, now >= due, failures < 3 else { return }
        if decoder == nil {
            guard let made = try? StickerClipDecoder(clip: clip) else { failures = 3; return }
            decoder = Box(made)
        }
        guard let box = decoder else { return }
        decoding = true
        queue.addOperation { [weak self] in
            let frame = try? box.decoder.next()
            DispatchQueue.main.async {
                guard let self else { return }
                self.decoding = false
                if !self.playing { self.decoder = nil; return }
                guard let frame else { self.failures += 1; return }
                self.show(frame.image)
                // On time from the first frame; a player that fell behind (a busy moment) starts counting again.
                let start = self.due == 0 || CACurrentMediaTime() - self.due > 0.25 ? CACurrentMediaTime() : self.due
                self.due = start + Double(frame.length) / 1000
            }
        }
    }
}
