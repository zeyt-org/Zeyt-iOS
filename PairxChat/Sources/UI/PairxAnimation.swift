import Lottie
import SwiftUI
import UIKit

/// The brand's Lottie animations (assets/branding/lottie): each in a file for the light theme and one for the dark.
enum PairxAnimation: String {
    case launch = "zeyt-launch", emptyChats = "pairx-empty-chats", success = "pairx-success", offline = "pairx-offline"
    case hello = "pairx-hello", emptyCalls = "pairx-empty-calls", notFound = "pairx-not-found"
    case saved = "pairx-saved", friends = "pairx-friends", communities = "pairx-communities", failed = "pairx-failed"
    case archive = "pairx-archive", link = "pairx-link", devices = "pairx-devices"
    case reads = "pairx-reads", scheduled = "pairx-scheduled", catalog = "pairx-catalog"
    case folderMedia = "pairx-folder-media", folderFiles = "pairx-folder-files", folderLinks = "pairx-folder-links", folderVoice = "pairx-folder-voice"
    case folderApps = "pairx-folder-apps", views = "pairx-views", sign = "pairx-sign", mailbox = "pairx-mailbox", unlocked = "pairx-unlocked"
    case accessCamera = "pairx-access-camera", accessMicrophone = "pairx-access-microphone", accessPhotos = "pairx-access-photos"
    case groups = "pairx-groups", bell = "pairx-bell", error = "pairx-error"
    /// Pull to refresh (`PairxRefreshControl`): frames up to `pulled` follow the finger, the rest go round while it loads.
    case refresh = "pairx-refresh"
    static let pulled: AnimationFrameTime = 36
    /// The joystick of the «Игры» banner and the cabinet over the games screen's wordmark (GamesView), from the owner's
    /// SVGs: the art's own colours in both themes, one file each.
    case gamesJoystick = "pairx-games-joystick", gamesArcade = "pairx-games-arcade"
    /// «Четыре цвета»'s icon on the games screen and its page (GamesView.GameIcon).
    case gamesFourColors = "pairx-games-four-colors"
    /// The scene over «Профиль → Приложения» (assets/branding/lottie/source/apps.py, the owner's icons): played once on
    /// each opening, at rest on its last frame.
    case appsHero = "pairx-apps-hero"
    private var themed: Bool { self != .gamesJoystick && self != .gamesArcade && self != .gamesFourColors }

    /// The empty tab of a chat's shared media: «media», «files», «voice», «links» or «apps».
    static func folder(_ category: String) -> PairxAnimation {
        switch category {
        case "files": return .folderFiles
        case "voice": return .folderVoice
        case "links": return .folderLinks
        case "apps": return .folderApps
        default: return .folderMedia
        }
    }

    /// The bird's side on an empty screen.
    static let side: CGFloat = 160

    var loops: Bool { self != .launch && self != .success && self != .failed && self != .appsHero }
    /// What Reduce Motion shows instead: the end of an animation played once, a settled moment of a loop.
    var stillFrame: AnimationFrameTime {
        switch self {
        case .launch: return 79
        case .emptyChats: return 120
        case .success: return 107
        case .offline: return 30
        case .hello: return 270
        case .emptyCalls: return 412
        case .notFound: return 296
        case .saved: return 200
        case .friends: return 231
        case .communities: return 240
        case .failed: return 119
        case .archive: return 160
        case .link: return 200
        case .devices: return 200
        case .reads: return 280
        case .scheduled: return 120
        case .catalog: return 200
        case .folderMedia, .folderFiles, .folderLinks, .folderVoice, .folderApps: return 190
        case .views: return 120
        case .sign: return 150
        case .accessCamera, .accessMicrophone, .accessPhotos: return 240
        case .mailbox: return 30
        case .unlocked: return 0
        case .groups: return 40
        case .bell: return 0
        case .error: return 214
        case .refresh: return 36
        case .gamesJoystick, .gamesArcade, .gamesFourColors: return 0
        case .appsHero: return 175
        }
    }
    func load(dark: Bool) -> LottieAnimation? {
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/\(rawValue)\(dark && themed ? "-dark" : "").json").path ?? ""
        return LottieAnimation.filepath(path)
    }
}

