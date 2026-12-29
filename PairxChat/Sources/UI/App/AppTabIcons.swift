import Lottie
import SwiftUI
import UIKit

/// The tab bar's icons (assets/branding/lottie/source/tabs.py): Lottie drawn into template images, so the system tab bar
/// keeps its glass, tint and badges. A chosen tab plays its icon once, frame by frame into its item; at rest, and with
/// Reduce Motion, every icon is its first frame. The profile's avatar springs into its ring the same way (AppTabAvatar).
@MainActor final class AppTabIcons {
    enum Icon: String, CaseIterable {
        // The study tab left for Pairx (AppPairx.swift); its drawing stays in PairxBrand unused.
        case calls = "pairx-tab-calls", chats = "pairx-tab-chats", profile
        /// The tab's place in the tab bar (AppShell's TabView).
        var index: Int { switch self { case .calls: return 0; case .chats: return 1; case .profile: return 2 } }
    }
    /// The avatar's spring: 0.6 s at 60 frames a second.
    private static let spring: AnimationFrameTime = 36
    weak var avatar: AppTabAvatar?
    /// The drawing, a little larger than the profile's 28 pt avatar (AppTabAvatar).
    private static let side: CGFloat = 31
    /// The room around it for the squash and the hops (MARGIN in tabs.py, a tenth of the drawing): the tab bar lays the
    /// icon out by the drawing and lets the motion run over its edge.
    private static let margin = side / 10
    private var players: [Icon: LottieAnimationView] = [:]
    private var rests: [Icon: UIImage] = [:]
    /// The frame each playing icon is on.
    private var shown: [Icon: UIImage] = [:]
    private weak var bar: UITabBarController?
    /// Where to look for the tab bar (`AppTabIconsHook`): the TabView's controller joins the hierarchy after the hook does.
    weak var probe: AppTabIconsHook.Probe?
    private var link: CADisplayLink?
    private var playing: (icon: Icon, frame: AnimationFrameTime, last: CFTimeInterval)?

    /// The icon for the TabView's item. SwiftUI sets it again whenever the shell's body is drawn, which a tab opened for
    /// the first time does many times a second: during a play it gets the frame on screen, not the rest.
    func image(_ icon: Icon) -> UIImage { shown[icon] ?? rest(icon) }
    /// The profile's avatar during its play; SwiftUI draws it itself otherwise.
    func playingAvatar() -> UIImage? { shown[.profile] }

    private func rest(_ icon: Icon) -> UIImage {
        if let image = rests[icon] { return image }
        let image = draw(icon, frame: 0)
        rests[icon] = image
        return image
    }

    /// Hands the items to UIKit once the tab bar is up: until then the first change of an item's image does not show.
    fileprivate func prime() {
        guard bar == nil, let found = probe?.tabBarController() else { return }
        bar = found
        for icon in Icon.allCases where icon != .profile { show(image(icon), on: icon) }
        if let avatar = avatar?.current(selected: found.selectedIndex == Icon.profile.index) { show(avatar, on: .profile) }
    }

    /// The avatar drawn anew (another photo, none, a colour, the theme). SwiftUI changes only the item's `image`, and a tab
    /// that is open shows `selectedImage`, set here before: the old photo stayed until another tab was chosen.
    fileprivate func redrawn(_ avatar: UIImage) {
        guard playing?.icon != .profile, let items = bar?.tabBar.items, items.indices.contains(Icon.profile.index),
              items[Icon.profile.index].selectedImage !== avatar else { return }
        show(avatar, on: .profile)
    }

    func play(_ icon: Icon) {
        stop()
        if bar == nil { bar = probe?.tabBarController() }
        guard !UIAccessibility.isReduceMotionEnabled, bar != nil, length(icon) != nil else { return }
        playing = (icon, 0, CACurrentMediaTime())
        let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
        // The first frame goes in at once: SwiftUI has just put the chosen look in, which would flash until the next tick.
        tick()
    }

