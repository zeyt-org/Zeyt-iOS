import UIKit

/// A theme chosen by hand spreads from the finger as a growing circle: the screen as it was is kept as a picture over
/// the window, the theme changes under it, and a widening hole in the picture shows the new one. A change that leaves
/// the screen as it is (the system's theme chosen while it is the same) plays nothing; nor does Reduce Motion.
@MainActor enum ThemeReveal {
    /// Where the last touch went down, in window coordinates.
    private static var lastTouch: CGPoint?
    private static var tracked = Set<ObjectIdentifier>()

    /// Watches the touches of `window` without taking any of them.
    static func track(_ window: UIWindow) {
        guard tracked.insert(ObjectIdentifier(window)).inserted else { return }
        window.addGestureRecognizer(TouchTracker { lastTouch = $0 })
    }

    /// Runs `change`, the theme's change, under the reveal. `style` is the look it leads to.
    static func run(to style: UIUserInterfaceStyle, _ change: () -> Void) {
        // The app's own window: a call's window or capsule above it may still be key (CallCenter).
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { $0.windowLevel == .normal && !$0.isHidden }
        let window = windows.first { $0.isKeyWindow } ?? windows.first
        guard let window, !UIAccessibility.isReduceMotionEnabled, window.traitCollection.userInterfaceStyle != style,
              let picture = window.snapshotView(afterScreenUpdates: false) else { change(); return }
        picture.frame = window.bounds
        picture.isUserInteractionEnabled = false
        window.addSubview(picture)
        change()
        let centre = lastTouch ?? CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let corners = [CGPoint.zero, CGPoint(x: window.bounds.maxX, y: 0), CGPoint(x: 0, y: window.bounds.maxY), CGPoint(x: window.bounds.maxX, y: window.bounds.maxY)]
        let reach = corners.map { hypot($0.x - centre.x, $0.y - centre.y) }.max() ?? 800
        let mask = CAShapeLayer()
        mask.fillRule = .evenOdd
        mask.frame = picture.bounds
        func hole(_ radius: CGFloat) -> CGPath {
            let path = UIBezierPath(rect: picture.bounds)
            path.append(UIBezierPath(arcCenter: centre, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: true))
            return path.cgPath
        }
        mask.path = hole(0.1)
        picture.layer.mask = mask
        // The screens repaint in the new theme over a frame or two; the circle starts once they have.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            CATransaction.begin()
            CATransaction.setCompletionBlock { picture.removeFromSuperview() }
            let grow = CABasicAnimation(keyPath: "path")
            grow.fromValue = hole(0.1)
            grow.toValue = hole(reach)
            grow.duration = 0.62
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.2, 1)
            grow.fillMode = .forwards
            grow.isRemovedOnCompletion = false
            mask.add(grow, forKey: "reveal")
            CATransaction.commit()
        }
    }

    /// Notes every touch that begins and fails at once, so it never holds or cancels anything.
    private final class TouchTracker: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private let seen: (CGPoint) -> Void
        init(_ seen: @escaping (CGPoint) -> Void) {
            self.seen = seen
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let window = view as? UIWindow { seen(touch.location(in: window)) }
            state = .failed
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
