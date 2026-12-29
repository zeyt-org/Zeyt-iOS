// Adapted from Oplexx Views/Chat/ChatDateCell.swift; upstream provenance: ../../../Upstream/manifest.json
import UIKit

final class ChatDateCell: UICollectionViewCell {
    static let reuseId = "ChatDateCell"
    static let cellHeight: CGFloat = 36

    private let label = UILabel()
    private let capsule: UIVisualEffectView = {
        let v: UIVisualEffectView
        if #available(iOS 26.0, *) {
            v = UIVisualEffectView(effect: UIGlassEffect())
        } else {
            v = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        }
        // Both iOS 26 glass and the pre-26 blur fallback need the host
        // layer to be rounded for the pill shape — the effect itself
        // doesn't infer a corner radius on its own.
        v.layer.cornerRadius = 12
        v.layer.cornerCurve = .continuous
        v.clipsToBounds = true
        return v
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        contentView.addSubview(capsule)

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        capsule.contentView.addSubview(label)
    }

    func configure(date: Date) {
        label.text = date.dateSeparator
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = label.sizeThatFits(CGSize(width: 300, height: 20))
        let capsuleWidth = size.width + 24
        let capsuleHeight: CGFloat = 24
        let x = (contentView.bounds.width - capsuleWidth) / 2
        capsule.frame = CGRect(x: x, y: 6, width: capsuleWidth, height: capsuleHeight)
        label.frame = CGRect(x: 12, y: 2, width: size.width, height: 20)
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        return layoutAttributes
    }
}
