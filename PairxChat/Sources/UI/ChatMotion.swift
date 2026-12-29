import UIKit

// The chat's small moments of motion: the ticks that write themselves, a reaction's burst, the
// typing dots, a deleted message drawing back and the notices' marks. Each one plays once where it happens and
// leaves the view as it was; with Reduce Motion none of them plays.

/// The ticks of my message writing themselves: the first when the server takes the message, the second when it is read.
@MainActor enum ChatTicks {
    enum Change { case sent, read }

    /// `old` is what the view showed before (`read` crossfades its colour); the view already shows the new ticks.
    /// `firstWidth` is the width of one tick, the part of the pair the second one does not cover.
    static func play(_ change: Change, on view: UIImageView, old: UIImage?, firstWidth: CGFloat) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        // The cell lays its meta out after configuring: the ticks have their frame on the next turn.
        DispatchQueue.main.async {
            guard view.window != nil, view.bounds.width > 0, !view.isHidden else { return }
            switch change {
            case .sent: wipe(view, from: 0, duration: 0.32)
            // Read while its first tick is still being written (a quick reader): the pair writes itself in one stroke.
            case .read where view.layer.mask?.animation(forKey: "wipe") != nil:
                wipe(view, from: 0, duration: 0.4)
            case .read:
                if let old, let superview = view.superview {
                    let fading = UIImageView(image: old)
                    fading.frame = CGRect(origin: view.frame.origin, size: old.size)
                    superview.insertSubview(fading, aboveSubview: view)
                    UIView.animate(withDuration: 0.28, delay: 0.05, options: .curveEaseOut) { fading.alpha = 0 } completion: { _ in fading.removeFromSuperview() }
                }
                wipe(view, from: min(firstWidth, view.bounds.width), duration: 0.26)
            }
            // A small nod at the end of the stroke, from where the ticks end.
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [1, 1, 1.22, 0.96, 1]
            pop.keyTimes = [0, 0.45, 0.68, 0.86, 1]
            pop.duration = 0.5
            view.layer.add(pop, forKey: "tickPop")
        }
    }

    /// Reveals the view from its left edge, as a stroke that is drawn.
    private static func wipe(_ view: UIView, from start: CGFloat, duration: CFTimeInterval) {
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.anchorPoint = CGPoint(x: 0, y: 0.5)
        // Taller than the view: the pop must not cut the strokes.
        mask.bounds = CGRect(x: 0, y: 0, width: view.bounds.width + 4, height: view.bounds.height + 8)
        mask.position = CGPoint(x: -2, y: view.bounds.midY)
        view.layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { if view.layer.mask === mask { view.layer.mask = nil } }
        let grow = CABasicAnimation(keyPath: "bounds.size.width")
        grow.fromValue = start + 2
        grow.toValue = view.bounds.width + 4
        grow.duration = duration
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
        mask.add(grow, forKey: "wipe")
        CATransaction.commit()
    }
}

/// A reaction I have just put. Chosen in the message's menu, its emoji leaves the menu at once and flies on an arc to
/// its chip under the message; put another way (a double tap, a chip, the picker), it pops up over the chip and drops
/// in. It lands with a squash of the chip and a burst of confetti in the emoji's own colours.
///
/// The flight is bent, whenever the chip moves, towards where the chip is *now* (the list may scroll, the cell grow, the
/// menu close under it), so it always ends exactly on the chip; and whichever cell shows the message picks it up (`offer`),
/// so a cell configured anew, or another cell for the same message, never leaves the emoji hanging.
@MainActor enum ChatReactionBurst {
    /// The emoji on its way, at most one.
    private static var flight: Flight?
    /// A reaction asked for that has no flight yet (a double tap, a chip, the picker): its chip pops it in once drawn.
    private static var expected: (emoji: String, message: Int, until: CFTimeInterval)?

