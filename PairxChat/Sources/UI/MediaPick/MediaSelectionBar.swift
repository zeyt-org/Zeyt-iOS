import UIKit

/// The gallery panel's bar while photos and videos are picked: «Изменить» opens them on the review screen, «Отправить N»
/// sends them at once as one album in the order picked.
final class MediaSelectionBar: UIView {
    var onEdit: (() -> Void)?
    var onSend: (() -> Void)?
    var count = 0 { didSet { if count != oldValue { updateTitles() } } }

    private let editButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        var edit = PairxGlass.button()
        edit.baseForegroundColor = .label
        edit.image = UIImage(systemName: "slider.horizontal.3", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        edit.imagePadding = 6
        editButton.configuration = edit
        editButton.addAction(UIAction { [weak self] _ in self?.onEdit?() }, for: .touchUpInside)
        var send = UIButton.Configuration.filled()
        send.cornerStyle = .capsule
        send.baseBackgroundColor = .pairxAccentFill
        send.baseForegroundColor = .pairxOnAccentFill
        send.image = UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        send.imagePadding = 6
        sendButton.configuration = send
        sendButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self?.onSend?()
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [editButton, sendButton])
        stack.spacing = 12
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.heightAnchor.constraint(equalToConstant: 50),
        ])
        alpha = 0
        updateTitles()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTitles() {
        let font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        editButton.configuration?.attributedTitle = AttributedString(Strings.Attach.edit, attributes: AttributeContainer([.font: font]))
        sendButton.configuration?.attributedTitle = AttributedString(Strings.Attach.sendCount(count), attributes: AttributeContainer([.font: font]))
    }
}
