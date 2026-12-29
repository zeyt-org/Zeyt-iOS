import UIKit

/// The mark of «Заметки», the chat with oneself (in place of Telegram's bookmark): a page
/// with a folded corner, two lines of text and a star. Drawn from the owner's 512×512 SVG without its circle, so that
/// the circle under it keeps the theme's colours («тон в тон», UIAvatarView.systemTone). Shared with the share
/// extension (project.yml).
enum NotesGlyph {
    private static var cache: [CGFloat: UIImage] = [:]

    /// The mark on a transparent square `side` points wide, placed as on the drawing's circle of the same size: a
    /// template image, tinted by the view that shows it.
    static func image(side: CGFloat) -> UIImage {
        if let image = cache[side] { return image }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let cg = context.cgContext
            cg.scaleBy(x: side / 512, y: side / 512)
            UIColor.black.setStroke()
            UIColor.black.setFill()

            // The page, its corners rounded but the folded one.
            let page = UIBezierPath()
            page.move(to: CGPoint(x: 192, y: 128))
            page.addLine(to: CGPoint(x: 288, y: 128))
            page.addLine(to: CGPoint(x: 348, y: 188))
            page.addLine(to: CGPoint(x: 348, y: 360))
            page.addArc(withCenter: CGPoint(x: 324, y: 360), radius: 24, startAngle: 0, endAngle: .pi / 2, clockwise: true)
            page.addLine(to: CGPoint(x: 192, y: 384))
            page.addArc(withCenter: CGPoint(x: 192, y: 360), radius: 24, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
            page.addLine(to: CGPoint(x: 168, y: 152))
            page.addArc(withCenter: CGPoint(x: 192, y: 152), radius: 24, startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
            page.close()
            page.lineWidth = 22
            page.lineJoinStyle = .round
            page.stroke()

            // The fold.
            let fold = UIBezierPath()
            fold.move(to: CGPoint(x: 282, y: 128))
            fold.addLine(to: CGPoint(x: 282, y: 172))
            fold.addArc(withCenter: CGPoint(x: 302, y: 172), radius: 20, startAngle: .pi, endAngle: .pi / 2, clockwise: false)
            fold.addLine(to: CGPoint(x: 348, y: 192))
            fold.close()
            fold.fill()

            // Two lines of text.
            for (from, to) in [(CGPoint(x: 208, y: 224), CGPoint(x: 296, y: 224)), (CGPoint(x: 208, y: 268), CGPoint(x: 256, y: 268))] {
                let line = UIBezierPath()
                line.move(to: from)
                line.addLine(to: to)
                line.lineWidth = 22
                line.lineCapStyle = .round
                line.stroke()
            }

            // The star.
            let points: [(CGFloat, CGFloat)] = [(294, 282), (306, 307), (333, 310), (313, 329), (318, 356),
                                                 (294, 343), (270, 356), (275, 329), (255, 310), (282, 307)]
            let star = UIBezierPath()
            star.move(to: CGPoint(x: points[0].0, y: points[0].1))
            for point in points.dropFirst() { star.addLine(to: CGPoint(x: point.0, y: point.1)) }
            star.close()
            star.lineWidth = 6
            star.lineJoinStyle = .round
            star.fill()
            star.stroke()
        }.withRenderingMode(.alwaysTemplate)
        cache[side] = image
        return image
    }
}