    /// The menu's emoji, tapped: a copy of it flies from `label` towards `expected` (window coordinates), the place under
    /// the bubble where the chip should appear, and on to the chip once it is drawn.
    static func launch(_ emoji: String, from label: UIView, towards expected: CGPoint, message: Int? = nil) {
        flight?.cancel()
        guard !UIAccessibility.isReduceMotionEnabled, let window = label.window else { return }
        let copy = emojiLabel(emoji)
        copy.center = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: window)
        window.addSubview(copy)
        let next = Flight(emoji: copy, text: emoji, from: copy.center, expected: expected, thrown: true)
        next.message = message
        flight = next
        next.start()
    }

    /// A reaction of mine about to be put on `message` some other way than the menu: when its chip comes, the emoji
    /// pops in over it (`offer`).
    static func expect(_ emoji: String, message: Int) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if let flight, flight.text == emoji, flight.message == nil || flight.message == message { flight.message = message; return }
        expected = (emoji, message, CACurrentMediaTime() + 3)
    }

    /// My chips as a cell has just drawn them for `message`: the emoji in flight goes to its chip, or the one expected
    /// pops in over it. Every configuration of every cell offers them, so a reload does not lose the landing.
    static func offer(_ chips: [ChatReactionChip], message: Int) {
        if let flight, flight.message == nil || flight.message == message, let chip = chips.first(where: { $0.emoji == flight.text }) {
            flight.attach(chip, message: message)
            return
        }
        guard let wanted = expected, wanted.message == message, CACurrentMediaTime() < wanted.until,
              let chip = chips.first(where: { $0.emoji == wanted.emoji }) else { return }
        expected = nil
        pop(on: chip, message: message)
    }

    /// My new reaction's chip, seen by a cell's comparison with what it drew before: it springs in, and its emoji pops
    /// in unless a flight or an expected reaction already brings it (`offer`, called first).
    static func land(on chip: ChatReactionChip, message: Int) {
        guard !UIAccessibility.isReduceMotionEnabled else { flight?.cancel(); return }
        spring(chip, from: 0.3, damping: 0.62)
        if let flight, flight.attached(to: chip) { return }
        if let flight, flight.text == chip.emoji, flight.message == nil || flight.message == message {
            flight.attach(chip, message: message)
            return
        }
        pop(on: chip, message: message)
    }

    /// The same reaction drawn again by a new configuration of the cell: kept for the callers, `offer` does the work.
    static func follow(_ chip: ChatReactionChip, message: Int) {
        guard let flight, flight.text == chip.emoji, flight.message == message else { return }
        flight.attach(chip, message: message)
    }

    private static func pop(on chip: ChatReactionChip, message: Int) {
        flight?.cancel()
        let next = Flight(emoji: emojiLabel(chip.emoji), text: chip.emoji, from: .zero, expected: .zero, thrown: false)
        next.attach(chip, message: message)
        flight = next
        next.start()
    }

    private static func emojiLabel(_ emoji: String) -> UILabel {
        let label = UILabel()
        label.text = emoji
        label.font = .systemFont(ofSize: 32)
        label.textAlignment = .center
        label.bounds = CGRect(x: 0, y: 0, width: 48, height: 48)
        label.isUserInteractionEnabled = false
        label.accessibilityElementsHidden = true
        return label
    }

    /// The emoji's way: thrown, an arc from the menu; popped, up over the chip and down into it. The whole of it is given to
    /// Core Animation at once, so it goes on evenly while the main thread redraws the chat for the reaction; placed by the
    /// main thread frame by frame it stood still for that time and then jumped. Every frame it only asks where its chip's
    /// emoji stands now, and when that has moved the rest of the way is bent to it, from where the emoji is. At the end it
    /// rests on the chip until the chip can be seen (the message's menu still going), and lands.
    @MainActor private final class Flight: NSObject {
        let emoji: UILabel, text: String
        var message: Int?
        private weak var chip: ChatReactionChip?
        private let from: CGPoint
        private let expected: CGPoint
        private let thrown: Bool
        private var link: CADisplayLink?
        private var born: CFTimeInterval = 0
        /// When the current way began, and how long it takes; nil until the popped emoji's chip is in a window.
        private var began: CFTimeInterval?
        private var duration: CFTimeInterval
        /// A short glide from where the emoji rests to its chip, when the chip came after the way ended.
        private var glide: (from: CGPoint, scale: CGFloat, began: CFTimeInterval)?
        private var done = false
        private var current: (point: CGPoint, scale: CGFloat) = (.zero, 1)
        /// The way Core Animation is playing: where it ends, when it was last bent, and how far off its new curve the emoji
        /// was then, which wears off by the end.
        private var way: (end: Place, bentAt: Double, off: Frame)?
        private typealias Place = (point: CGPoint, scale: CGFloat)
        private typealias Frame = (point: CGPoint, scale: CGFloat, turn: CGFloat)
        /// Since when the chip it was going to has been gone (the reaction taken back, the chat left), if it has.
        private var lost: CFTimeInterval?
        private static let landed: CGFloat = 17 / 32

        init(emoji: UILabel, text: String, from: CGPoint, expected: CGPoint, thrown: Bool) {
            self.emoji = emoji; self.text = text; self.from = from; self.expected = expected; self.thrown = thrown
            // Quick, as a tap's answer should be: about two fifths of a second either way.
            duration = thrown ? 0.38 : 0.4
            super.init()
        }

        func attached(to chip: ChatReactionChip) -> Bool { self.chip === chip }

        func attach(_ chip: ChatReactionChip, message: Int) {
            if let old = self.chip, old !== chip { old.setEmojiHidden(false) }
            self.chip = chip
            self.message = message
            chip.setEmojiHidden(true)
        }

        func start() {
            born = CACurrentMediaTime()
            if thrown { began = born; current = (from, 1); fly(to: target() ?? (expected, Self.landed), at: 0) }
            else { emoji.alpha = 0 }
            let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func cancel() {
            guard !done else { return }
            done = true
            link?.invalidate(); link = nil
            halt()
            chip?.setEmojiHidden(false)
            if ChatReactionBurst.flight === self { ChatReactionBurst.flight = nil }
            let emoji = self.emoji
            UIView.animate(withDuration: 0.16) { emoji.alpha = 0 } completion: { _ in emoji.removeFromSuperview() }
        }

        /// The chip's emoji now, in the window, and the size the emoji lands at; nil while there is no chip in a window.
        private func target() -> (point: CGPoint, scale: CGFloat)? {
            guard let chip, let window = chip.window else { return nil }
            return (chip.emojiCentre(in: window), chip.emojiPointSize / 32)
        }

        fileprivate func tick() {
            guard !done else { return }
            let now = CACurrentMediaTime()
            // Nothing to land in (the reaction failed, the message went away): it only goes.
            if now - born > 2.2 { cancel(); return }
            let goal = target()
            // A chip taken away: a new configuration brings its successor at once (`offer`); if none comes, the
            // reaction is gone and so is the emoji, where it is.
            if chip != nil, goal == nil {
                if lost == nil { lost = now }
                if now - (lost ?? now) > 0.12 { cancel(); return }
                if began != nil { return }
            } else {
                lost = nil
            }
            if !thrown, began == nil {
                // Popped: it starts once its chip stands in a window, over it.
                guard let goal else { return }
                if emoji.superview !== chip?.window, let window = chip?.window { window.addSubview(emoji) }
                emoji.alpha = 1
                began = now
                current = (goal.point, 0.2)
            }
            guard let began else { return }
            let end = goal ?? (expected, Self.landed)
            let t = min(1, (now - began) / duration)
            if t < 1 {
                if let way, abs(way.end.point.x - end.point.x) < 0.5, abs(way.end.point.y - end.point.y) < 0.5 { return }
                fly(to: end, at: t)
                return
            }
            // Its last frame, whatever is left of the animation: from here on it is placed.
            if way != nil { halt() }
            // The way is over: a chip that came late is glided to; then it rests on the chip until it can be seen.
            guard let goal else { rest(at: end, now: now); return }
            if let glide {
                let g = min(1, (now - glide.began) / 0.16)
                let e = easeInOut(g)
                place(mix(glide.from, goal.point, e), scale: glide.scale + (goal.scale - glide.scale) * e, turn: 0)
                if g < 1 { return }
            } else if hypot(current.point.x - goal.point.x, current.point.y - goal.point.y) > 1.5 {
                glide = (current.point, current.scale, now)
                return
            }
            place(goal.point, scale: goal.scale, turn: 0)
            if let chip, chip.window != nil, Self.visible(chip) { land() }
        }

        /// Gives Core Animation the way from `t` (0…1) on, to `end`. Bent on the way, it leaves from where the emoji is.
        private func fly(to end: Place, at t: Double) {
            guard let began else { return }
            let fresh = curve(t, to: end)
            let now = way == nil ? fresh : frame(t)
            way = (end, t, (CGPoint(x: now.point.x - fresh.point.x, y: now.point.y - fresh.point.y), now.scale - fresh.scale, now.turn - fresh.turn))
            // Points of the curve at 120 a second, straight between them.
            let steps = max(2, Int(((1 - t) * duration * 120).rounded(.up)))
            let frames = (0...steps).map { frame(t + (1 - t) * Double($0) / Double(steps)) }
            let move = CAKeyframeAnimation(keyPath: "position")
            move.values = frames.map { NSValue(cgPoint: $0.point) }
            let turn = CAKeyframeAnimation(keyPath: "transform")
            turn.values = frames.map { NSValue(caTransform3D: CATransform3DMakeAffineTransform(Self.transform($0))) }
            let last = frames[steps]
            place(last.point, scale: last.scale, turn: last.turn)
            for (key, animation) in [("position", move), ("transform", turn)] {
                animation.calculationMode = .linear
                animation.beginTime = emoji.layer.convertTime(began + t * duration, from: nil)
                animation.duration = (1 - t) * duration
                animation.fillMode = .backwards
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                emoji.layer.add(animation, forKey: key)
            }
        }
        /// Stops the way where the emoji is now.
        private func halt() {
            guard way != nil, let began else { return }
            let now = frame(min(1, (CACurrentMediaTime() - began) / duration))
            way = nil
            emoji.layer.removeAnimation(forKey: "position")
            emoji.layer.removeAnimation(forKey: "transform")
            place(now.point, scale: now.scale, turn: now.turn)
        }
        /// The way as it is played at `t`: its curve, and what is left of the bend.
        private func frame(_ t: Double) -> Frame {
            guard let way else { return (current.point, current.scale, 0) }
            let on = curve(t, to: way.end)
            let left = way.bentAt < 1 ? CGFloat(1 - easeInOut(min(1, max(0, (t - way.bentAt) / (1 - way.bentAt))))) : 0
            return (CGPoint(x: on.point.x + way.off.point.x * left, y: on.point.y + way.off.point.y * left),
                    on.scale + way.off.scale * left, on.turn + way.off.turn * left)
        }
        private func curve(_ t: Double, to end: Place) -> Frame { thrown ? throwFrame(t, to: end) : popFrame(t, to: end) }

        /// The arc from the menu: up and over, towards the chip.
        private func throwFrame(_ t: Double, to end: Place) -> Frame {
            let e = CGFloat(easeThrow(t))
            let side: CGFloat = end.point.x >= from.x ? 1 : -1
            let lift: CGFloat = end.point.y > from.y ? 14 : min(100, max(40, abs(end.point.y - from.y) * 0.4))
            let control = CGPoint(x: from.x + (end.point.x - from.x) * 0.35 + side * 24, y: min(from.y, end.point.y) - lift)
            let u = 1 - e
            let point = CGPoint(x: u * u * from.x + 2 * u * e * control.x + e * e * end.point.x,
                                y: u * u * from.y + 2 * u * e * control.y + e * e * end.point.y)
            // Grows as it leaves, shrinks to the chip's size as it comes; a turn there and back.
            let scale = t < 0.3 ? 1 + 0.3 * CGFloat(easeInOut(t / 0.3)) : 1.3 + (end.scale - 1.3) * CGFloat(easeInOut((t - 0.3) / 0.7))
            return (point, scale, 0.28 * side * CGFloat(sin(Double.pi * t)))
        }

        /// Popped: it springs up over the chip with a tilt, then drops into it.
        private func popFrame(_ t: Double, to end: Place) -> Frame {
            let above = CGPoint(x: end.point.x, y: end.point.y - 40)
            if t < 0.5 {
                let k = t / 0.5
                let spring = 1 - exp(-6 * k) * cos(9 * k)
                return (mix(end.point, above, CGFloat(easeOut(k))), 0.2 + 0.85 * CGFloat(spring), CGFloat(0.3 - 0.4 * easeOut(k)))
            } else {
                let k = easeInOut((t - 0.5) / 0.5)
                return (mix(above, end.point, CGFloat(k)), 1.05 + (end.scale - 1.05) * CGFloat(k), CGFloat(-0.1 * (1 - k)))
            }
        }

        /// Waiting for a chip that has not come: it breathes where it is.
        private func rest(at end: (point: CGPoint, scale: CGFloat), now: CFTimeInterval) {
            let breathe = 1 + 0.06 * CGFloat(sin((now - born) * 2 * .pi / 0.64))
            place(end.point, scale: end.scale * 1.12 * breathe, turn: 0)
        }

        private func place(_ point: CGPoint, scale: CGFloat, turn: CGFloat) {
            current = (point, scale)
            emoji.center = point
            emoji.transform = Self.transform((point, scale, turn))
        }
        private static func transform(_ frame: Frame) -> CGAffineTransform {
            CGAffineTransform(scaleX: frame.scale, y: frame.scale).rotated(by: frame.turn)
        }

        private func land() {
            guard !done else { return }
            done = true
            link?.invalidate(); link = nil
            emoji.removeFromSuperview()
            if ChatReactionBurst.flight === self { ChatReactionBurst.flight = nil }
            guard let chip else { return }
            chip.setEmojiHidden(false)
            guard chip.window != nil else { return }
            ChatReactionBurst.squash(chip)
            ChatReactionBurst.confetti(from: chip, colours: ChatReactionBurst.colours(of: chip.emoji))
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.8)
        }

        private static func visible(_ view: UIView) -> Bool {
            var current: UIView? = view
            while let next = current {
                if next.isHidden || next.alpha < 0.01 { return false }
                current = next.superview
            }
            return true
        }

        private func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        private func easeInOut(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
        private func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
        /// The throw's pace: away quickly, a gentle arrival.
        private func easeThrow(_ t: Double) -> Double {
            // cubic-bezier(0.32, 0, 0.25, 1) by a few Newton steps on x.
            var u = t
            for _ in 0..<6 {
                let x = 3 * (1 - u) * (1 - u) * u * 0.32 + 3 * (1 - u) * u * u * 0.25 + u * u * u - t
                let dx = 3 * (1 - u) * (1 - u) * 0.32 + 6 * (1 - u) * u * (0.25 - 0.32) + 3 * u * u * (1 - 0.25)
                if abs(dx) < 1e-6 { break }
                u = min(1, max(0, u - x / dx))
            }
            return 3 * (1 - u) * u * u * 1 + u * u * u
        }

        /// The display link holds its target strongly; this keeps it from holding the flight.
        private final class Ticker: NSObject {
            weak var flight: Flight?
            init(_ flight: Flight) { self.flight = flight; super.init() }
            @objc func tick(_ link: CADisplayLink) {
                MainActor.assumeIsolated { if let flight { flight.tick() } else { link.invalidate() } }
            }
        }
    }

    /// Someone else's new reaction only springs in.
    static func popIn(_ chip: UIView) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        spring(chip, from: 0.4, damping: 0.55)
    }

    /// A count that changed.
    static func nudge(_ chip: UIView) {
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.12, 0.97, 1]
        pop.keyTimes = [0, 0.35, 0.7, 1]
        pop.duration = 0.34
        chip.layer.add(pop, forKey: "nudge")
    }

    /// A reaction taken back: its old chip shrinks and fades where it stood.
    static func fadeAway(_ chip: UIView, in host: UIView) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        host.addSubview(chip)
        chip.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseIn]) {
            chip.alpha = 0
            chip.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
        } completion: { _ in chip.removeFromSuperview() }
    }

    /// A spring of the layer's scale: the view's frame and transform stay as the cell laid them out.
    private static func spring(_ view: UIView, from: CGFloat, damping: CGFloat) {
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = from; pop.toValue = 1
        pop.mass = 0.6; pop.stiffness = 460; pop.damping = damping * 2 * (460 * 0.6).squareRoot()
        pop.duration = pop.settlingDuration
        view.layer.add(pop, forKey: "pop")
    }

    /// The landing: flattened under the emoji, then back with a wobble.
    fileprivate static func squash(_ chip: UIView) {
        let x = CAKeyframeAnimation(keyPath: "transform.scale.x")
        x.values = [1, 1.22, 0.92, 1.05, 1]
        let y = CAKeyframeAnimation(keyPath: "transform.scale.y")
        y.values = [1, 0.8, 1.1, 0.97, 1]
        for k in [x, y] { k.keyTimes = [0, 0.2, 0.5, 0.75, 1] }
        let group = CAAnimationGroup()
        group.animations = [x, y]
        group.duration = 0.36
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        chip.layer.add(group, forKey: "squash")
    }

    /// A few colours of the emoji, the most vivid first; grey when it has none.
    private static var palettes: [String: [UIColor]] = [:]
    fileprivate static func colours(of emoji: String) -> [UIColor] {
        if let known = palettes[emoji] { return known }
        let side = 24
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            (emoji as NSString).draw(in: CGRect(x: 0, y: 0, width: side, height: side), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
        }
        var buckets: [Int: (count: Int, r: CGFloat, g: CGFloat, b: CGFloat)] = [:]
        if let cg = image.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            let perPixel = cg.bitsPerPixel / 8, perRow = cg.bytesPerRow
            let little = cg.bitmapInfo.contains(.byteOrder32Little)
            for y in 0..<cg.height { for x in 0..<cg.width {
                let o = y * perRow + x * perPixel
                // BGRA in a little-endian bitmap, RGBA otherwise; premultiplied either way.
                let (r, g, b, a) = little ? (bytes[o + 2], bytes[o + 1], bytes[o], bytes[o + 3]) : (bytes[o], bytes[o + 1], bytes[o + 2], bytes[o + 3])
                guard a > 200 else { continue }
                let colour = UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
                colour.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
                guard saturation > 0.35, brightness > 0.3 else { continue }
                let key = Int(hue * 12) % 12
                let old = buckets[key] ?? (0, 0, 0, 0)
                buckets[key] = (old.count + 1, old.r + CGFloat(r), old.g + CGFloat(g), old.b + CGFloat(b))
            } }
        }
        var found = buckets.values.sorted { $0.count > $1.count }.prefix(3).map {
            UIColor(red: $0.r / CGFloat($0.count) / 255, green: $0.g / CGFloat($0.count) / 255, blue: $0.b / CGFloat($0.count) / 255, alpha: 1)
        }
        if found.isEmpty { found = [.systemGray, .systemGray2] }
        palettes[emoji] = found
        return found
    }

    /// Confetti out of the chip: dots and short strips in the emoji's colours, thrown up and out, falling as they fade.
    fileprivate static func confetti(from chip: UIView, colours: [UIColor]) {
        guard let window = chip.window else { return }
        let centre = chip.convert(CGPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: window)
        let burst = CALayer()
        burst.frame = window.bounds
        window.layer.addSublayer(burst)
        let now = CACurrentMediaTime()
        let count = 16
        for k in 0..<count {
            let piece = CAShapeLayer()
            let strip = k % 3 == 0
            let size = strip ? CGSize(width: 2.4, height: 6) : CGSize(width: CGFloat.random(in: 3.2...4.6), height: 0)
            let rect = CGRect(x: -size.width / 2, y: -(strip ? size.height : size.width) / 2, width: size.width, height: strip ? size.height : size.width)
            piece.path = (strip ? UIBezierPath(roundedRect: rect, cornerRadius: 1.2) : UIBezierPath(ovalIn: rect)).cgPath
            piece.fillColor = colours[k % colours.count].cgColor
            piece.position = centre
            piece.opacity = 0
            burst.addSublayer(piece)
            // Mostly upwards and to the sides: the chip sits on the bubble's bottom edge.
            let angle = -CGFloat.pi / 2 + CGFloat.random(in: -1.35...1.35)
            let reach = CGFloat.random(in: 22...44)
            let peak = CGPoint(x: centre.x + cos(angle) * reach, y: centre.y + sin(angle) * reach)
            let end = CGPoint(x: peak.x + cos(angle) * 6, y: peak.y + CGFloat.random(in: 14...26))
            let way = UIBezierPath()
            way.move(to: CGPoint(x: centre.x + cos(angle) * chip.bounds.width * 0.3, y: centre.y + sin(angle) * chip.bounds.height * 0.3))
            way.addQuadCurve(to: end, controlPoint: CGPoint(x: peak.x, y: peak.y - 8))
            let move = CAKeyframeAnimation(keyPath: "position")
            move.path = way.cgPath
            move.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.15, 0.7, 0.4, 1)]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.6, 1]
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.toValue = CGFloat.random(in: -4...4)
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.fromValue = 1; shrink.toValue = 0.5
            let group = CAAnimationGroup()
            group.animations = [move, fade, spin, shrink]
            group.duration = CFTimeInterval.random(in: 0.45...0.62)
            group.beginTime = now + CFTimeInterval.random(in: 0...0.04)
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            piece.add(group, forKey: "confetti")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { burst.removeFromSuperlayer() }
    }
}

