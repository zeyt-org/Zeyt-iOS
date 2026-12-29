import Lottie
import UIKit

/// Draws the drawing, the text and the stickers of a MediaOverlay: on the editor's screen and into the photo or video
/// sent, by the same code, so what is sent is what was seen. Safe off the main thread (sticker pictures are made on it
/// beforehand, MediaStickerStills).
enum MediaOverlayRenderer {
    /// The overlay drawn at `output` pixels over a picture of an upright original of `size` edited as `edit`; nil when
    /// nothing is drawn.
    static func image(_ edit: MediaEdit, original size: CGSize, output: CGSize) -> CGImage? {
        guard !edit.overlay.isEmpty, output.width >= 1, output.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let frame = edit.turnedSize(size)
        let t = MediaEditRendering.overlayTransform(size, edit: edit, output: output)
        // The whole frame's place in the picture sent: the crop is a window onto it.
        let frameRect = CGRect(origin: .zero, size: frame).applying(t)
        return UIGraphicsImageRenderer(size: output, format: format).image { context in
            draw(edit.overlay, in: context.cgContext, frame: frameRect)
        }.cgImage
    }

    /// Everything in order: the strokes on a layer of their own (so the eraser wipes only them), then the entities.
    static func draw(_ overlay: MediaOverlay, in context: CGContext, frame: CGRect, skipping hidden: Set<UUID> = []) {
        drawStrokes(overlay.strokes, in: context, frame: frame)
        for entity in overlay.entities where !hidden.contains(entity.id) { drawEntity(entity, in: context, frame: frame) }
    }

    static func drawStrokes(_ strokes: [MediaStroke], in context: CGContext, frame: CGRect) {
        guard !strokes.isEmpty else { return }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for stroke in strokes { drawStroke(stroke, in: context, frame: frame) }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// The side widths and sizes are counted from.
    static func unit(_ frame: CGRect) -> CGFloat { min(frame.width, frame.height) }

    static func point(_ p: CGPoint, _ frame: CGRect) -> CGPoint { CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height) }

    /// The finger's path smoothed through the middles of its steps.
    static func path(_ stroke: MediaStroke, frame: CGRect) -> CGPath {
        let path = CGMutablePath()
        let points = stroke.points.map { point($0, frame) }
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)); return path }
        for index in 1..<points.count {
            let mid = CGPoint(x: (points[index - 1].x + points[index].x) / 2, y: (points[index - 1].y + points[index].y) / 2)
            path.addQuadCurve(to: mid, control: points[index - 1])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    static func drawStroke(_ stroke: MediaStroke, in context: CGContext, frame: CGRect) {
        let width = CGFloat(stroke.width) * unit(frame)
        let colour = uiColor(stroke.color)
        let line = path(stroke, frame: frame)
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch stroke.tool {
        case .pen, .arrow:
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.addPath(line)
            if let head = stroke.arrowHead(frame: frame.size) {
                let shift = CGAffineTransform(translationX: frame.minX, y: frame.minY)
                context.move(to: head.0.applying(shift)); context.addLine(to: head.1.applying(shift)); context.addLine(to: head.2.applying(shift))
            }
            context.strokePath()
        case .marker:
            // A broad translucent line, drawn whole so that where it crosses itself it does not darken.
            context.setAlpha(0.5)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setLineCap(.square)
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width * 2)
            context.addPath(line)
            context.strokePath()
            context.endTransparencyLayer()
        case .neon:
            // A glow of the colour and a white-hot core.
            context.setShadow(offset: .zero, blur: width * 2.2, color: colour.cgColor)
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.addPath(line)
            context.strokePath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
            context.setLineWidth(max(1, width * 0.38))
            context.addPath(line)
            context.strokePath()
        case .eraser:
            context.setBlendMode(.clear)
            context.setLineWidth(width * 2)
            context.addPath(line)
            context.strokePath()
        }
        context.restoreGState()
    }

    // MARK: Entities

    static func uiColor(_ c: MediaColor) -> UIColor { UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a) }

    static func font(_ size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .bold)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    /// The entity's own size (unturned) in a frame of `frame`.
    static func size(_ entity: MediaEntity, frame: CGRect) -> CGSize {
        let height = CGFloat(entity.size) * unit(frame)
        switch entity.kind {
        case .text(let text, let style):
            let bounds = textBounds(text, font: font(height * 0.8))
            let pad = style == .filled ? height * 0.32 : height * 0.12
            return CGSize(width: bounds.width + pad * 2, height: bounds.height + pad * 2)
        case .emoji, .sticker:
            return CGSize(width: height * 2.2, height: height * 2.2)
        }
    }

    static func textBounds(_ text: String, font: UIFont) -> CGSize {
        let shown = text.isEmpty ? " " : text
        let rect = (shown as NSString).boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                                    options: [.usesLineFragmentOrigin], attributes: [.font: font, .paragraphStyle: centred], context: nil)
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    private static let centred: NSParagraphStyle = {
        let style = NSMutableParagraphStyle(); style.alignment = .center; return style
    }()

    static func drawEntity(_ entity: MediaEntity, in context: CGContext, frame: CGRect) {
        let box = size(entity, frame: frame)
        let centre = point(entity.center, frame)
        context.saveGState()
        context.translateBy(x: centre.x, y: centre.y)
        context.rotate(by: CGFloat(entity.rotation))
        drawContent(entity, in: context, rect: CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height), frame: frame)
        context.restoreGState()
    }

    /// The entity unturned inside `rect` (its own size).
    static func drawContent(_ entity: MediaEntity, in context: CGContext, rect: CGRect, frame: CGRect) {
        let height = CGFloat(entity.size) * unit(frame)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        switch entity.kind {
        case .text(let text, let style):
            let font = font(height * 0.8)
            let colour = uiColor(entity.color)
            let bounds = textBounds(text, font: font)
            let textRect = CGRect(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2, width: bounds.width, height: bounds.height)
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: centred]
            switch style {
            case .plain:
                attributes[.foregroundColor] = colour
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.35)
                shadow.shadowBlurRadius = height * 0.12
                attributes[.shadow] = shadow
            case .filled:
                colour.setFill(); UIBezierPath(roundedRect: rect, cornerRadius: height * 0.3).fill()
                attributes[.foregroundColor] = entity.color.isLight ? UIColor.black : UIColor.white
            case .outlined:
                // White letters ringed in the colour; white ringed in black.
                let ring = entity.color.isLight && entity.color.r > 0.95 && entity.color.g > 0.95 && entity.color.b > 0.95 ? UIColor.black : colour
                let outline = attributes.merging([.strokeColor: ring, .strokeWidth: 16, .foregroundColor: ring]) { $1 }
                (text as NSString).draw(with: textRect, options: .usesLineFragmentOrigin, attributes: outline, context: nil)
                attributes[.foregroundColor] = UIColor.white
            }
            (text as NSString).draw(with: textRect, options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
        case .emoji(let emoji):
            let font = UIFont.systemFont(ofSize: height * 1.7)
            let bounds = textBounds(emoji, font: font)
            (emoji as NSString).draw(with: CGRect(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2, width: bounds.width, height: bounds.height),
                                     options: .usesLineFragmentOrigin, attributes: [.font: font, .paragraphStyle: centred], context: nil)
        case .sticker(let set, let name):
            if let image = MediaStickerStills.image(set: set, name: name) {
                let side = min(rect.width, rect.height)
                image.draw(in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
            }
        }
    }

    /// The point is on the entity (in its turned shape, with some room for a finger).
    static func hit(_ entity: MediaEntity, at location: CGPoint, frame: CGRect, slop: CGFloat = 12) -> Bool {
        let centre = point(entity.center, frame)
        let box = size(entity, frame: frame)
        let local = CGPoint(x: location.x - centre.x, y: location.y - centre.y).applying(CGAffineTransform(rotationAngle: -CGFloat(entity.rotation)))
        return abs(local.x) <= box.width / 2 + slop && abs(local.y) <= box.height / 2 + slop
    }
}

