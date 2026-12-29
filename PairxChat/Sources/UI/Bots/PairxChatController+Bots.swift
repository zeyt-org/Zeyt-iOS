import UIKit

/// Bots in the conversation (8 and 14): inline results & preview over
/// the composer, consent before a bot is first asked, 1:1 and group «/» commands, custom menu button, «Начать» with
/// description & honest privacy notice, and live streaming drafts (`BotDraft`).
extension PairxChatController {
    func renderBots(_ value: ChatViewState) {
        if botPanel.superview == nil {
            view.addSubview(botPanel)
            botPanel.onPick = { [weak self] item in self?.emit("inlinePick", id: item.id) }
            botPanel.onPreview = { [weak self] item in self?.emit("inlinePreview", id: item.id) }
            botPanel.onButton = { [weak self] _ in self?.emit("inlineButton") }
            botPanel.onCancel = { [weak self] key in self?.emit("inlineCancel", id: key) }
            botPanel.onRetry = { [weak self] in self?.emit("inlineRetry") }
            botPanel.onMore = { [weak self] in self?.emit("inlineMore") }
            botPanel.onRecent = { [weak self] bot in self?.insertComposer("@" + bot + " ") }
            botPanel.onFind = { [weak self] in self?.clearComposer(); self?.emit("newChat") }
            view.addSubview(commandsPanel)
            commandsPanel.onPick = { [weak self] entry in
                guard let self else { return }
                // Over other text the command goes on its own and the text stays in the field.
                let kept = self.commandsMenuFor
                self.commandsMenuFor = nil
                self.clearComposer()
                self.emit("botCommand", text: entry.command.command,
                          extra: ["bot": entry.botUsername ?? "", "target": entry.showUsername ? "1" : "0"])
                if let kept { self.composer.text = kept; self.inputToolbarTextDidChange(kept) }
            }
            view.addSubview(startBar)
            startBar.onStart = { [weak self] in self?.emit("botStart") }
            view.addSubview(botDraftView)
            // «/» opens the commands, and closes them again.
            botReplyKeyboard.onPress = { [weak self] button in
                if button.web_app != nil {
                    self?.emit("botReplyWebApp", text: button.text)
                } else {
                    self?.emit("botKeyboardButton", text: button.text)
                }
            }
            view.addSubview(botReplyKeyboard)
            botReplyKeyboard.isHidden = true
            composer.onBotKeyboardToggle = { [weak self] in
                guard let self else { return }
                self.botKeyboardOn.toggle()
                // The bot's buttons take the system keyboard's place on screen, and give it back.
                if self.botKeyboardOn { self.view.endEditing(true) } else { self.composer.activateTextInput() }
                if let value = self.snapshot { self.renderBotKeyboard(value) }
            }
            composer.onBotMenu = { [weak self] in
                self?.emit("botMenuWebApp")
            }
            composer.onCommands = { [weak self] in
                guard let self else { return }
                let text = self.composer.text
                if text.isEmpty { self.insertComposer("/") }
                else if text.hasPrefix("/"), !text.contains(" ") { self.clearComposer() }
                else {
                    // Typed text is never replaced: the menu opens over it, and closes again.
                    self.commandsMenuFor = self.commandsMenuFor == nil ? text : nil
                    if let value = self.snapshot { self.renderBots(value) }
                }
            }
        }
        let open = !composer.isHidden && value.selected != nil
        // The members of a group come first for «@»; a bot is asked only for `@имя ` at the very start.
        let inline = open && mentionPanel.isHidden ? value.botInline : nil
        botPanel.update(inline?.phase == .consent ? nil : inline, recent: open && mentionPanel.isHidden ? value.recentBots : [])
        askConsentIfNeeded(inline)

        let chat = open ? value.botChat : nil
        if let menu = chat?.menuButton, menu.isWebApp {
            composer.botMenuTitle = menu.text ?? Strings.Bots.menuWebApp
        } else {
            composer.botMenuTitle = nil
        }

        let allCommands: [ChatViewState.BotCommandEntry]
        if let chat {
            allCommands = chat.commands.map { .init(command: $0, botUsername: nil, showUsername: false) }
        } else if open, value.selected?.isGroup == true {
            allCommands = value.groupBotCommands
        } else {
            allCommands = []
        }
        composer.commandsShown = !allCommands.isEmpty
        let typed = composer.text
        if commandsMenuFor != nil, commandsMenuFor != typed || allCommands.isEmpty { commandsMenuFor = nil }
        let commands: [ChatViewState.BotCommandEntry]
        let typingSlash = typed.hasPrefix("/") && !typed.contains(" ") && !typed.contains("\n")
        if open, value.selected?.isGroup == true, typingSlash, allCommands.isEmpty {
            emit("loadGroupBotCommands")
        }
        if !allCommands.isEmpty, commandsMenuFor != nil || typingSlash {
            let search = commandsMenuFor != nil ? "" : typed.dropFirst().lowercased()
            commands = allCommands.filter { entry in
                if search.isEmpty { return true }
                if entry.command.command.lowercased().hasPrefix(search) { return true }
                if entry.command.description.lowercased().contains(search) { return true }
                if let username = entry.botUsername, username.lowercased().contains(search) { return true }
                return false
            }
            // «Такой команды нет» only when there are commands: one without any shows nothing.
            commandsPanel.update(commands, searched: !search.isEmpty && !allCommands.isEmpty)
        } else {
            commandsPanel.update([], searched: false)
        }
        // Before the first message a bot's chat has «Начать» with its description and privacy notice in place of the field.
        startBar.configure(description: chat?.about)
        let showStart = chat?.needsStart ?? false
        if startBar.isHidden == showStart { startBar.isHidden = !showStart; view.setNeedsLayout() }
        composer.alpha = startBar.isHidden ? 1 : 0

        // Live streaming draft bubble (`ServerFrame.bot_draft`) docked above the composer.
        let draftWasHidden = botDraftView.isHidden
        botDraftView.update(open ? value.botDraft : nil)
        if draftWasHidden != botDraftView.isHidden { view.setNeedsLayout() }

        renderBotKeyboard(value)
        layoutBots()
    }

