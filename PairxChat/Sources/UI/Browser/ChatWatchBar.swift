import Combine
import UIKit

/// Floating glass bar under the chat header when a Watch Together room is active in the open conversation. Matches `ChatCallBar` styling on iOS 26 and earlier.
final class ChatWatchBar: UIView {
    static let height: CGFloat = 52

    var onTap: (() -> Void)?
    /// Out of the room. Offered only to a person who is in it.
    var onClose: (() -> Void)?

    private let button = UIButton(configuration: .plain())
    private let action = UIButton(configuration: .plain())
    private let close = UIButton(configuration: .plain())
    private var actionToEdge: NSLayoutConstraint?
    private var actionToClose: NSLayoutConstraint?
    private var roomChanges: AnyCancellable?
    private var shownSubtitle = ""
    private var lastConfig: (hostName: String, viewersCount: Int, isJoined: Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Bar height is fixed (52 pt) above the chat, so cap Dynamic Type growth to keep title, subtitle, and pill legible.
        maximumContentSizeCategory = .extraExtraLarge
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else {
            config = .filled()
            config.baseBackgroundColor = .pairxSurface
        }
        config.cornerStyle = .capsule
        config.image = UIImage(
            systemName: "person.2.wave.2.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        config.imagePlacement = .leading
        config.imagePadding = 8
        config.titleAlignment = .leading
        config.titlePadding = 1
        config.titleLineBreakMode = .byTruncatingTail
        config.subtitleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 150)
        config.baseForegroundColor = .label
        button.configuration = config
        button.contentHorizontalAlignment = .leading
        button.tintColor = .pairxAccent
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)

        var actionConfig = PairxGlass.prominent(tint: .pairxAccentFill)
        actionConfig.cornerStyle = .capsule
        actionConfig.baseForegroundColor = .pairxOnAccentFill
        actionConfig.titleLineBreakMode = .byTruncatingTail
        actionConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        action.configuration = actionConfig
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        action.addTarget(self, action: #selector(tapped), for: .touchUpInside)

        var closeConfig = UIButton.Configuration.plain()
        closeConfig.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        closeConfig.baseForegroundColor = .secondaryLabel
        closeConfig.contentInsets = .zero
        close.configuration = closeConfig
        close.accessibilityLabel = Strings.Browser.watchExit
        close.isHidden = true
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        for v in [button, action, close] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let toEdge = action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        actionToEdge = toEdge
        actionToClose = action.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -2)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            action.centerYAnchor.constraint(equalTo: centerYAnchor),
            action.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            action.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
            toEdge,
            action.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.45),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
        ])
        // Two things to do, two elements: the room itself (the pill repeats it) and the way out.
        accessibilityElements = [button, close]
        // The sentence of a joined room also changes without the chat hearing of it (its page has loaded).
        roomChanges = BrowserRuntime.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.followHeadline() }
            }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Reserve the exact trailing width of the Dynamic Type action pill (and the close button) so title/subtitle never
        // overlap them.
        let afterAction: CGFloat = close.isHidden ? 16 : 58
        let neededTrailing = action.bounds.width > 0 ? ceil(action.bounds.width) + afterAction : 150
        if var config = button.configuration, abs(config.contentInsets.trailing - neededTrailing) > 1 {
            config.contentInsets.trailing = neededTrailing
            button.configuration = config
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory,
           let last = lastConfig {
            configure(hostName: last.hostName, viewersCount: last.viewersCount, isJoined: last.isJoined)
        }
    }

    func configure(hostName: String, viewersCount: Int, isJoined: Bool) {
        lastConfig = (hostName, viewersCount, isJoined)
        guard var config = button.configuration else { return }
        var title = AttributedString(Strings.Browser.watchRoomTitle)
        title.font = .preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).withWeight(.semibold)
        config.attributedTitle = title

        close.isHidden = !isJoined
        if isJoined {
            actionToEdge?.isActive = false
            actionToClose?.isActive = true
        } else {
            actionToClose?.isActive = false
            actionToEdge?.isActive = true
        }
        // With two buttons and large text the words need the room the picture takes.
        config.image = isJoined && traitCollection.preferredContentSizeCategory > .large ? nil : UIImage(
            systemName: "person.2.wave.2.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )

        let subtitleText: String
        if isJoined {
            subtitleText = BrowserRuntime.shared.watchHeadline
        } else if !hostName.isEmpty {
            subtitleText = Strings.Browser.watchBarSubtitle(hostName, max(viewersCount, 1))
        } else {
            subtitleText = Strings.Browser.watchViewersCount(max(viewersCount, 1))
        }
        var subtitle = AttributedString(subtitleText)
        subtitle.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        subtitle.foregroundColor = .secondaryLabel
        config.attributedSubtitle = subtitle
        button.configuration = config

        if var actionConfig = action.configuration {
            var label = AttributedString(isJoined ? Strings.Browser.watchOpen : Strings.Browser.watchJoin)
            label.font = .preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).withWeight(.semibold)
            actionConfig.attributedTitle = label
            action.configuration = actionConfig
        }

        shownSubtitle = subtitleText
        button.accessibilityLabel = "\(Strings.Browser.watchRoomTitle), \(subtitleText)"
        button.accessibilityHint = isJoined ? Strings.Browser.watchOpen : Strings.Browser.watchJoin
        setNeedsLayout()
    }

    private func followHeadline() {
        guard !isHidden, let last = lastConfig, last.isJoined,
              BrowserRuntime.shared.watch.phase.isActive, BrowserRuntime.shared.watchHeadline != shownSubtitle
        else { return }
        configure(hostName: last.hostName, viewersCount: last.viewersCount, isJoined: true)
    }

    @objc private func tapped() {
        onTap?()
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
