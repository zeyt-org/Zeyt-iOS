import UIKit

/// In place of the message field when the person was marked verified and their key changed: what happened, «Сверить код», and «Продолжить без сверки», which asks first (`askToGoOn`).
final class KeyHoldBar: UIView {
    var onCompare: (() -> Void)?
    var onGoOn: (() -> Void)?

    /// The words scroll in this much at the largest text: the buttons and the chat stay on screen.
    private static let textMost: CGFloat = 190
    private let separator = UIView()
    private let banner = UILabel()
    private let scroll = UIScrollView()
    private let compareButton = UIButton(type: .system)
    private let goOnButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .pairxSurface
        separator.backgroundColor = .separator

        banner.font = .preferredFont(forTextStyle: .footnote)
        banner.adjustsFontForContentSizeCategory = true
        banner.textColor = .pairxMuted
        banner.textAlignment = .center
        banner.numberOfLines = 0
        scroll.alwaysBounceVertical = false
        scroll.addSubview(banner)

        MessageRequestBar.configure(compareButton, title: Strings.Chat.keyChangedAction, fill: .pairxAccentFill, ink: .pairxOnAccentFill) { [weak self] in self?.onCompare?() }
        MessageRequestBar.configure(goOnButton, title: Strings.Chat.keyHoldGoOn, fill: .appBackground, ink: .pairxText) { [weak self] in self?.onGoOn?() }
        for button in [compareButton, goOnButton] { button.titleLabel?.numberOfLines = 0; button.titleLabel?.textAlignment = .center }

        let content = UIStackView(arrangedSubviews: [scroll, compareButton, goOnButton])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(10, after: scroll)
        for view in [separator, content] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        banner.translatesAutoresizingMaskIntoConstraints = false
        let whole = scroll.heightAnchor.constraint(equalTo: banner.heightAnchor)
        whole.priority = .defaultHigh
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor), separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor), separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 12), content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), content.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -12),
            banner.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), banner.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), banner.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            banner.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            scroll.heightAnchor.constraint(lessThanOrEqualToConstant: Self.textMost), whole,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(peerName: String) { banner.text = Strings.Chat.keyHoldText(peerName) }
}

extension PairxChatController {
    /// «Продолжить без сверки», in the bar or under a message: one question that says what is risked.
    func askToGoOn() { whenFree { [weak self] in self?.showGoOnQuestion() } }
    private func showGoOnQuestion() {
        guard let selected = snapshot?.selected, selected.key_hold else { return }
        let alert = UIAlertController(title: Strings.Chat.keyHoldQuestion, message: Strings.Chat.keyHoldQuestionNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Common.continue, style: .default) { [weak self] _ in self?.emit("goOnUnverified", id: selected.id) })
        present(alert, animated: true)
    }
}