    /// The bot's keyboard in place of the system one, with the toggle by the field; a reply the bot asks for.
    func renderBotKeyboard(_ value: ChatViewState) {
        let keyboard = composer.isHidden ? nil : value.botKeyboard
        if let keyboard, keyboard.messageID != botKeyboardSeen {
            // A keyboard the bot just sent shows at once; a reply it asks for starts one.
            botKeyboardSeen = keyboard.messageID
            botKeyboardOn = !keyboard.forceReply && !keyboard.folded
            if keyboard.forceReply { emit("reply", id: keyboard.messageID) }
        }
        // A one-time keyboard folds once a button of it is pressed; the button by the field opens it again.
        if let keyboard, keyboard.folded, botKeyboardFolded != keyboard.messageID {
            botKeyboardFolded = keyboard.messageID
            botKeyboardOn = false
        }
        guard let keyboard, !keyboard.forceReply else {
            composer.botKeyboardState = nil
            if keyboard == nil { botKeyboardOn = false }
            updateBotKeyboardPanel()
            return
        }
        botReplyKeyboard.configure(keyboard.rows, resize: keyboard.resize)
        composer.botKeyboardState = botKeyboardOn
        updateBotKeyboardPanel()
    }

    /// The panel shows under the composer while it is on and the system keyboard is down; the composer stands on it.
    var botKeyboardShown: Bool { botKeyboardOn && composer.botKeyboardState != nil && !composer.isHidden && !botSystemKeyboardUp }
    func updateBotKeyboardPanel() {
        let shown = botKeyboardShown
        if botReplyKeyboard.isHidden == shown { botReplyKeyboard.isHidden = !shown; view.setNeedsLayout() }
    }

