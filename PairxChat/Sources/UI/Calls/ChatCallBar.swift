import UIKit

/// A group's running video chat over the conversation: «Видеочат · N участников» and
/// «Присоединиться». Glass on iOS 26, a filled surface before, like the pinned message's bar.
final class ChatCallBar: UIView {
    static let height: CGFloat = 52

    var onTap: (() -> Void)?

    private let button = UIButton(configuration: .plain())
    private let join = UIButton(configuration: .plain())

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else {
            config = .filled()
            config.baseBackgroundColor = .pairxSurface
        }
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "video.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        config.imagePlacement = .leading
        config.imagePadding = 10
        config.titleAlignment = .leading
        config.titlePadding = 1
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 150)
        config.baseForegroundColor = .label
        button.configuration = config
        button.contentHorizontalAlignment = .leading
        button.tintColor = .pairxAccent
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)

        var joinConfig = PairxGlass.prominent(tint: .pairxAccentFill)
        joinConfig.cornerStyle = .capsule
        joinConfig.baseForegroundColor = .pairxOnAccentFill
        var title = AttributedString(Strings.Calls.join)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        joinConfig.attributedTitle = title
        joinConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        join.configuration = joinConfig
        join.addTarget(self, action: #selector(tapped), for: .touchUpInside)

        for v in [button, join] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor), button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor),
            join.centerYAnchor.constraint(equalTo: centerYAnchor), join.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = Strings.Calls.joinVideoChat
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `app`: what the video chat opened together, after the people.
    func configure(participants: Int, app: String? = nil) {
        guard var config = button.configuration else { return }
        var title = AttributedString(Strings.Group.videoChat)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        config.attributedTitle = title
        let line = [participants > 0 ? PairxChatController.members(participants) : nil, app.map { "«\($0)»" }].compactMap { $0 }.joined(separator: " · ")
        var subtitle = AttributedString(line.isEmpty ? Strings.Calls.onNow : line)
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.foregroundColor = .secondaryLabel
        config.attributedSubtitle = subtitle
        button.configuration = config
        accessibilityLabel = line.isEmpty ? Strings.Group.videoChat : Strings.Calls.videoChatNamed(line)
    }

    override func accessibilityActivate() -> Bool { onTap?(); return true }

    @objc private func tapped() { onTap?() }
}