/// «печатает» followed by three dots running in a wave, as the chats tab's icon does, instead of a still «…».
final class TypingDotsView: UIView {
    static let size = CGSize(width: 15, height: 8)
    private let dots = (0..<3).map { _ in CALayer() }
    var color: UIColor = .secondaryLabel { didSet { applyColor() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for dot in dots { layer.addSublayer(dot) }
        applyColor()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { Self.size }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 3.4
        for (k, dot) in dots.enumerated() {
            dot.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            dot.cornerRadius = side / 2
            dot.position = CGPoint(x: side / 2 + CGFloat(k) * 5.5, y: bounds.height - side / 2 - 1)
        }
        restart()
    }
    override func didMoveToWindow() { super.didMoveToWindow(); restart() }
    override var isHidden: Bool { didSet { if isHidden != oldValue { restart() } } }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColor()
    }

    private func applyColor() {
        let resolved = color.resolvedColor(with: traitCollection).cgColor
        for dot in dots { dot.backgroundColor = resolved }
    }

    /// The dots run only while they are seen; with Reduce Motion they stand, half-bright but the first.
    private func restart() {
        for dot in dots { dot.removeAnimation(forKey: "wave") }
        guard window != nil, !isHidden else { return }
        guard !UIAccessibility.isReduceMotionEnabled else {
            for (k, dot) in dots.enumerated() { dot.opacity = k == 0 ? 1 : 0.5 }
            return
        }
        let period: CFTimeInterval = 1.1
        // One clock for the three, so a cell laid out again does not put them out of step.
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        for (k, dot) in dots.enumerated() {
            dot.opacity = 1
            let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
            rise.values = [0, -2.6, 0, 0]
            rise.keyTimes = [0, 0.18, 0.36, 1]
            let glow = CAKeyframeAnimation(keyPath: "opacity")
            glow.values = [0.4, 1, 0.4, 0.4]
            glow.keyTimes = [0, 0.18, 0.36, 1]
            let wave = CAAnimationGroup()
            wave.animations = [rise, glow]
            wave.duration = period
            wave.repeatCount = .infinity
            wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            wave.beginTime = now - now.truncatingRemainder(dividingBy: period) + Double(k) * 0.14
            wave.isRemovedOnCompletion = false
            dot.add(wave, forKey: "wave")
        }
    }
}