    func layoutBots() {
        let width = view.bounds.width - 24
        var anchorTop = composer.frame.minY
        if !startBar.isHidden {
            let startHeight = startBar.preferredHeight(forWidth: view.bounds.width)
            let bottomY = max(composer.frame.maxY, view.bounds.height - view.safeAreaInsets.bottom)
            startBar.frame = CGRect(x: 0, y: bottomY - startHeight, width: view.bounds.width, height: startHeight)
            anchorTop = min(anchorTop, startBar.frame.minY)
        } else {
            startBar.frame = composer.frame
        }
        if !botDraftView.isHidden {
            let draftHeight = botDraftView.preferredHeight(forWidth: width)
            botDraftView.frame = CGRect(x: 12, y: anchorTop - draftHeight - 6, width: width, height: draftHeight)
            anchorTop = botDraftView.frame.minY
        }
        // Under the header and whatever bars hang from it (a call, join requests, the pinned message), never over them.
        let maxPanelHeight = max(0, anchorTop - 6 - max(view.safeAreaInsets.top + 54, collection.additionalTopInset))
        let panel = min(botPanel.preferredHeight, maxPanelHeight)
        botPanel.frame = CGRect(x: 12, y: anchorTop - panel - 6, width: width, height: panel)
        let list = min(commandsPanel.preferredHeight, maxPanelHeight)
        commandsPanel.frame = CGRect(x: 12, y: anchorTop - list - 6, width: width, height: list)
    }

    /// The system sheet before the first query to a bot: asked once per query; «Отмена» keeps
    /// the text and sends nothing.
    private func askConsentIfNeeded(_ inline: ChatViewState.BotInlineView?) {
        guard let inline, inline.phase == .consent else { consentShown = nil; return }
        guard consentShown != inline.bot, presentedViewController == nil else { return }
        consentShown = inline.bot
        // A short sheet of its own: the words unbroken, «Продолжить» and «Отмена»; a swipe away is «Отмена» too.
        var answered = false
        let reply: (Bool) -> Void = { [weak self] allowed in
            guard !answered else { return }
            answered = true
            self?.emit("inlineConsent", text: allowed ? "yes" : "no")
        }
        FittedSheet.present(BotConsentSheet(bot: inline.bot, answer: reply), dark: snapshot?.dark ?? true, from: self) { reply(false) }
    }

    // MARK: Buttons under bots' messages

    func pressBotButton(_ id: Int, _ row: Int, _ column: Int) {
        guard let message = snapshot?.messages.first(where: { $0.id == String(id) }), let rows = message.reply_markup?.rows,
              rows.indices.contains(row), rows[row].indices.contains(column) else { return }
        let button = rows[row][column]
        switch button.action {
        case .callback(let data):
            // One press at a time per message: a second while the bot is asked is not another callback.
            guard botCallbacksWaiting.insert(id).inserted else { return }
            collection.setBotButtonBusy(id, (row, column))
            emit("botCallback", id: String(id), text: data)
        case .url(let url):
            // As any link in a chat: the address is shown before it opens; Zeyt's own open in the app.
            openBotAddress(url, label: button.text)
        case .switchInline(let query, let here):
            // Into this chat's field, or a chat the person picks.
            emit(here ? "botSwitchHere" : "botSwitchPick", id: String(id), text: query)
        case .switchInlineChosenChat:
            emit("botSwitchChosen", id: String(id), extra: ["row": String(row), "col": String(column)])
        case .webApp:
            emit("botWebApp", id: String(id), extra: ["row": String(row), "col": String(column)])
        case .copy(let text):
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            photoNotice(Strings.Bots.buttonsCopied, "doc.on.doc")
        case .unsupported:
            photoNotice(Strings.Bots.buttonsUnsupported, "exclamationmark.circle")
        }
    }

