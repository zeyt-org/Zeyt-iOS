import UIKit

/// Bottom action bar shown inside a pending incoming message request chat in place of the composer.
/// Lets the recipient accept, delete, or block the sender without sending typing or read receipts.
final class MessageRequestBar: UIView {
    var onAccept: (() -> Void)?
    var onDelete: (() -> Void)?
    var onBlock: (() -> Void)?

    private let separator = UIView()
    private let banner = UILabel()
    private let acceptButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let blockButton = UIButton(type: .system)
    private let secondaryStack = UIStackView()
    private let buttonStack = UIStackView()
    private let content = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .pairxSurface

        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        banner.font = .preferredFont(forTextStyle: .footnote)
        banner.adjustsFontForContentSizeCategory = true
        banner.textColor = .pairxMuted
        banner.textAlignment = .center
        banner.numberOfLines = 0

        Self.configure(acceptButton, title: Strings.Chat.requestAccept, fill: .pairxAccentFill, ink: .pairxOnAccentFill) { [weak self] in
            self?.onAccept?()
        }
        Self.configure(deleteButton, title: Strings.Chat.requestDelete, fill: .appBackground, ink: .pairxText) { [weak self] in
            self?.onDelete?()
        }
        Self.configure(blockButton, title: Strings.Chat.requestBlock, fill: .appBackground, ink: .systemRed) { [weak self] in
            self?.onBlock?()
        }

        secondaryStack.axis = .horizontal
        secondaryStack.spacing = 8
        secondaryStack.distribution = .fillEqually
        secondaryStack.addArrangedSubview(deleteButton)
        secondaryStack.addArrangedSubview(blockButton)

        buttonStack.axis = .vertical
        buttonStack.spacing = 8
        buttonStack.addArrangedSubview(acceptButton)
        buttonStack.addArrangedSubview(secondaryStack)

        content.axis = .vertical
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(banner)
        content.addArrangedSubview(buttonStack)
        addSubview(content)

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),

            content.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
        updateAxisForSizeCategory()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(peerName: String) {
        banner.text = Strings.Chat.requestBanner(peerName)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateAxisForSizeCategory()
        }
    }

    private func updateAxisForSizeCategory() {
        secondaryStack.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
    }

    /// The buttons of a bar that stands in place of the composer (KeyHoldBar too).
    static func configure(_ button: UIButton, title: String, fill: UIColor, ink: UIColor, action: @escaping () -> Void) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = fill
        config.baseForegroundColor = ink
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .preferredFont(forTextStyle: .subheadline)
            return out
        }
        button.configuration = config
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 1
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}
