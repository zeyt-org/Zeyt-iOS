import UIKit

/// Co-authors in the text: a caret in their colour, their selection under a 25 % wash of it, the
/// name over the caret for 2 s after they move, then a dot. It never takes a touch and VoiceOver does not read it: the
/// people are in the header's «Сейчас в документе».
@MainActor final class DocCursorsView: UIView {
    weak var editor: DocEditorView?
    private var layers: [String: PersonLayers] = [:]
    private var fadeTimer: Timer?

    private final class PersonLayers {
        let caret = CALayer()
        let dot = CALayer()
        let selection = CAShapeLayer()
        let label = UILabel()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Where everyone is now: after their move, a change of the text or of its layout.
    func refresh() {
        guard let editor else { return }
        let presences = editor.store.showsCursors ? editor.store.coauthors : []
        let alive = Set(presences.map(\.id))
        for (id, person) in layers where !alive.contains(id) {
            person.caret.removeFromSuperlayer(); person.dot.removeFromSuperlayer(); person.selection.removeFromSuperlayer(); person.label.removeFromSuperview()
            layers[id] = nil
        }
        superview?.bringSubviewToFront(self)
        let text = editor.textView
        frame = CGRect(x: 0, y: 0, width: text.bounds.width, height: max(text.contentSize.height, text.bounds.height))
        let animate = !UIAccessibility.isReduceMotionEnabled
        CATransaction.begin()
        CATransaction.setAnimationDuration(animate ? 0.1 : 0)
        CATransaction.setDisableActions(!animate)
        for presence in presences { place(presence, in: editor) }
        CATransaction.commit()
        scheduleFade()
    }

    private func place(_ presence: DocCoauthor, in editor: DocEditorView) {
        let person = layers[presence.id] ?? {
            let new = PersonLayers()
            layer.addSublayer(new.selection)
            layer.addSublayer(new.caret)
            layer.addSublayer(new.dot)
            new.label.font = .preferredFont(forTextStyle: .caption2).docSemibold
            new.label.adjustsFontForContentSizeCategory = true
            new.label.layer.cornerRadius = 5
            new.label.layer.masksToBounds = true
            new.label.textAlignment = .center
            addSubview(new.label)
            layers[presence.id] = new
            return new
        }()
        let color = DocTextStyle.personColor(presence.seed).resolvedColor(with: traitCollection)
        person.caret.backgroundColor = color.cgColor
        person.dot.backgroundColor = color.cgColor
        person.selection.fillColor = color.withAlphaComponent(0.25).cgColor
        person.label.backgroundColor = color
        // The name on the caret's own colour: the page's colour on it reads in both themes (palette rule).
        person.label.textColor = .appBackground
        person.label.text = " \(presence.name) "

        guard let caret = presence.caret, let h = editor.model.resolve(cursor: caret),
              let a = presence.anchor.flatMap({ editor.model.resolve(cursor: $0) }) ?? Optional(h),
              let caretRect = rect(at: Int(h), editor: editor) else {
            [person.caret, person.dot, person.selection].forEach { $0.isHidden = true }
            person.label.isHidden = true
            return
        }
        // A selection is a wash of the person's colour with their name at its end — no caret bar, no knob that would
        // look like the system's own handles (UX review 1, п. 2). A caret is a bar with the name for 2 s, then a dot.
        let selecting = a != h
        person.selection.isHidden = !selecting
        person.caret.isHidden = selecting
        person.caret.frame = CGRect(x: caretRect.minX - 1, y: caretRect.minY, width: 2, height: caretRect.height)
        person.dot.frame = CGRect(x: caretRect.minX - 3, y: caretRect.minY - 4, width: 6, height: 6)
        person.dot.cornerRadius = 3
        let path = UIBezierPath()
        for r in rects(from: Int(min(a, h)), to: Int(max(a, h)), editor: editor) { path.append(UIBezierPath(roundedRect: r, cornerRadius: 2)) }
        person.selection.path = path.cgPath

        // The name never covers a letter (UX review 1, п. 1): over the caret's line where the gap or the line above
        // leaves room, under it when the header is in the way; otherwise a caret keeps only its dot, and a selection
        // shows the initial in the margin beside its line.
        let wanted = selecting || Date().timeIntervalSince(presence.moved) < 2
        person.label.text = " \(presence.name) "
        let size = person.label.intrinsicContentSize
        let x = min(max(caretRect.minX - 1, 2), bounds.width - size.width - 2)
        let above = CGRect(x: x, y: caretRect.minY - size.height - 1, width: size.width, height: size.height)
        let below = CGRect(x: x, y: caretRect.maxY + 1, width: size.width, height: size.height)
        let top = editor.textView.contentOffset.y + editor.textView.adjustedContentInset.top
        let candidates = above.minY >= top ? [above, below] : [below]
        var place = candidates.first { $0.minY >= top && !coversText($0, editor: editor) }
        if place == nil, selecting {
            person.label.text = String(presence.name.prefix(1))
            let side = max(person.label.intrinsicContentSize.width + 4, person.label.intrinsicContentSize.height)
            place = CGRect(x: 1, y: caretRect.midY - person.label.intrinsicContentSize.height / 2, width: side,
                           height: person.label.intrinsicContentSize.height)
        }
        if let place { person.label.frame = place }
        let showsLabel = wanted && place != nil
        person.label.isHidden = false
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2) {
            person.label.alpha = showsLabel ? 1 : 0
        }
        person.dot.isHidden = selecting
        person.dot.opacity = showsLabel ? 0 : 1
    }

