import UIKit

/// The mark over a photo, a video or an album that does not come by itself: an arrow and
/// the size; on its way a cross and the share done. A tap loads, or stops.
final class MediaLoadPill: UIButton {
    enum Look: Equatable { case waiting(Int64), loading(Double) }
    private(set) var look: Look?
    /// The size of the text has changed: it needs another frame.
    var onResize: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        var configuration = UIButton.Configuration.plain()
        // Over a picture of any brightness, as the time is in its pill.
        configuration.background.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        configuration.imagePadding = 5
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 12)
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold))
            return attributes
        }
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium).applying(UIImage.SymbolConfiguration(weight: .bold))
        self.configuration = configuration
        // The bubble is one VoiceOver element, with an action for this (ChatMessageCell).
        isAccessibilityElement = false
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ next: Look?) {
        guard next != look else { return }
        look = next
        isHidden = next == nil
        switch next {
        case .waiting(let size)?:
            configuration?.image = UIImage(systemName: "arrow.down")
            configuration?.title = size > 0 ? Self.text(size) : nil
        case .loading(let share)?:
            configuration?.image = UIImage(systemName: "xmark")
            configuration?.title = share.formatted(.percent.precision(.fractionLength(0)).locale(AppLanguage.locale))
        case nil: break
        }
        superview?.setNeedsLayout()
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory else { return }
        // Its font is asked for anew only with its configuration.
        let current = configuration
        configuration = current
        onResize?()
    }
    static func text(_ size: Int64) -> String { StorageModel.text(size) }

    /// Small on the picture, it still takes a finger.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}