    /// The bot's answer to a pressed button: the spinner stops; a line, an alert or a link to open.
    func botAnswered(_ id: Int, _ answer: BotCallbackAnswer?) {
        botCallbacksWaiting.remove(id)
        collection.setBotButtonBusy(id, nil)
        guard let answer else { return }
        if let url = answer.url { openBotAddress(url, label: nil); return }
        guard let text = answer.text else { return }
        if answer.show_alert {
            let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.done, style: .default))
            present(alert, animated: true)
        } else {
            photoNotice(text, "info.circle")
        }
    }

    /// An address a bot gave (an answer to a button, a mini-app's link): Zeyt's own links open in the app at once; any
    /// other only `https`, and only after the person saw where it leads, as a link button's does.
    func openBotAddress(_ url: URL, label: String?) {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return }
        if Brand.isLinkHost(host) { collection.actions.onLinkTap?(url, nil); return }
        collection.actions.onLinkTap?(url, label.flatMap { $0.isEmpty ? nil : $0 } ?? host)
    }

    /// Puts words into the field as if typed: the store hears them (an inline query, the commands' search).
    func insertComposer(_ text: String) {
        composer.text = text
        inputToolbarTextDidChange(text)
        composer.activateTextInput()
    }

    func clearComposer() {
        composer.text = ""
        inputToolbarTextDidChange("")
    }
}

/// A bot's (or group bots') commands over the composer (the design notes `bot_group_commands`):
/// with their descriptions, and `@username` when multiple bots share the chat.
final class BotCommandsPanel: UIView {
    static var rowHeight: CGFloat { max(52, ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight) + 20) }
    static let maxRows = 5
    var onPick: ((ChatViewState.BotCommandEntry) -> Void)?
    private(set) var commands: [ChatViewState.BotCommandEntry] = []
    private var searched = false
    private let background: UIVisualEffectView
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let none = UILabel()

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) { background = UIVisualEffectView(effect: UIGlassEffect()) }
        else { background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial)) }
        super.init(frame: frame)
        background.layer.cornerRadius = 22
        background.layer.cornerCurve = .continuous
        background.clipsToBounds = true
        addSubview(background)
        stack.axis = .vertical
        scroll.addSubview(stack)
        scroll.showsVerticalScrollIndicator = false
        background.contentView.addSubview(scroll)
        none.text = Strings.Bots.commandsNone
        none.font = .preferredFont(forTextStyle: .subheadline)
        none.adjustsFontForContentSizeCategory = true
        none.textColor = .pairxMuted
        none.textAlignment = .center
        background.contentView.addSubview(none)
        isHidden = true
        accessibilityLabel = Strings.Bots.commandsButton
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var preferredHeight: CGFloat {
        if commands.isEmpty { return searched ? Self.rowHeight : 0 }
        return CGFloat(min(commands.count, Self.maxRows)) * Self.rowHeight + 8
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        scroll.frame = bounds.insetBy(dx: 0, dy: 4)
        stack.frame = CGRect(x: 0, y: 0, width: bounds.width, height: CGFloat(commands.count) * Self.rowHeight)
        scroll.contentSize = stack.frame.size
        none.frame = bounds
    }

    func update(_ commands: [ChatViewState.BotCommandEntry], searched: Bool) {
        guard commands != self.commands || searched != self.searched else { return }
        self.commands = commands
        self.searched = searched
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in commands { stack.addArrangedSubview(row(entry)) }
        none.isHidden = !commands.isEmpty
        let show = !commands.isEmpty || searched
        if show && isHidden { alpha = 0; isHidden = false }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = show ? 1 : 0
        } completion: { _ in if self.commands.isEmpty && !self.searched { self.isHidden = true } }
        setNeedsLayout()
    }

    private func row(_ entry: ChatViewState.BotCommandEntry) -> UIView {
        let control = UIControl()
        control.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        let name = UILabel()
        name.adjustsFontForContentSizeCategory = true
        let cmdString = NSMutableAttributedString(string: "/" + entry.command.command,
                                                  attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.pairxText])
        if entry.showUsername, let username = entry.botUsername, !username.isEmpty {
            cmdString.append(NSAttributedString(string: "@" + username,
                                                attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.pairxMuted]))
        }
        name.attributedText = cmdString
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentHuggingPriority(.required, for: .horizontal)
        let about = UILabel()
        about.text = entry.command.description
        about.font = .preferredFont(forTextStyle: .subheadline)
        about.adjustsFontForContentSizeCategory = true
        about.textColor = .pairxMuted
        let line = UIStackView(arrangedSubviews: [name, about])
        line.spacing = 10
        line.alignment = .firstBaseline
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 16), line.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor, constant: -16),
            line.centerYAnchor.constraint(equalTo: control.centerYAnchor),
        ])
        let fullCommand = "/" + entry.command.command + (entry.showUsername ? (entry.botUsername.map { "@" + $0 } ?? "") : "")
        control.isAccessibilityElement = true
        control.accessibilityLabel = entry.command.description.isEmpty ? fullCommand : fullCommand + ", " + entry.command.description
        control.accessibilityTraits = .button
        control.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onPick?(entry)
        }, for: .touchUpInside)
        return control
    }
}

