import Lottie
import StickerVideo
import UIKit

/// A sticker: its animation, played round while it is on screen;
/// with Reduce Motion a frame from the middle. A sticker of a set people make shows its picture (StickerImages); a video
/// sticker (section 10) its first frame, then its clip played round (StickerVideoClock) while motion is welcome. One the
/// app cannot draw shows its emoji.
final class StickerView: UIView {
    private let player = LottieAnimationView()
    private let picture = UIImageView()
    /// A video sticker's frames.
    private let motion = UIView()
    private var clip: WebMClip?
    private var video: StickerVideoPlayer?
    /// How many play at once around it: a chat's stickers or the panel's.
    var place: StickerVideoPlace = .panel
    private let fallback = UILabel()
    private var loading: Task<Void, Never>?
    private(set) var sticker: StickerRef?
    /// Off while something around the view hides it (a panel closed, a menu over the chat).
    var active = true { didSet { update() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        player.contentMode = .scaleAspectFit
        player.loopMode = .loop
        player.backgroundBehavior = .pauseAndRestore
        addSubview(player)
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        motion.layer.contentsGravity = .resizeAspect
        motion.isHidden = true
        addSubview(motion)
        fallback.textAlignment = .center
        fallback.adjustsFontSizeToFitWidth = true
        fallback.isHidden = true
        addSubview(fallback)
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ sticker: StickerRef?) {
        guard sticker != self.sticker else { update(); return }
        self.sticker = sticker
        loading?.cancel(); loading = nil
        stopVideo()
        clip = sticker.flatMap(StickerVideos.cached)
        motion.layer.contents = nil
        motion.isHidden = true
        picture.isHidden = false
        let url = sticker.flatMap(StickerCatalog.animation)
        player.animation = url.flatMap { LottieAnimation.filepath($0.path, animationCache: DefaultAnimationCache.sharedCache) }
        let made = sticker.map(StickerCatalog.isMade) ?? false
        picture.image = made ? sticker.flatMap(StickerImages.cached) : nil
        fallback.text = sticker?.emoji
        // While a picture loads, nothing: its emoji flashing first looks like a glitch.
        fallback.isHidden = sticker == nil || player.animation != nil || made
        if made, picture.image == nil, let sticker {
            loading = Task { [weak self] in
                let image = await StickerImages.image(sticker)
                guard let self, !Task.isCancelled, self.sticker == sticker else { return }
                if let image {
                    self.picture.image = image
                    self.picture.alpha = 0
                    UIView.animate(withDuration: 0.15) { self.picture.alpha = 1 }
                } else { self.fallback.isHidden = false }
            }
        }
        if let sticker, sticker.video, made, clip == nil {
            Task { [weak self] in
                let clip = await StickerVideos.clip(sticker)
                guard let self, self.sticker == sticker, let clip else { return }
                self.clip = clip
                self.update()
            }
        }
        if sticker?.video == true { StickerVideoClock.shared.watch(self) }
        update()
    }

    private func stopVideo() {
        if let video { StickerVideoClock.shared.drop(video) }
        video = nil
    }

    /// Low Power Mode, video autoplay or Reduce Motion changed.
    func motionChanged() { update() }

    private func updateVideo() {
        let wanted = clip != nil && window != nil && active && !isHidden && StickerVideoClock.shared.motionWelcome
        guard wanted, let clip else {
            if let video { StickerVideoClock.shared.drop(video) }
            if !StickerVideoClock.shared.motionWelcome { motion.isHidden = true; picture.isHidden = false }
            return
        }
        if video == nil {
            video = StickerVideoPlayer(clip: clip, place: place) { [weak self] frame in
                guard let self else { return }
                self.motion.layer.contents = frame
                // The first frame shown: the picture under it would show through the clear parts.
                if self.motion.isHidden { self.motion.isHidden = false; self.picture.isHidden = true }
            }
        }
        if let video { StickerVideoClock.shared.want(video) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        player.frame = bounds
        picture.frame = bounds
        motion.frame = bounds
        fallback.frame = bounds.insetBy(dx: bounds.width * 0.15, dy: bounds.height * 0.15)
        fallback.font = .systemFont(ofSize: bounds.height * 0.55)
    }

    override var isHidden: Bool { didSet { update() } }
    override func didMoveToWindow() { super.didMoveToWindow(); update() }

    private func update() {
        updateVideo()
        guard let animation = player.animation else { player.stop(); return }
        if UIAccessibility.isReduceMotionEnabled { player.currentFrame = animation.endFrame / 2; return }
        guard window != nil, active, !isHidden else { player.pause(); return }
        if !player.isAnimationPlaying { player.play() }
    }
}
