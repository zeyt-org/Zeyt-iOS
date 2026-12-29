import Lottie
import UIKit

/// A brand mark animated by Lottie but shown as plain images, frame by frame: a system button keeps it as its own
/// image (so it moves with the glass under the finger) and a tick only swaps one picture. Every frame is drawn ahead,
/// a few per turn of the run loop, at twice the file's rate for ProMotion (as the composer's «+» does).
@MainActor final class LottieFrames {
    private let renderer: LottieAnimationView
    private var cache: [Int: UIImage] = [:]
    let framerate: Double
    private let last: AnimationFrameTime

    /// One set of frames per file and size for the whole app: every chat's composer shows the same pictures, and drawing
    /// them again for each chat opened cost a hundred frames on the main thread and their memory each time.
    static func shared(file: String, side: CGFloat) -> LottieFrames? {
        let key = "\(file)|\(side)"
        if let made = made[key] { return made }
        guard let frames = LottieFrames(file: file, side: side) else { return nil }
        made[key] = frames
        DispatchQueue.main.async { frames.prewarm() }
        return frames
    }
    private static var made: [String: LottieFrames] = [:]

    /// `side`: the canvas in points (the marks are drawn on a 100-unit canvas a tenth larger each side).
    init?(file: String, side: CGFloat) {
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/\(file).json").path ?? ""
        guard let animation = LottieAnimation.filepath(path) else { return nil }
        renderer = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        renderer.frame = CGRect(x: 0, y: 0, width: side, height: side)
        renderer.contentMode = .scaleAspectFit
        framerate = animation.framerate
        last = animation.endFrame
    }

    /// The frame as a template image, tinted by whoever shows it.
    func image(_ frame: AnimationFrameTime) -> UIImage {
        let key = Int((frame * 2).rounded())
        if let image = cache[key] { return image }
        renderer.currentFrame = AnimationFrameTime(key) / 2
        // Laid out before it draws: a frame drawn first, on a layer not yet sized, came out empty and stayed so from the cache.
        renderer.layoutIfNeeded()
        renderer.forceDisplayUpdate()
        let image = UIGraphicsImageRenderer(size: renderer.bounds.size).image { renderer.layer.render(in: $0.cgContext) }
            .withRenderingMode(.alwaysTemplate)
        if !Self.isBlank(image) { cache[key] = image }
        return image
    }

    /// The frame as `image`, or nil when it came out empty: for a button that must never show nothing.
    func still(_ frame: AnimationFrameTime) -> UIImage? {
        let image = image(frame)
        return Self.isBlank(image) ? nil : image
    }

    /// Nothing drawn at all, judged on a small copy of its alpha.
    private static func isBlank(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return true }
        let side = 24
        var alpha = [UInt8](repeating: 0, count: side * side)
        let drawn = alpha.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn && !alpha.contains { $0 > 8 }
    }

    func prewarm(from key: Int = 0) {
        let end = Int(last * 2)
        guard key <= end else { return }
        for k in key...min(key + 5, end) { _ = image(AnimationFrameTime(k) / 2) }
        DispatchQueue.main.async { [weak self] in self?.prewarm(from: key + 6) }
    }
}

/// Plays `LottieFrames` from one frame to another on the display link, up to 120 Hz, handing each frame to `show`.
/// A busy main thread does not make it jump: it goes on from where it was, at most a 30th of a second per tick.
@MainActor final class LottieFramePlayer: NSObject {
    private var link: CADisplayLink?
    private var run: (frame: AnimationFrameTime, to: AnimationFrameTime, last: CFTimeInterval)?
    private var show: ((UIImage) -> Void)?
    private var finish: (() -> Void)?
    private weak var frames: LottieFrames?

    var playing: Bool { link != nil }

    /// `finish` runs once the last frame is shown (not when stopped early).
    func play(_ frames: LottieFrames, from: AnimationFrameTime, to: AnimationFrameTime, show: @escaping (UIImage) -> Void, finish: (() -> Void)? = nil) {
        stop()
        self.frames = frames
        self.show = show
        self.finish = finish
        run = (from, to, CACurrentMediaTime())
        let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        show(frames.image(from))
    }

    func stop() {
        link?.invalidate(); link = nil; run = nil; show = nil; finish = nil
    }

    fileprivate func tick() {
        guard let run, let frames else { stop(); return }
        let now = CACurrentMediaTime()
        let frame = min(run.to, run.frame + AnimationFrameTime(min(now - run.last, 1.0 / 30) * frames.framerate))
        self.run = (frame, run.to, now)
        show?(frames.image(frame))
        if frame >= run.to {
            let done = finish
            stop()
            done?()
        }
    }

    /// The display link holds its target strongly; this keeps it from holding the player.
    private final class Ticker: NSObject {
        weak var player: LottieFramePlayer?
        init(_ player: LottieFramePlayer) { self.player = player; super.init() }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { if let player { player.tick() } else { link.invalidate() } }
        }
    }
}
