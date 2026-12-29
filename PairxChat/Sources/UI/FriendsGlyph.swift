import SwiftUI
import UIKit

/// Pairx's mark of friends, in place of the system `person.2`: a person in front, a
/// second one half hidden behind. Drawn from the owner's 24×24 SVG; a template image, so it takes the colour of the
/// place it stands in, as a symbol does (his «currentColor» variant). Only where friends are meant: group members,
/// roles and call participants keep the system symbol.
enum FriendsGlyph {
    private static var cache: [CGFloat: UIImage] = [:]

    /// The mark filling a square `side` points wide (the drawing's 24 pt box).
    static func image(side: CGFloat) -> UIImage {
        if let image = cache[side] { return image }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            context.cgContext.scaleBy(x: side / 24, y: side / 24)
            UIColor.black.setFill()

            // The person in front: the head, then the shoulders.
            UIBezierPath(ovalIn: CGRect(x: 5, y: 3.5, width: 8, height: 8)).fill()
            let body = UIBezierPath()
            body.move(to: CGPoint(x: 2, y: 18.5))
            body.addCurve(to: CGPoint(x: 9, y: 13), controlPoint1: CGPoint(x: 2, y: 15.2), controlPoint2: CGPoint(x: 5.1, y: 13))
            body.addCurve(to: CGPoint(x: 16, y: 18.5), controlPoint1: CGPoint(x: 12.9, y: 13), controlPoint2: CGPoint(x: 16, y: 15.2))
            body.addCurve(to: CGPoint(x: 14, y: 20.5), controlPoint1: CGPoint(x: 16, y: 19.6), controlPoint2: CGPoint(x: 15.1, y: 20.5))
            body.addLine(to: CGPoint(x: 4, y: 20.5))
            body.addCurve(to: CGPoint(x: 2, y: 18.5), controlPoint1: CGPoint(x: 2.9, y: 20.5), controlPoint2: CGPoint(x: 2, y: 19.6))
            body.close()
            body.fill()

            // The head behind: «A 3.2 … 1 1» round the far side, back along «A 5.5 … 0 0» past the front head.
            let top = CGPoint(x: 14.3, y: 4.8), bottom = CGPoint(x: 14.3, y: 10.2)
            let outer = CGPoint(x: 14.3 + (3.2 * 3.2 - 2.7 * 2.7).squareRoot(), y: 7.5)
            let inner = CGPoint(x: 14.3 - (5.5 * 5.5 - 2.7 * 2.7).squareRoot(), y: 7.5)
            let head = UIBezierPath()
            head.move(to: top)
            head.addArc(withCenter: outer, radius: 3.2, startAngle: atan2(top.y - outer.y, top.x - outer.x),
                        endAngle: atan2(bottom.y - outer.y, bottom.x - outer.x), clockwise: true)
            head.addArc(withCenter: inner, radius: 5.5, startAngle: atan2(bottom.y - inner.y, bottom.x - inner.x),
                        endAngle: atan2(top.y - inner.y, top.x - inner.x), clockwise: false)
            head.close()
            head.fill()

            // The shoulders behind.
            let back = UIBezierPath()
            back.move(to: CGPoint(x: 16.2, y: 12.6))
            back.addCurve(to: CGPoint(x: 22, y: 18), controlPoint1: CGPoint(x: 19.5, y: 13.1), controlPoint2: CGPoint(x: 22, y: 15.1))
            back.addCurve(to: CGPoint(x: 20, y: 20), controlPoint1: CGPoint(x: 22, y: 19.1), controlPoint2: CGPoint(x: 21.1, y: 20))
            back.addLine(to: CGPoint(x: 17.5, y: 20))
            back.addCurve(to: CGPoint(x: 18, y: 18), controlPoint1: CGPoint(x: 17.8, y: 19.4), controlPoint2: CGPoint(x: 18, y: 18.7))
            back.addCurve(to: CGPoint(x: 15.4, y: 12.6), controlPoint1: CGPoint(x: 18, y: 15.7), controlPoint2: CGPoint(x: 17.1, y: 13.9))
            back.addCurve(to: CGPoint(x: 16.2, y: 12.6), controlPoint1: CGPoint(x: 15.7, y: 12.6), controlPoint2: CGPoint(x: 15.9, y: 12.6))
            back.close()
            back.fill()
        }.withRenderingMode(.alwaysTemplate)
        cache[side] = image
        return image
    }

    /// For SwiftUI: the mark as a template image `side` points wide, coloured by `foregroundStyle`.
    static func view(side: CGFloat) -> some View {
        Image(uiImage: image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
    }
}
