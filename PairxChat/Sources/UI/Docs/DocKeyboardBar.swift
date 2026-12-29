import UIKit

/// The bar over the keyboard: one row of buttons on system glass, scrolling sideways, undo and «hide
/// the keyboard» pinned on the right. It comes and goes with the keyboard (it is the text views' input accessory). In
/// a table's cell it changes to the table's actions. Buttons are 44 pt and every one has a VoiceOver label.
@MainActor final class DocKeyboardBar: UIView {
    private weak var editor: DocEditorView?
    private let backing: UIVisualEffectView
    private let scroll = UIScrollView()
    private let row = UIStackView()
    private let pinned = UIStackView()
    private var tableMode: Bool?
    private var bold: UIButton?
    private var italic: UIButton?
    private var task: UIButton?
    private var undo: UIButton?
    private var comment: UIButton?

    init(editor: DocEditorView) {
        self.editor = editor
        if #available(iOS 26.0, *) {
            backing = UIVisualEffectView(effect: UIGlassEffect())
        } else {
            backing = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        }
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 64))
        autoresizingMask = .flexibleHeight
        backgroundColor = .clear
        backing.layer.cornerRadius = 26
        backing.layer.cornerCurve = .continuous
        backing.clipsToBounds = true
        backing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backing)

        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = 2
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        pinned.axis = .horizontal
        pinned.spacing = 2
        pinned.translatesAutoresizingMaskIntoConstraints = false
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        backing.contentView.addSubview(scroll)
        backing.contentView.addSubview(divider)
        backing.contentView.addSubview(pinned)

        NSLayoutConstraint.activate([
            backing.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            backing.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            backing.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            backing.heightAnchor.constraint(equalToConstant: 52),
            scroll.leadingAnchor.constraint(equalTo: backing.contentView.leadingAnchor, constant: 4),
            scroll.topAnchor.constraint(equalTo: backing.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: backing.contentView.bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: divider.leadingAnchor, constant: -4),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 24),
            divider.centerYAnchor.constraint(equalTo: backing.contentView.centerYAnchor),
            divider.trailingAnchor.constraint(equalTo: pinned.leadingAnchor, constant: -4),
            pinned.trailingAnchor.constraint(equalTo: backing.contentView.trailingAnchor, constant: -4),
            pinned.centerYAnchor.constraint(equalTo: backing.contentView.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        let undo = button("arrow.uturn.backward", Strings.Docs.undo) { [weak self] in self?.editor?.undo() }
        let redo = UILongPressGestureRecognizer(target: self, action: #selector(redoPress(_:)))
        undo.addGestureRecognizer(redo)
        undo.accessibilityCustomActions = [UIAccessibilityCustomAction(name: Strings.Docs.redo) { [weak self] _ in self?.editor?.redo(); return true }]
        self.undo = undo
        pinned.addArrangedSubview(undo)
        pinned.addArrangedSubview(button("keyboard.chevron.compact.down", Strings.Docs.hideKeyboard) { [weak self] in
            self?.editor?.window?.endEditing(true)
        })
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Without a backing of its own: only the glass capsule shows over the page, no band (no fade).
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 64) }

    /// The selection moved or the text changed: buttons follow (Word, Docs).
    func update() {
        guard let editor else { return }
        let inTable = editor.attachments.focused != nil
        if inTable != tableMode {
            tableMode = inTable
            row.arrangedSubviews.forEach { $0.removeFromSuperview() }
            if inTable { buildTable() } else { buildText() }
        }
        let state = editor.selectionState
        set(bold, on: state.bold)
        set(italic, on: state.italic)
        if case .task = state.block.kind { set(task, on: true) } else { set(task, on: false) }
        undo?.isEnabled = state.canUndo
        comment?.isEnabled = editor.canComment
    }

    /// the design notes's order, with «＋» and «💬» second and third so that they are on screen without scrolling the bar
    /// (snapshots 04, 05, 07). «💬» comments the selection, or opens the thread the caret is in.
    private func buildText() {
        row.addArrangedSubview(button("textformat", Strings.Docs.formatting) { [weak self] in self?.editor?.showFormatting() })
        let insert = button("plus", Strings.Docs.insert, action: nil)
        insert.menu = UIMenu(children: [
            UIAction(title: Strings.Docs.insertPhoto, image: UIImage(systemName: "photo")) { [weak self] _ in self?.editor?.pickPhoto() },
            UIAction(title: Strings.Docs.insertTable, image: UIImage(systemName: "tablecells")) { [weak self] _ in self?.editor?.insertTable() },
            UIAction(title: Strings.Docs.divider, image: UIImage(systemName: "minus")) { [weak self] _ in self?.editor?.insertDivider() },
            UIAction(title: Strings.Docs.link, image: UIImage(systemName: "link")) { [weak self] _ in
                guard let editor = self?.editor else { return }
                editor.askLink(range: editor.textView.selectedRange)
            },
        ])
        insert.showsMenuAsPrimaryAction = true
        row.addArrangedSubview(insert)
        comment = button("text.bubble", Strings.Docs.comment) { [weak self] in self?.editor?.comment() }
        row.addArrangedSubview(comment!)
        bold = button("bold", Strings.Docs.bold) { [weak self] in self?.editor?.toggle(.bold) }
        italic = button("italic", Strings.Docs.italic) { [weak self] in self?.editor?.toggle(.italic) }
        row.addArrangedSubview(bold!)
        row.addArrangedSubview(italic!)
        let lists = button("list.bullet", Strings.Docs.lists, action: nil)
        lists.menu = UIMenu(children: [
            UIAction(title: Strings.Docs.bulletList, image: UIImage(systemName: "list.bullet")) { [weak self] _ in self?.editor?.setBlock(.bullet) },
            UIAction(title: Strings.Docs.numberedList, image: UIImage(systemName: "list.number")) { [weak self] _ in self?.editor?.setBlock(.numbered) },
        ])
        lists.showsMenuAsPrimaryAction = true
        row.addArrangedSubview(lists)
        task = button("checklist", Strings.Docs.taskList) { [weak self] in self?.editor?.setBlock(.task(done: false)) }
        row.addArrangedSubview(task!)
        let indent = button("increase.indent", Strings.Docs.indent) { [weak self] in self?.editor?.indent(1) }
        indent.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(outdentPress(_:))))
        indent.accessibilityCustomActions = [UIAccessibilityCustomAction(name: Strings.Docs.outdent) { [weak self] _ in self?.editor?.indent(-1); return true }]
        row.addArrangedSubview(indent)
    }

    private func buildTable() {
        task = nil
        comment = nil
        // The table's own actions only; bold and italic in a cell stay on ⌘B, ⌘I and the edit menu.
        bold = nil; italic = nil
        row.addArrangedSubview(text(Strings.Docs.addRow, symbol: "plus") { [weak self] in self?.tableEdit { .insertRow(at: UInt32($0.row + 1)) } })
        row.addArrangedSubview(text(Strings.Docs.addColumn, symbol: "plus") { [weak self] in self?.tableEdit { .insertCol(at: UInt32($0.col + 1)) } })
        let more = button("ellipsis", Strings.Docs.tableMore, action: nil)
        more.menu = UIMenu(children: [
            UIMenu(options: .displayInline, children: [
                UIAction(title: Strings.Docs.mergeRight, image: UIImage(systemName: "arrow.right.to.line")) { [weak self] _ in
                    self?.tableEdit { .merge(r0: UInt32($0.row), c0: UInt32($0.col), r1: UInt32($0.row), c1: UInt32($0.col + 1)) }
                },
                UIAction(title: Strings.Docs.mergeDown, image: UIImage(systemName: "arrow.down.to.line")) { [weak self] _ in
                    self?.tableEdit { .merge(r0: UInt32($0.row), c0: UInt32($0.col), r1: UInt32($0.row + 1), c1: UInt32($0.col)) }
                },
                UIAction(title: Strings.Docs.splitCell, image: UIImage(systemName: "square.split.2x1")) { [weak self] _ in
                    self?.tableEdit { .split(row: UInt32($0.row), col: UInt32($0.col)) }
                },
            ]),
            UIMenu(options: .displayInline, children: [
                UIAction(title: Strings.Docs.deleteRow, image: UIImage(systemName: "minus"), attributes: .destructive) { [weak self] _ in
                    self?.tableEdit { .deleteRow(at: UInt32($0.row)) }
                },
                UIAction(title: Strings.Docs.deleteColumn, image: UIImage(systemName: "minus"), attributes: .destructive) { [weak self] _ in
                    self?.tableEdit { .deleteCol(at: UInt32($0.col)) }
                },
                UIAction(title: Strings.Docs.deleteTable, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let editor = self?.editor, let focused = editor.attachments.focused else { return }
                    editor.deleteObject(id: focused.table)
                },
            ]),
        ])
        more.showsMenuAsPrimaryAction = true
        row.addArrangedSubview(more)
    }

    private func tableEdit(_ edit: ((table: String, row: Int, col: Int)) -> DocTableEdit) {
        guard let editor, let focused = editor.attachments.focused else { return }
        let change = edit(focused)
        editor.attachments.tables[focused.table]?.edit(change)
        // The new row or column takes the caret, so it does not look like an empty gap (UX review 1, 08).
        switch change {
        case .insertRow(let at): editor.attachments.focus(table: focused.table, row: Int(at), col: 0)
        case .insertCol(let at): editor.attachments.focus(table: focused.table, row: focused.row, col: Int(at))
        default: break
        }
        update()
    }

    // MARK: - Buttons

    private func button(_ symbol: String, _ label: String, action: (() -> Void)?) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        config.baseForegroundColor = .pairxText
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config)
        if let action { button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered) }
        button.accessibilityLabel = label
        button.largeContentTitle = label
        button.showsLargeContentViewer = true
        button.addInteraction(UILargeContentViewerInteraction())
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44), button.heightAnchor.constraint(equalToConstant: 44)])
        return button
    }

    /// A button with words, for the table's actions: «＋ Строка».
    private func text(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        config.imagePadding = 4
        var title = AttributedString(title)
        title.font = UIFont.preferredFont(forTextStyle: .subheadline)
        config.attributedTitle = title
        config.baseForegroundColor = .pairxText
        config.cornerStyle = .capsule
        config.titleLineBreakMode = .byTruncatingTail
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    private func set(_ button: UIButton?, on: Bool) {
        guard let button, var config = button.configuration else { return }
        config.background.backgroundColor = on ? UIColor.pairxText.withAlphaComponent(0.14) : .clear
        button.configuration = config
        button.accessibilityTraits = on ? [.button, .selected] : .button
    }

    @objc private func redoPress(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { editor?.redo(); update() }
    }

    @objc private func outdentPress(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { editor?.indent(-1) }
    }
}
