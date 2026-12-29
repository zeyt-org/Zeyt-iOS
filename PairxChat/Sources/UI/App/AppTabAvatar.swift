import SwiftUI

/// The profile tab shows my own avatar instead of a symbol; a ring of the accent marks it chosen.
/// A tab item takes only an image, so the avatar is drawn into one and kept until the photo, the name or the theme changes.
@MainActor final class AppTabAvatar {
    private var avatar: String?, name = "", dark = false, scale: CGFloat = 0, colors = -1, me = ""
    private var drawn: [Bool: UIImage] = [:]
    func image(avatar: String?, name: String, selected: Bool, dark: Bool, scale: CGFloat) -> UIImage {
        // The colour I chose (AvatarColors) redraws it as well.
        let colors = AvatarColors.shared.version
        // So does my id, known once the chat session has it: the initials take my chat colour then, as the profile's do.
        let me = OwnChatID.shared.id ?? ""
        if avatar != self.avatar || name != self.name || dark != self.dark || scale != self.scale || colors != self.colors || me != self.me {
            self.avatar = avatar; self.name = name; self.dark = dark; self.scale = scale; self.colors = colors; self.me = me; drawn = [:]; face = nil
        }
        if let image = drawn[selected] { return image }
        let accent = UIColor.pairxAccent.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        // 28 pt is the size of the other tabs' symbols; the chosen avatar shrinks inside the ring.
        let renderer = ImageRenderer(content: ZStack {
            if selected { Circle().strokeBorder(Color(uiColor: accent), lineWidth: 1.5) }
            PersonalAvatarImage(value: avatar, name: name, size: selected ? 21 : 26)
        }.frame(width: 28, height: 28).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = scale
        let image = (renderer.uiImage ?? UIImage()).withRenderingMode(.alwaysOriginal)
        drawn[selected] = image
        return image
    }

    /// The avatar as last drawn, for the tab's look once its play ends.
    func current(selected: Bool) -> UIImage? {
        scale == 0 ? nil : image(avatar: avatar, name: name, selected: selected, dark: dark, scale: scale)
    }

    private var face: UIImage?
    /// `t` from 0 to 1 of the choice of the tab (AppTabIcons): the avatar crouches, springs into the ring and settles at
    /// the chosen size while the ring draws itself round and flares once. The last frame is the chosen avatar.
    func frame(_ t: CGFloat) -> UIImage? {
        guard scale > 0 else { return nil }
        if face == nil {
            // The photo is decoded once: every frame only scales it.
            let renderer = ImageRenderer(content: PersonalAvatarImage(value: avatar, name: name, size: 28).environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = scale
            face = renderer.uiImage
        }
        guard let face else { return nil }
        let accent = UIColor.pairxAccent.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        let size = Self.curve([(0, 26), (0.16, 24.5), (0.4, 19.4), (0.6, 21.9), (0.78, 20.6), (1, 21)], t)
        let wide = Self.curve([(0, 1), (0.16, 1.1), (0.4, 0.93), (0.6, 1.04), (0.78, 0.98), (1, 1)], t)
        let tall = Self.curve([(0, 1), (0.16, 0.86), (0.4, 1.08), (0.6, 0.97), (0.78, 1.01), (1, 1)], t)
        let round = Self.curve([(0, 0), (0.12, 0), (0.6, 1), (1, 1)], t)
        let line = Self.curve([(0, 1.5), (0.55, 1.5), (0.68, 2.6), (0.85, 1.5), (1, 1.5)], t)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28), format: format).image { _ in
            if round > 0 {
                let ring = UIBezierPath(arcCenter: CGPoint(x: 14, y: 14), radius: 14 - line / 2, startAngle: -.pi / 2,
                                        endAngle: -.pi / 2 + 2 * .pi * round, clockwise: true)
                ring.lineWidth = line
                ring.lineCapStyle = .round
                accent.setStroke()
                ring.stroke()
            }
            // Squashed against its bottom, as if it landed.
            let width = size * wide, height = size * tall
            face.draw(in: CGRect(x: 14 - width / 2, y: 14 + size / 2 - height, width: width, height: height))
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Eased steps between (time, value) keys.
    private static func curve(_ keys: [(CGFloat, CGFloat)], _ t: CGFloat) -> CGFloat {
        guard let next = keys.firstIndex(where: { $0.0 >= t }), next > 0 else { return t <= 0 ? keys[0].1 : keys[keys.count - 1].1 }
        let (t0, v0) = keys[next - 1], (t1, v1) = keys[next]
        let x = (t - t0) / (t1 - t0)
        return v0 + (v1 - v0) * x * x * (3 - 2 * x)
    }
}