/// «Начать» where the field stands, until the first message of a bot's chat (or on a deep-link `?start=`):
/// shows «Что умеет этот бот?» + description (when set), honest privacy notice (`chatNotice`), and the «Начать» button.
final class BotStartBar: UIView {
    var onStart: (() -> Void)?
    private let card = UIView()
    private let cardStack = UIStackView()
    private let whatTitle = UILabel()
    private let aboutLabel = UILabel()
    private let noticeLabel = UILabel()
    private let button = UIButton(type: .system)
    private var currentDescription: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = .pairxSurface
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        cardStack.axis = .vertical
        cardStack.spacing = 6
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        whatTitle.text = Strings.Bots.chatWhatCanDo
        whatTitle.font = .preferredFont(forTextStyle: .footnote)
        whatTitle.adjustsFontForContentSizeCategory = true
        whatTitle.textColor = .pairxMuted
        whatTitle.accessibilityTraits = .header

        aboutLabel.font = .preferredFont(forTextStyle: .subheadline)
        aboutLabel.adjustsFontForContentSizeCategory = true
        aboutLabel.textColor = .pairxText
        aboutLabel.numberOfLines = 4

        noticeLabel.text = Strings.Bots.chatNotice
        noticeLabel.font = .preferredFont(forTextStyle: .footnote)
        noticeLabel.adjustsFontForContentSizeCategory = true
        noticeLabel.textColor = .pairxMuted
        noticeLabel.numberOfLines = 0

        cardStack.addArrangedSubview(whatTitle)
        cardStack.addArrangedSubview(aboutLabel)
        cardStack.addArrangedSubview(noticeLabel)
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])
        addSubview(card)

        var config = PairxGlass.prominent(tint: .pairxAccentFill, foreground: .pairxOnAccentFill)
        config.title = Strings.Bots.chatStart
        config.cornerStyle = .capsule
        maximumContentSizeCategory = .accessibilityMedium
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] attributes in
            var out = attributes
            out.font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: self?.traitCollection)
            return out
        }
        config.titleLineBreakMode = .byTruncatingTail
        button.configuration = config
        button.accessibilityLabel = Strings.Bots.chatStart
        button.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self?.onStart?()
        }, for: .touchUpInside)
        addSubview(button)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(description: String?) {
        let trimmed = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed?.isEmpty == true ? nil : trimmed
        guard text != currentDescription else { return }
        currentDescription = text
        aboutLabel.text = text
        showDescription()
    }

    /// Whether the bar says what the bot does: not while the chat's own card in the middle says it.
    var describes = true { didSet { if describes != oldValue { showDescription() } } }

    private func showDescription() {
        let hidden = currentDescription == nil || !describes
        whatTitle.isHidden = hidden
        aboutLabel.isHidden = hidden
        setNeedsLayout()
    }

    private var buttonHeight: CGFloat {
        max(48, ceil(UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traitCollection).lineHeight) + 20)
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let cardWidth = max(120, width - 32)
        let cardSize = card.systemLayoutSizeFitting(CGSize(width: cardWidth, height: UIView.layoutFittingCompressedSize.height),
                                                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        return ceil(cardSize.height) + 10 + buttonHeight + 12
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let contentWidth = max(0, bounds.width - 32)
        let btnH = buttonHeight
        let cardHeight = max(0, bounds.height - btnH - 22)
        card.frame = CGRect(x: 16, y: 0, width: contentWidth, height: cardHeight)
        button.frame = CGRect(x: 16, y: card.frame.maxY + 10, width: contentWidth, height: btnH)
    }
}