/// Plays one `PairxAnimation`, for the theme it is told: only on screen, an animation played once to its end only once.
final class PairxAnimationView: UIView {
    private let player = LottieAnimationView()
    private var shown: (animation: PairxAnimation, dark: Bool)?
    private var played = false
    /// Shows the animation's still frame and never plays it (the wave of a launch for someone signed in).
    var still = false { didSet { if still != oldValue { update() } } }
    /// Layers of the scene left out (the confirmation's check of «pairx-devices» on a removed device's screen).
    var without: [String] = [] { didSet { if without != oldValue { hide() } } }
    /// Off while something around the view hides it.
    var active = true { didSet { update() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        player.frame = bounds
        player.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        player.contentMode = .scaleAspectFit
        player.backgroundBehavior = .pauseAndRestore
        addSubview(player)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ animation: PairxAnimation, dark: Bool) {
        if let shown, shown.animation == animation, shown.dark == dark { return }
        // A change of theme keeps its place and goes on from it (a launch can change theme on its first frames, where the
        // wave is still transparent); another animation starts over.
        let frame = shown?.animation == animation ? player.realtimeAnimationFrame : nil
        shown = (animation, dark)
        player.animation = animation.load(dark: dark)
        player.loopMode = animation.loops ? .loop : .playOnce
        hide()
        if let frame { player.currentFrame = frame } else { played = false }
        update()
    }
    private func hide() {
        for layer in without { player.setValueProvider(FloatValueProvider(0), keypath: AnimationKeypath(keypath: "\(layer).Transform.Opacity")) }
    }
    override var isHidden: Bool { didSet { update() } }
    override func didMoveToWindow() { super.didMoveToWindow(); update() }

    private func update() {
        guard let animation = shown?.animation else { return }
        if still || UIAccessibility.isReduceMotionEnabled { player.currentFrame = animation.stillFrame; return }
        guard window != nil, active, !isHidden else { player.pause(); return }
        guard !player.isAnimationPlaying, animation.loops || !played else { return }
        player.play { [weak self] finished in if finished { self?.played = true } }
    }
}

/// `PairxAnimationView` on a SwiftUI screen, in the theme of the screen.
struct PairxAnimationImage: UIViewRepresentable {
    let animation: PairxAnimation
    var still = false
    /// Layers of the scene left out.
    var without: [String] = []
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> PairxAnimationView { PairxAnimationView() }
    func updateUIView(_ view: PairxAnimationView, context: Context) {
        if view.still != still { view.still = still }
        if view.without != without { view.without = without }
        view.show(animation, dark: scheme == .dark)
    }
}

/// Pull to refresh with the bird (`PairxAnimation.refresh`) in place of the system spinner: as the list is pulled the ring draws
/// and the bird spreads its wings; while the list loads the bird flaps and the ring turns. With Reduce Motion it holds still.
final class PairxRefreshControl: UIRefreshControl {
    private let player = LottieAnimationView()
    private var dark: Bool?
    /// The list's offset: the control's own height does not follow the finger, the list does.
    private var pull: NSKeyValueObservation?
    private static let side: CGFloat = 34
    /// How far the list is pulled when the drawing is complete: about where UIKit starts the refresh.
    private static let full: CGFloat = 110

    override init() {
        super.init()
        tintColor = .clear
        player.contentMode = .scaleAspectFit
        player.isUserInteractionEnabled = false
        player.backgroundBehavior = .pauseAndRestore
        addSubview(player)
        addTarget(self, action: #selector(spin), for: .valueChanged)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        theme()
        player.frame = CGRect(x: (bounds.width - Self.side) / 2, y: (bounds.height - Self.side) / 2, width: Self.side, height: Self.side)
        if isRefreshing { spin() } else if let list = superview as? UIScrollView { follow(list) }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        pull = (superview as? UIScrollView)?.observe(\.contentOffset) { [weak self] list, _ in MainActor.assumeIsolated { self?.follow(list) } }
    }

    private func follow(_ list: UIScrollView) {
        guard !isRefreshing, !player.isAnimationPlaying else { return }
        let pulled = -(list.contentOffset.y + list.adjustedContentInset.top)
        player.currentFrame = PairxAnimation.pulled * min(1, max(0, pulled - 12) / (Self.full - 12))
    }

    override func beginRefreshing() { super.beginRefreshing(); spin() }
    override func endRefreshing() { super.endRefreshing(); player.stop(); setNeedsLayout() }

    @objc private func spin() {
        if UIAccessibility.isReduceMotionEnabled { player.currentFrame = PairxAnimation.pulled; return }
        guard !player.isAnimationPlaying, let end = player.animation?.endFrame else { return }
        player.play(fromFrame: PairxAnimation.pulled, toFrame: end, loopMode: .loop)
    }

    /// The file of the list's theme; a change of theme keeps the frame, and the flight if it is on.
    private func theme() {
        let dark = traitCollection.userInterfaceStyle == .dark
        guard self.dark != dark else { return }
        self.dark = dark
        let frame = player.realtimeAnimationFrame, playing = player.isAnimationPlaying
        player.animation = PairxAnimation.refresh.load(dark: dark)
        player.currentFrame = frame
        if playing { player.stop(); spin() }
    }
}