/// A removed message drawing back: its picture shrinks into the bottom corner of its bubble on its author's side
/// while the rows round it glide to their new places on the same curve and over the same time. The corner rides to
/// where the gap closes, so the row above the message comes down with the bubble's top edge, and nothing jumps when the
/// motion ends. One deleted elsewhere (its author, an admin, my other device) goes the same way, fading sooner.
@MainActor enum ChatRemovalMotion {
    static let duration: TimeInterval = 0.42
    /// Starts gently, as if taken hold of, and settles without a bounce.
    static var curve: UICubicTimingParameters {
        UICubicTimingParameters(controlPoint1: CGPoint(x: 0.35, y: 0), controlPoint2: CGPoint(x: 0.15, y: 1))
    }

    /// A row going, as it was seen: its picture, where it stood (in the host's coordinates) and the x of its corner
    /// in the picture.
    struct Leaving {
        let row: ChatRow
        let picture: UIView
        let frame: CGRect
        let cornerX: CGFloat
    }

    /// The list just before a change: the order of its rows, where those on screen stood, the rows going and whether
    /// I removed them myself.
    struct Before {
        let order: [ChatRow]
        let frames: [ChatRow: CGRect]
        let leaving: [Leaving]
        let mine: Bool
        /// How tall each row on screen was: one that grows is uncovered as the rows round it make room.
        var heights: [ChatRow: CGFloat] = [:]
        /// Nothing is leaving: a message came, or a bubble changed its height (`ChatListMotion`).
        var arrival = false
    }