    /// Whether a rectangle of this view (the text view's content) touches the glyphs of a line or an object.
    private func coversText(_ rect: CGRect, editor: DocEditorView) -> Bool {
        guard let tlm = editor.textView.textLayoutManager else { return true }
        let inset = editor.textView.textContainerInset
        var y = rect.minY
        var seen = Set<ObjectIdentifier>()
        while y <= rect.maxY {
            if let fragment = tlm.textLayoutFragment(for: CGPoint(x: 0, y: y - inset.top)), seen.insert(ObjectIdentifier(fragment)).inserted {
                let origin = fragment.layoutFragmentFrame.origin
                if fragment.textLineFragments.isEmpty || fragment.textAttachmentViewProviders.isEmpty == false {
                    // An object (table, picture, divider) takes its whole frame.
                    if fragment.layoutFragmentFrame.offsetBy(dx: inset.left, dy: inset.top).intersects(rect) { return true }
                }
                for line in fragment.textLineFragments {
                    // The line's own box (its glyphs' width); the space a paragraph leaves after itself is free.
                    let bounds = line.typographicBounds
                    let glyphs = CGRect(x: origin.x + inset.left + bounds.minX, y: origin.y + inset.top + bounds.minY,
                                        width: bounds.width, height: bounds.height)
                    if glyphs.intersects(rect) { return true }
                }
            }
            y += 3
        }
        return false
    }

    /// The names fade 2 s after the last move.
    private func scheduleFade() {
        fadeTimer?.invalidate()
        guard let editor, let last = editor.store.coauthors.map(\.moved).max() else { return }
        let wait = 2 - Date().timeIntervalSince(last)
        guard wait > 0 else { return }
        fadeTimer = Timer.scheduledTimer(withTimeInterval: wait + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: - Geometry from TextKit 2

    private func textRange(_ from: Int, _ to: Int, editor: DocEditorView) -> NSTextRange? {
        guard let tcs = editor.textView.textLayoutManager?.textContentManager,
              let start = tcs.location(tcs.documentRange.location, offsetBy: from),
              let end = tcs.location(start, offsetBy: to - from) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    private func rect(at offset: Int, editor: DocEditorView) -> CGRect? {
        guard let tlm = editor.textView.textLayoutManager, let range = textRange(offset, offset, editor: editor) else { return nil }
        var found: CGRect?
        tlm.enumerateTextSegments(in: range, type: .selection, options: .rangeNotRequired) { _, frame, _, _ in
            found = frame
            return false
        }
        guard var r = found else { return nil }
        let inset = editor.textView.textContainerInset
        r.origin.x += inset.left; r.origin.y += inset.top
        if r.height < 2 { r.size.height = UIFont.preferredFont(forTextStyle: .body).lineHeight }
        return r
    }

    private func rects(from: Int, to: Int, editor: DocEditorView) -> [CGRect] {
        guard to > from, let tlm = editor.textView.textLayoutManager, let range = textRange(from, to, editor: editor) else { return [] }
        var out: [CGRect] = []
        let inset = editor.textView.textContainerInset
        tlm.enumerateTextSegments(in: range, type: .selection, options: .rangeNotRequired) { _, frame, _, _ in
            out.append(frame.offsetBy(dx: inset.left, dy: inset.top))
            return true
        }
        return out
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { refresh() }
    }
}

private extension UIFont {
    var docSemibold: UIFont {
        UIFont(descriptor: fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]]), size: pointSize)
    }
}