/// Ephemeral streaming response bubble (`ServerFrame.bot_draft`):
/// docked right above the composer and updated smoothly in place without reloading the chat collection.
final class BotDraftBubbleView: UIView {
    private let card = UIView()
    private let headerStack = UIStackView()
    private let dot = UIView()
    private let titleLabel = UILabel()
    private let textScroll = UIScrollView()
    private let textLabel = UILabel()
    private var current: ChatViewState.BotDraftView?
    static let maxHeight: CGFloat = 180

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = .pairxSurface
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        addSubview(card)

        dot.backgroundColor = .pairxAccent
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])

        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .pairxMuted
        titleLabel.numberOfLines = 1

        headerStack.axis = .horizontal
        headerStack.spacing = 6
        headerStack.alignment = .center
        headerStack.addArrangedSubview(dot)
        headerStack.addArrangedSubview(titleLabel)
        card.addSubview(headerStack)

        textLabel.font = .preferredFont(forTextStyle: .body)
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.textColor = .pairxText
        textLabel.numberOfLines = 0
        textScroll.showsVerticalScrollIndicator = true
        textScroll.addSubview(textLabel)
        card.addSubview(textScroll)

        isHidden = true
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ draft: ChatViewState.BotDraftView?) {
        guard draft != current else { return }
        let appearing = current == nil && draft != nil
        let disappearing = current != nil && draft == nil
        current = draft
        if let draft {
            titleLabel.text = draft.senderName.map { "\($0) · \(Strings.Bots.draftStreaming)" } ?? Strings.Bots.draftStreaming
            textLabel.text = draft.text
            accessibilityLabel = [titleLabel.text, draft.text].compactMap { $0 }.joined(separator: ", ")
            setNeedsLayout()
            if appearing {
                alpha = 0
                isHidden = false
                startPulse()
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.16, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.alpha = 1
                }
            }
        } else if disappearing {
            dot.layer.removeAllAnimations()
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.alpha = 0
            } completion: { _ in
                if self.current == nil { self.isHidden = true }
            }
        }
    }

    private func startPulse() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        dot.layer.removeAllAnimations()
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.25
        pulse.duration = 0.7
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        dot.layer.add(pulse, forKey: "pulse")
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard current != nil else { return 0 }
        let innerWidth = max(80, width - 28)
        let headerH = ceil(UIFont.preferredFont(forTextStyle: .footnote).lineHeight)
        let textH = ceil(textLabel.sizeThatFits(CGSize(width: innerWidth, height: .greatestFiniteMagnitude)).height)
        return min(Self.maxHeight, 10 + headerH + 4 + textH + 12)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = bounds
        let innerWidth = max(0, bounds.width - 28)
        let headerH = ceil(UIFont.preferredFont(forTextStyle: .footnote).lineHeight)
        headerStack.frame = CGRect(x: 14, y: 10, width: innerWidth, height: headerH)
        let scrollTop = headerStack.frame.maxY + 4
        let scrollHeight = max(0, bounds.height - scrollTop - 10)
        textScroll.frame = CGRect(x: 14, y: scrollTop, width: innerWidth, height: scrollHeight)
        let textHeight = ceil(textLabel.sizeThatFits(CGSize(width: innerWidth, height: .greatestFiniteMagnitude)).height)
        textLabel.frame = CGRect(x: 0, y: 0, width: innerWidth, height: textHeight)
        textScroll.contentSize = CGSize(width: innerWidth, height: textHeight)
        if textHeight > scrollHeight {
            textScroll.contentOffset = CGPoint(x: 0, y: textHeight - scrollHeight)
        }
    }
}