/// Still pictures of stickers for the overlay, made on the main thread when a sticker is placed and read from anywhere
/// when the picture is drawn: a carried sticker is a Lottie animation, drawn at its middle frame.
enum MediaStickerStills {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stills: [String: UIImage] = [:]

    static func image(set: String, name: String) -> UIImage? {
        lock.lock(); defer { lock.unlock() }
        return stills[set + "/" + name]
    }

    private static func store(_ picture: UIImage, key: String) {
        lock.lock(); defer { lock.unlock() }
        stills[key] = picture
    }

    @MainActor static func prepare(_ sticker: StickerRef) async -> Bool {
        if image(set: sticker.set, name: sticker.name) != nil { return true }
        var picture: UIImage?
        if let url = StickerCatalog.animation(sticker), let animation = LottieAnimation.filepath(url.path) {
            let view = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
            view.frame = CGRect(x: 0, y: 0, width: 512, height: 512)
            view.contentMode = .scaleAspectFit
            view.currentFrame = (animation.startFrame + animation.endFrame) / 2
            view.forceDisplayUpdate()
            view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
            picture = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { view.layer.render(in: $0.cgContext) }
        } else {
            picture = await StickerImages.image(sticker)
        }
        guard let picture else { return false }
        store(picture, key: sticker.set + "/" + sticker.name)
        return true
    }
}

/// Renders an item as edited, with its drawing: the pictures of the review screen and what a photo becomes when sent.
enum MediaPickRender {
    /// A photo file edited, its long edge at most `longEdge`.
    static func photo(_ url: URL, edit: MediaEdit, longEdge: Int, bound: Int = 4096) -> CGImage? {
        guard let base = MediaEditRendering.decode(url, maxEdge: MediaEditRendering.decodeEdge(for: edit, longEdge: longEdge, bound: bound)) else { return nil }
        return picture(base, edit: edit, longEdge: longEdge)
    }

    /// An upright picture edited, with the overlay drawn at the size it comes out.
    static func picture(_ base: CGImage, edit: MediaEdit, longEdge: Int) -> CGImage? {
        let size = CGSize(width: base.width, height: base.height)
        let output = MediaEditRendering.outputSize(size, edit: edit, longEdge: longEdge)
        let overlay = MediaOverlayRenderer.image(edit, original: size, output: output)
        return MediaEditRendering.render(base, edit: edit, longEdge: longEdge, overlay: overlay)
    }

    /// The drawing for a video of upright `size` sent with its long edge at most `longEdge`.
    static func videoOverlay(_ edit: MediaEdit, size: CGSize, longEdge: Int = 1920) -> CGImage? {
        var output = MediaEditRendering.outputSize(size, edit: edit, longEdge: longEdge)
        output = CGSize(width: max(2, (output.width / 2).rounded() * 2), height: max(2, (output.height / 2).rounded() * 2))
        return MediaOverlayRenderer.image(edit, original: size, output: output)
    }
}