    /// Draws `leaving` back over `host`, above `list`; `bottomY` is where its bottom edge ends up (the top of the row
    /// that came after it, now in its place).
    static func drawBack(_ leaving: Leaving, to bottomY: CGFloat, mine: Bool, in host: UIView, above list: UIView) {
        let picture = leaving.picture, frame = leaving.frame
        picture.isUserInteractionEnabled = false
        picture.layer.anchorPoint = CGPoint(x: leaving.cornerX / max(frame.width, 1), y: 1)
        picture.bounds = CGRect(origin: .zero, size: frame.size)
        picture.layer.position = CGPoint(x: frame.minX + leaving.cornerX, y: frame.maxY)
        host.insertSubview(picture, aboveSubview: list)
        // Scaled about its bottom corner and moved with it, its top edge keeps to the bottom of the row above.
        let end = CGAffineTransform(translationX: 0, y: bottomY - frame.maxY).scaledBy(x: 0.04, y: 0.04)
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: curve)
        animator.addAnimations { picture.transform = end }
        animator.addCompletion { _ in picture.removeFromSuperview() }
        // Mine stays whole while it is drawn in and goes out as it gets small; one taken from elsewhere fades sooner.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = mine ? [0, 0.45, 0.88] : [0, 0.05, 0.6]
        fade.duration = duration
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        picture.layer.add(fade, forKey: "fade")
        animator.startAnimation()
    }
}

