import UIKit

/// What a list's search shows in place of its results: a line in the middle of the room between the header
/// and the keyboard. When nothing was found, the bird looking around (PairxAnimation.notFound) stands over the line while
/// that room holds both. As a table's background view it keeps out of the table's insets.
final class ChatSearchEmptyView: UIView {
    private let label = UILabel()
    private let bird = PairxAnimationView()
    private var wantsBird = false
    /// Pinned to the keyboard's top: the view lays itself out again as the keyboard moves.
    private let keyboardEdge = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .body); label.adjustsFontForContentSizeCategory = true
        label.textColor = .pairxMuted
        label.textAlignment = .center
        label.numberOfLines = 0
        bird.isHidden = true
        keyboardEdge.isHidden = true
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        for v in [bird, label, keyboardEdge] { addSubview(v) }
        NSLayoutConstraint.activate([
            keyboardEdge.leadingAnchor.constraint(equalTo: leadingAnchor), keyboardEdge.widthAnchor.constraint(equalToConstant: 0),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 0), keyboardEdge.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
        ])
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `text` in the middle (empty for none), with the bird over it when `nothingFound`.
    func show(_ text: String, nothingFound: Bool, dark: Bool) {
        // Each letter typed renders the list again: the same bird goes on from where it was.
        if nothingFound { bird.show(.notFound, dark: dark) }
        guard text != label.text || nothingFound != wantsBird else { return }
        label.text = text
        wantsBird = nothingFound
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var top = bounds.minY, bottom = bounds.maxY
        if let table = superview as? UIScrollView { top += table.adjustedContentInset.top; bottom -= table.adjustedContentInset.bottom }
        if keyboardEdge.frame.maxY > top { bottom = min(bottom, keyboardEdge.frame.maxY) }
        let size = label.sizeThatFits(CGSize(width: max(0, bounds.width - 64), height: .greatestFiniteMagnitude))
        let side = PairxAnimation.side
        let birdShown = wantsBird && !(label.text ?? "").isEmpty && bottom - top >= side + size.height
        let labelY = (top + bottom) / 2 - (size.height - (birdShown ? side : 0)) / 2
        label.frame = CGRect(x: (bounds.width - size.width) / 2, y: labelY, width: size.width, height: size.height)
        bird.frame = CGRect(x: (bounds.width - side) / 2, y: labelY - side, width: side, height: side)
        bird.isHidden = !birdShown
    }
}