    func stop() {
        link?.invalidate(); link = nil
        if let icon = playing?.icon {
            shown[icon] = nil
            if icon != .profile { show(rest(icon), on: icon) }
            else if let image = avatar?.current(selected: bar?.selectedIndex == icon.index) { show(image, on: icon) }
        }
        playing = nil
    }

    fileprivate func tick() {
        guard let playing, let end = length(playing.icon) else { stop(); return }
        // A tab opened for the first time can hold the main thread for a while: the icon goes on from where it was
        // instead of jumping to its end, at most a 30th of a second per tick.
        let now = CACurrentMediaTime()
        let frame = playing.frame + CGFloat(min(now - playing.last, 1.0 / 30) * 60)
        self.playing = (playing.icon, frame, now)
        guard frame < end else { stop(); return }
        guard let image = playing.icon == .profile ? avatar?.frame(frame / end) : draw(playing.icon, frame: frame) else { stop(); return }
        shown[playing.icon] = image
        show(image, on: playing.icon)
    }

    private func show(_ image: UIImage, on icon: Icon) {
        guard let items = bar?.tabBar.items, items.indices.contains(icon.index) else { return }
        let item = items[icon.index]
        item.image = image; item.selectedImage = image
    }

    /// How many frames, at 60 a second like every animation in tabs.py, the icon plays.
    private func length(_ icon: Icon) -> AnimationFrameTime? { icon == .profile ? Self.spring : player(icon).animation?.endFrame }

    private func player(_ icon: Icon) -> LottieAnimationView {
        if let player = players[icon] { return player }
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/\(icon.rawValue).json").path ?? ""
        // The main-thread engine draws on demand, so a frame can be rendered into an image at once.
        let player = LottieAnimationView(animation: LottieAnimation.filepath(path), configuration: LottieConfiguration(renderingEngine: .mainThread))
        player.frame = CGRect(x: 0, y: 0, width: Self.side + 2 * Self.margin, height: Self.side + 2 * Self.margin)
        player.contentMode = .scaleAspectFit
        players[icon] = player
        return player
    }

    private func draw(_ icon: Icon, frame: AnimationFrameTime) -> UIImage {
        let player = player(icon)
        player.currentFrame = frame
        player.forceDisplayUpdate()
        player.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: player.bounds.size).image { context in player.layer.render(in: context.cgContext) }
        let room = UIEdgeInsets(top: Self.margin, left: Self.margin, bottom: Self.margin, right: Self.margin)
        return image.withAlignmentRectInsets(room).withRenderingMode(.alwaysTemplate)
    }

    /// The display link holds its target strongly; this keeps it from holding the icons.
    private final class Ticker: NSObject {
        weak var icons: AppTabIcons?
        init(_ icons: AppTabIcons) { self.icons = icons; super.init() }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { if let icons { icons.tick() } else { link.invalidate() } }
        }
    }
}

/// Finds the UITabBarController of the TabView it sits beside, for `AppTabIcons`.
struct AppTabIconsHook: UIViewRepresentable {
    let icons: AppTabIcons
    /// The profile tab's avatar as it looks at rest: a new one goes to the tab bar at once.
    let avatar: UIImage
    final class Probe: UIView {
        weak var icons: AppTabIcons?
        override func layoutSubviews() { super.layoutSubviews(); icons?.prime() }
        func tabBarController() -> UITabBarController? {
            guard let root = window?.rootViewController else { return nil }
            return Self.tabs(in: root)
        }
        private static func tabs(in controller: UIViewController) -> UITabBarController? {
            if let bar = controller as? UITabBarController { return bar }
            for child in controller.children { if let bar = tabs(in: child) { return bar } }
            return nil
        }
    }
    func makeUIView(context: Context) -> Probe { let probe = Probe(); probe.icons = icons; icons.probe = probe; return probe }
    func updateUIView(_ probe: Probe, context: Context) { icons.redrawn(avatar) }
}