/// The typing bubble going as the message it promised comes to its place: it fades where it is.
extension ChatRemovalMotion {
    static func giveWay(_ leaving: Leaving, in host: UIView, above list: UIView) {
        let picture = leaving.picture
        picture.isUserInteractionEnabled = false
        picture.frame = leaving.frame
        host.insertSubview(picture, aboveSubview: list)
        UIView.animate(withDuration: 0.16, delay: 0, options: .curveEaseOut) { picture.alpha = 0 } completion: { _ in picture.removeFromSuperview() }
    }
}

/// The list making room: a message that comes, a bubble that grows under a reaction or shrinks without it, a long
/// text unfolded. Whatever changes, every row on screen moves over the same time and on the same curve, so the list
/// reads as one sheet and never as rows jumping one by one. It answers a tap, so it leaves at once and settles
/// softly, without a bounce; a removal keeps its own gentler start (`ChatRemovalMotion`).
@MainActor enum ChatListMotion {
    static let duration: TimeInterval = 0.4
    private static let c1 = CGPoint(x: 0.22, y: 1), c2 = CGPoint(x: 0.36, y: 1)
    static var curve: UICubicTimingParameters { UICubicTimingParameters(controlPoint1: c1, controlPoint2: c2) }
    private static var layerCurve: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: Float(c1.x), Float(c1.y), Float(c2.x), Float(c2.y))
    }

    /// A row already standing in its new place is shown `offset` away from it, where it was seen, and comes home.
    /// The motion is added to whatever the row is still doing: a second message that comes while the list is
    /// rising for the first joins that rise instead of stopping it, so the speed never breaks.
    static func glide(_ view: UIView, from offset: CGPoint, duration: TimeInterval = duration, curve: CAMediaTimingFunction? = nil,
                      spring: ((String) -> CASpringAnimation)? = nil) {
        for (key, value) in [("position.x", offset.x), ("position.y", offset.y)] where abs(value) > 0.25 {
            // A spring when given (the list making room for words just sent, on the bubble's own), else the curve.
            let move: CABasicAnimation = spring?(key) ?? CABasicAnimation(keyPath: key)
            move.isAdditive = true
            move.fromValue = value
            move.toValue = 0
            if spring == nil {
                move.duration = duration
                move.timingFunction = curve ?? layerCurve
            }
            // No key: each change adds its own motion and none replaces another.
            view.layer.add(move, forKey: nil)
        }
    }

    /// A row that was not there comes out of the clear while it rises.
    static func appear(_ view: UIView) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer.add(fade, forKey: "appear")
    }

    /// A bubble grows a little out of its corner `point` (in the view's own coordinates), as the typing bubble does.
    static func comeOut(_ view: UIView, of point: CGPoint) {
        let scale: CGFloat = 0.8
        let dx = (point.x - view.bounds.midX) * (1 - scale), dy = (point.y - view.bounds.midY) * (1 - scale)
        let grow = CASpringAnimation(keyPath: "transform")
        grow.fromValue = CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), scale, scale, 1)
        grow.toValue = CATransform3DIdentity
        grow.mass = 1; grow.stiffness = 320; grow.damping = 27
        grow.duration = grow.settlingDuration
        view.layer.add(grow, forKey: "comeOut")
    }

    /// A picture that has just come from the network comes out of its placeholder, never in one frame. One already
    /// held is set directly: there is nothing to wait for and nothing to soften.
    static func develop(_ view: UIImageView, _ image: UIImage) {
        let empty = view.image == nil
        view.image = image
        guard empty, view.window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer.add(fade, forKey: "develop")
    }

    /// A jump across the history, further than the eye can follow: the list is already at its destination, and only
    /// one screen of the way is shown. What was on screen (`picture`, over the list) leaves towards where it stood,
    /// the destination comes in after it edge to edge, so the direction is read and the distance is not travelled:
    /// scrolled the whole way, thousands of points flew past in a blur and each row on the way was built for nothing.
    /// `distance` is signed: positive when the destination lies below.
    static func travel(_ list: UIView, leaving picture: UIView, distance: CGFloat, completion: @escaping () -> Void) {
        glide(list, from: CGPoint(x: 0, y: distance))
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: curve)
        animator.addAnimations { picture.transform = CGAffineTransform(translationX: 0, y: -distance) }
        animator.addCompletion { _ in picture.removeFromSuperview(); completion() }
        animator.startAnimation()
    }

    /// A row that grew downwards, already drawn at its new height: it is uncovered from the height it had, in step
    /// with the rows below it gliding away, so its new part never lies over them.
    static func uncover(_ view: UIView, from height: CGFloat, to size: CGSize) {
        let full = CGRect(origin: .zero, size: size)
        guard full.height > height + 0.5, height > 0 else { return }
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.anchorPoint = .zero
        // Wider than the row: what hangs over its sides (a swipe's arrow, a shadow) is not cut.
        mask.bounds = CGRect(x: 0, y: 0, width: full.width + 200, height: full.height + 40)
        mask.position = CGPoint(x: -100, y: 0)
        view.layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { if view.layer.mask === mask { view.layer.mask = nil } }
        let grow = CABasicAnimation(keyPath: "bounds.size.height")
        grow.fromValue = height
        grow.toValue = mask.bounds.height
        grow.duration = duration
        grow.timingFunction = layerCurve
        mask.add(grow, forKey: "uncover")
        CATransaction.commit()
    }
}

