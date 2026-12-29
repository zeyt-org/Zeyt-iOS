import UIKit

/// Members offered for the «@» being typed in a group: a short list just above the composer.
final class MentionSuggestionsView: UIView {
    static let rowHeight: CGFloat = 52
    var onPick: ((ChatViewState.Person) -> Void)?
    private(set) var people: [ChatViewState.Person] = []
    private let background: UIVisualEffectView
    private let stack = UIStackView()

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) { background = UIVisualEffectView(effect: UIGlassEffect()) }
        else { background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial)) }
        super.init(frame: frame)
        background.layer.cornerRadius = 22
        background.layer.cornerCurve = .continuous
        background.clipsToBounds = true
        stack.axis = .vertical
        addSubview(background)
        background.contentView.addSubview(stack)
        isHidden = true
        accessibilityLabel = Strings.Mention.member
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        stack.frame = bounds.insetBy(dx: 0, dy: 4)
    }
    var preferredHeight: CGFloat { people.isEmpty ? 0 : CGFloat(people.count) * Self.rowHeight + 8 }

    func update(_ people: [ChatViewState.Person]) {
        guard people != self.people else { return }
        self.people = people
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for person in people { stack.addArrangedSubview(row(person)) }
        // The panel fades in and out with the «@» being typed instead of popping.
        let show = !people.isEmpty
        if show && isHidden { alpha = 0; isHidden = false }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = show ? 1 : 0
        } completion: { _ in if self.people.isEmpty { self.isHidden = true } }
    }

    private func row(_ person: ChatViewState.Person) -> UIView {
        let control = UIControl()
        control.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        let role = person.id.hasPrefix(Mention.rolePrefix)
        let avatar = UIAvatarView()
        avatar.avatarSize = 34
        avatar.configure(url: nil, name: person.name, colorSeed: Int(person.id.dropFirst(role ? Mention.rolePrefix.count : 0)))
        let name = UILabel()
        name.font = .preferredFont(forTextStyle: .body)
        name.text = person.name
        name.textColor = .label
        let handle = UILabel()
        // A role is told from a member by the word, not by a handle that only repeats its name.
        handle.text = role ? Strings.Mention.role : person.username.map { "@" + $0 }
        handle.font = .preferredFont(forTextStyle: .subheadline)
        handle.textColor = .secondaryLabel
        handle.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [avatar, name, handle, UIView()])
        line.spacing = 10
        line.alignment = .center
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(line)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 34), avatar.heightAnchor.constraint(equalToConstant: 34),
            line.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 14), line.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -14),
            line.centerYAnchor.constraint(equalTo: control.centerYAnchor),
        ])
        control.isAccessibilityElement = true
        control.accessibilityLabel = role ? Strings.Mention.roleNamed(person.name) : [person.name, person.username.map { "@" + $0 }].compactMap { $0 }.joined(separator: ", ")
        control.accessibilityTraits = .button
        control.addAction(UIAction { [weak self] _ in self?.onPick?(person) }, for: .touchUpInside)
        return control
    }
}

extension PairxChatController {
    /// Called as the composer's text changes: asks for members matching the «@word» at the cursor, or hides them.
    func updateMentionQuery() {
        guard snapshot?.selected?.isGroup == true, let query = composer.mentionQuery else {
            if mentionRange != nil { mentionRange = nil; emit("mentionQuery", id: "off"); mentionPanel.update([]); layoutMentions() }
            return
        }
        mentionRange = query.range
        emit("mentionQuery", text: String(query.query.prefix(64)))
    }
    func renderMentions(_ value: ChatViewState) {
        if mentionPanel.superview == nil {
            view.addSubview(mentionPanel)
            mentionPanel.onPick = { [weak self] person in self?.pickMention(person) }
        }
        let people = value.selected?.isGroup == true && mentionRange != nil && !composer.isHidden ? value.mentionSuggestions : []
        // Typed by hand, a username names its member as well as a picked one does.
        for person in people where person.id != MentionAll.id { if let username = person.username { mentionTokens["@" + username] = person.id } }
        mentionPanel.update(people)
        layoutMentions()
    }
    func layoutMentions() {
        let height = mentionPanel.preferredHeight
        mentionPanel.frame = CGRect(x: 12, y: composer.frame.minY - height - 6, width: view.bounds.width - 24, height: height)
    }
    private func pickMention(_ person: ChatViewState.Person) {
        guard let range = mentionRange else { return }
        // Insert @username or public Zeyt name — never leak a viewer-private personal name into group text.
        let token = person.username.map { "@" + $0 } ?? person.public_name ?? person.name
        // «@все» goes as a word: the server finds it and mentions everyone.
        if person.id != MentionAll.id { mentionTokens[token] = person.id }
        mentionRange = nil
        composer.replaceMention(range, with: token + " ")
        emit("mentionQuery", id: "off")
        mentionPanel.update([]); layoutMentions()
    }
    /// The names picked for this message, for the store to find in the sent text.
    func mentionExtra() -> [String: String] {
        guard snapshot?.selected?.isGroup == true, !mentionTokens.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: mentionTokens), let json = String(data: data, encoding: .utf8) else { return [:] }
        return ["mentions": json]
    }
}