/// The mark of a notice: a confirmation draws a tick in a ring, a problem shakes its symbol, the rest pops in.
final class ToastMarkView: UIView {
    enum Kind { case done, problem, plain }

    static func kind(of symbol: String) -> Kind {
        if ["doc.on.doc", "square.and.arrow.down", "checkmark", "checkmark.circle", "link"].contains(symbol) { return .done }
        if symbol.hasPrefix("exclamationmark") || symbol.hasSuffix(".slash") { return .problem }
        return .plain
    }

    private let kind: Kind
    private let tint: UIColor
    private let symbol = UIImageView()
    private let ring = CAShapeLayer()
    private let tick = CAShapeLayer()

    init(symbol name: String, tint: UIColor) {
        kind = Self.kind(of: name)
        self.tint = tint
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        symbol.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        symbol.tintColor = tint
        symbol.contentMode = .center
        addSubview(symbol)
        for shape in [ring, tick] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            layer.addSublayer(shape)
        }
        ring.lineWidth = 1.8
        tick.lineWidth = 2.2
        // A confirmation shows its tick; the symbol of the action stays only when nothing moves.
        let moves = !UIAccessibility.isReduceMotionEnabled
        symbol.isHidden = kind == .done && moves
        ring.isHidden = kind != .done || !moves
        tick.isHidden = ring.isHidden
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        symbol.frame = bounds
        for shape in [ring, tick] { shape.strokeColor = tint.resolvedColor(with: traitCollection).cgColor }
        let side: CGFloat = 20
        let box = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        ring.frame = bounds; tick.frame = bounds
        ring.path = UIBezierPath(arcCenter: CGPoint(x: box.midX, y: box.midY), radius: side / 2, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        let check = UIBezierPath()
        check.move(to: CGPoint(x: box.minX + 5.6, y: box.midY + 0.4))
        check.addLine(to: CGPoint(x: box.minX + 8.8, y: box.midY + 3.6))
        check.addLine(to: CGPoint(x: box.maxX - 5, y: box.midY - 3.8))
        tick.path = check.cgPath
    }

    /// Called as the notice comes in.
    func play() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        layoutIfNeeded()
        switch kind {
        case .done:
            let now = CACurrentMediaTime()
            stroke(ring, duration: 0.3, at: now + 0.08)
            stroke(tick, duration: 0.2, at: now + 0.3)
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [1, 1.16, 0.97, 1]
            pop.keyTimes = [0, 0.4, 0.75, 1]
            pop.duration = 0.32
            pop.beginTime = now + 0.46
            layer.add(pop, forKey: "pop")
        case .problem:
            let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
            shake.values = [0, -4, 4, -3, 3, -1.5, 0]
            shake.duration = 0.45
            shake.beginTime = CACurrentMediaTime() + 0.12
            symbol.layer.add(shake, forKey: "shake")
        case .plain:
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [0.5, 1.14, 0.96, 1]
            pop.keyTimes = [0, 0.45, 0.75, 1]
            pop.duration = 0.4
            symbol.layer.add(pop, forKey: "pop")
        }
    }

    private func stroke(_ shape: CAShapeLayer, duration: CFTimeInterval, at time: CFTimeInterval) {
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0; draw.toValue = 1
        draw.duration = duration
        draw.beginTime = time
        draw.fillMode = .backwards
        draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        shape.add(draw, forKey: "draw")
    }
}
