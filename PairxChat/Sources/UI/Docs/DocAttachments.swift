import PhotosUI
import UIKit

/// The document's objects on screen (variant A): a table is one attachment character
/// whose view is a grid of cell text views; a picture is one attachment character whose view is the picture and its
/// caption. Views are kept by object id, so a relayout or another person's edit never takes the caret out of a cell.
@MainActor final class DocAttachments: NSObject {
    let model: DocTextModel
    let preview: Bool
    weak var editor: DocEditorView?
    private var attachmentsById: [String: NSTextAttachment] = [:]
    private(set) var tables: [String: DocTableView] = [:]
    private(set) var images: [String: DocImageView] = [:]
    /// Pictures added on this device and not yet in the storage: shown from memory.
    private var local: [String: UIImage] = [:]
    /// The storage's picture, opened (DocEditorStore.picture); nil in the demonstration.
    var loadBlob: ((DocImageRef) async -> Data?)?

    /// A U+FFFC whose object is gone after a merge is drawn as nothing.
    static let nothing: NSTextAttachment = {
        let a = NSTextAttachment()
        a.image = UIImage()
        a.bounds = .zero
        return a
    }()

    init(model: DocTextModel, preview: Bool) {
        self.model = model
        self.preview = preview
    }

    func attachment(for object: DocObject) -> NSTextAttachment {
        switch object {
        case .divider:
            // Each divider its own attachment: a line has no state to keep.
            return DocObjectAttachment(id: "divider", owner: self, kind: .divider)
        case .table(let id):
            if let a = attachmentsById[id] { return a }
            guard model.table(id: id) != nil else { return Self.nothing }
            let a = DocObjectAttachment(id: id, owner: self, kind: .table)
            attachmentsById[id] = a
            return a
        case .image(let id):
            if let a = attachmentsById[id] { return a }
            guard model.image(id: id) != nil else { return Self.nothing }
            let a = DocObjectAttachment(id: id, owner: self, kind: .image)
            attachmentsById[id] = a
            return a
        }
    }

    func view(for attachment: DocObjectAttachment) -> UIView {
        switch attachment.kind {
        case .divider:
            return DocDividerView()
        case .table:
            if let view = tables[attachment.id] { return view }
            let view = DocTableView(id: attachment.id, owner: self)
            tables[attachment.id] = view
            return view
        case .image:
            if let view = images[attachment.id] { return view }
            let view = DocImageView(id: attachment.id, owner: self)
            images[attachment.id] = view
            return view
        }
    }

    /// The model changed this object: read it again.
    func reload(_ id: String) {
        tables[id]?.reload()
        images[id]?.reload()
        relayout(id)
    }

    /// The object's line is laid out again (it grew or shrank).
    func relayout(_ id: String) {
        guard let editor, let tlm = editor.textView.textLayoutManager, let tcs = tlm.textContentManager else { return }
        var found: Int?
        let storage = editor.textView.textStorage
        storage.enumerateAttribute(.docObject, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value as? String == id { found = range.location; stop.pointee = true }
        }
        guard let at = found, let start = tcs.location(tcs.documentRange.location, offsetBy: at),
              let end = tcs.location(start, offsetBy: 1), let range = NSTextRange(location: start, end: end) else { return }
        tlm.invalidateLayout(for: range)
        tlm.textViewportLayoutController.layoutViewport()
        editor.cursors.refresh()
    }

    func relayoutAll() {
        for view in tables.values { view.restyle() }
        for id in Array(tables.keys) + Array(images.keys) { relayout(id) }
    }

    // MARK: - Table focus

    /// The cell with the caret, for the keyboard bar's table mode.
    var focused: (table: String, row: Int, col: Int)? {
        for (id, view) in tables { if let cell = view.focusedCell { return (id, cell.row, cell.col) } }
        return nil
    }

    func focus(table id: String, row: Int, col: Int) { tables[id]?.focus(row: row, col: col) }

    // MARK: - Pictures

    /// Waits for every picture of the document to be read (decrypted and downloaded); the titles of those that are not
    /// here (not downloaded, no network) — printing says so before it prints empty frames.
    func picturesLoaded() async -> [String] {
        var missing: [String] = []
        for view in images.values.sorted(by: { $0.frame.minY < $1.frame.minY }) {
            if await view.loading?.value == false { missing.append(view.title); view.emptyFrame() }
        }
        return missing
    }

    func image(for ref: DocImageRef) async -> UIImage? {
        #if DEBUG
        // `-docPaperMissing`: the demonstration's photos are not here, as with no network (printing's check).
        if ProcessInfo.processInfo.arguments.contains("-docPaperMissing") { return nil }
        #endif
        if let image = local[ref.blob] { return image }
        if ref.blob.hasPrefix("demo:"), let photo = DemoPhoto(rawValue: String(ref.blob.dropFirst(5))), let data = photo.data {
            return UIImage(data: data)
        }
        guard let loadBlob, let data = await loadBlob(ref) else { return nil }
        return UIImage(data: data)
    }

    /// A picture sent: shown from memory under its sealed reference too, not fetched back.
    func remember(_ image: UIImage, as ref: DocImageRef) { local[ref.blob] = image }

    /// A picture taken here: kept in memory until the storage has it; `data` — the JPEG to seal and send
    /// (net/README §5: HEIC and the rest become JPEG first), at most 2048 px on the long side.
    func store(_ image: UIImage) -> (ref: DocImageRef, data: Data)? {
        let key = "local:" + UUID().uuidString
        let scale = min(1, 2048 / max(image.size.width * image.scale, image.size.height * image.scale))
        let size = CGSize(width: (image.size.width * image.scale * scale).rounded(), height: (image.size.height * image.scale * scale).rounded())
        guard size.width >= 1, size.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = drawn.jpegData(compressionQuality: 0.85) else { return nil }
        local[key] = drawn
        return (DocImageRef(blob: key, mime: "image/jpeg", width: UInt32(size.width), height: UInt32(size.height), alt: ""), data)
    }
}

extension DocAttachments: PHPickerViewControllerDelegate {
    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async { self?.editor?.insertImage(image) }
            }
        }
    }
}

// MARK: - The attachment

final class DocObjectAttachment: NSTextAttachment {
    enum Kind { case table, image, divider }
    let id: String
    let kind: Kind
    weak var owner: DocAttachments?

    init(id: String, owner: DocAttachments, kind: Kind) {
        self.id = id
        self.owner = owner
        self.kind = kind
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewProvider(for parentView: UIView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = DocObjectProvider(textAttachment: self, parentView: parentView,
                                         textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }
}

final class DocObjectProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        MainActor.assumeIsolated {
            guard let attachment = textAttachment as? DocObjectAttachment, let owner = attachment.owner else { return }
            view = owner.view(for: attachment)
        }
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
                                   proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        MainActor.assumeIsolated {
            let width = max(proposedLineFragment.width - 4, 120)
            let height = (view as? DocSizedObject)?.fittingHeight(width: width) ?? 120
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
    }
}

@MainActor protocol DocSizedObject: AnyObject {
    func fittingHeight(width: CGFloat) -> CGFloat
}

// MARK: - Table

/// A table in the text: the first row is the heading, cells grow with their text, a table wider than the
/// screen scrolls sideways inside itself while the document stays.
final class DocTableView: UIView, DocSizedObject, UITextViewDelegate {
    let id: String
    private unowned let owner: DocAttachments
    private let scroll = UIScrollView()
    private let grid = UIView()
    private var cells: [DocCellView] = []
    private var table: DocTable?
    private var line: CGFloat { 1 / max(traitCollection.displayScale, 1) }
    private var lastWidth: CGFloat = 0

    init(id: String, owner: DocAttachments) {
        self.id = id
        self.owner = owner
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        clipsToBounds = true
        scroll.showsHorizontalScrollIndicator = true
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.isDirectionalLockEnabled = true
        addSubview(scroll)
        scroll.addSubview(grid)
        isAccessibilityElement = false
        shouldGroupAccessibilityChildren = true
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var focusedCell: DocCellView? { cells.first { $0.isFirstResponder } }
    var documentUndo: UndoManager? { owner.editor?.textView.undoManager }
    /// The cells in reading order, for VoiceOver's «Таблицы» rotor (the text view is one element for it).
    var orderedCells: [DocCellView] { cells.sorted { ($0.row, $0.col) < ($1.row, $1.col) } }

    func reload() {
        guard let next = owner.model.table(id: id) else { return }
        let structure = { (t: DocTable?) in t.map { [$0.rows, $0.cols] + $0.cells.flatMap { [$0.row, $0.col, $0.rowSpan, $0.colSpan] } } }
        let focused = focusedCell.map { ($0.row, $0.col, $0.selectedRange) }
        if structure(next) != structure(table) {
            table = next
            cells.forEach { $0.removeFromSuperview() }
            cells = next.cells.map { cell in
                let view = DocCellView(usingTextLayoutManager: true)
                view.row = Int(cell.row); view.col = Int(cell.col)
                view.rowSpan = Int(cell.rowSpan); view.colSpan = Int(cell.colSpan)
                view.delegate = self
                view.table = self
                view.isEditable = owner.editor?.store.role.edits == true
                if view.isEditable { view.inputAccessoryView = owner.editor?.bar }
                grid.addSubview(view)
                return view
            }
        }
        table = next
        for (view, cell) in zip(cells, next.cells) {
            let text = Self.attributed(cell.runs, header: cell.row == 0)
            if view.attributedText.string != text.string || !view.isFirstResponder {
                let selection = view.selectedRange
                view.attributedText = text
                if view.isFirstResponder { view.selectedRange = NSRange(location: min(selection.location, text.length), length: 0) }
            } else {
                // Only the marks changed: attributes without touching the caret.
                view.textStorage.setAttributedString(text)
            }
        }
        if let focused, let cell = cells.first(where: { $0.row == focused.0 && $0.col == focused.1 }), !cell.isFirstResponder {
            cell.becomeFirstResponder()
            cell.selectedRange = NSRange(location: min(focused.2.location, cell.attributedText.length), length: 0)
        }
        restyle()
        setNeedsLayout()
    }

    func restyle() {
        let palette = PairxChatPalette.resolved(dark: traitCollection.userInterfaceStyle == .dark)
        layer.borderColor = palette.line.cgColor
        grid.backgroundColor = palette.line
        for cell in cells {
            cell.backgroundColor = cell.row == 0 ? .pairxSurface : .appBackground
            cell.textColor = .pairxText
            cell.accessibilityLabel = accessibilityName(of: cell)
        }
        if let table { for (view, cell) in zip(cells, table.cells) where !view.isFirstResponder { view.attributedText = Self.attributed(cell.runs, header: cell.row == 0) } }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { restyle() }
    }

    static func attributed(_ runs: [DocRun], header: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in runs {
            var attrs = run.attrs
            attrs.bold = attrs.bold || header; attrs.object = nil; attrs.block = nil
            var a = DocTextStyle.attributes(attrs, block: .paragraph, align: .left, marker: nil)
            a[.paragraphStyle] = NSParagraphStyle.default
            out.append(NSAttributedString(string: run.text, attributes: a))
        }
        return out
    }

    /// «Строка 2, Выручка» — VoiceOver reads the cell with its column's heading.
    private func accessibilityName(of cell: DocCellView) -> String {
        let heading = cells.first { $0.row == 0 && $0.col == cell.col }?.attributedText.string ?? ""
        if cell.row == 0 { return Strings.Docs.tableHeaderCell(cell.col + 1) }
        return heading.isEmpty ? Strings.Docs.tableCell(cell.row + 1, cell.col + 1) : Strings.Docs.tableCellUnder(cell.row + 1, heading)
    }

    // MARK: Layout

    /// Columns share the width, none narrower than a short word at the current text size: more columns scroll sideways.
    private func columnWidths(_ width: CGFloat) -> [CGFloat] {
        guard let table, table.cols > 0 else { return [] }
        let n = CGFloat(table.cols)
        let minimum = UIFontMetrics(forTextStyle: .body).scaledValue(for: 96)
        let w = max((width - line * (n + 1)) / n, minimum)
        return Array(repeating: w, count: Int(table.cols))
    }

    private func rowHeights(_ width: CGFloat) -> [CGFloat] {
        guard let table else { return [] }
        let widths = columnWidths(width)
        let minimum = UIFontMetrics(forTextStyle: .body).scaledValue(for: 40)
        var heights = Array(repeating: minimum, count: Int(table.rows))
        for cell in cells where cell.rowSpan == 1 && cell.row < heights.count {
            let w = span(widths, cell.col, cell.colSpan)
            heights[cell.row] = max(heights[cell.row], ceil(cell.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height))
        }
        return heights
    }

    private func span(_ sizes: [CGFloat], _ from: Int, _ count: Int) -> CGFloat {
        let end = min(from + count, sizes.count)
        guard from < end else { return 0 }
        return sizes[from..<end].reduce(0, +) + line * CGFloat(end - from - 1)
    }

    /// On paper (DocPaper): each row's band in this view, from the line above it to its bottom; the last one takes the
    /// closing line too. Rows a merged cell spans are one band: a page never cuts through a cell. The first is the
    /// header row, repeated at the top of a page the table goes on to.
    func paperRows() -> [Range<CGFloat>] {
        let heights = rowHeights(bounds.width)
        guard !heights.isEmpty else { return [0..<bounds.height] }
        var joined = Set<Int>()
        for cell in cells where cell.rowSpan > 1 { for r in cell.row..<min(cell.row + cell.rowSpan - 1, heights.count - 1) { joined.insert(r) } }
        var bands: [Range<CGFloat>] = []
        var y: CGFloat = 0, start: CGFloat = 0
        for (r, h) in heights.enumerated() {
            y += line + h
            if joined.contains(r) { continue }
            bands.append(start..<y)
            start = y
        }
        bands[bands.count - 1] = bands[bands.count - 1].lowerBound..<max(bounds.height, y + line)
        return bands
    }

    /// The width of the grid's lines: a page ending inside the table keeps the line under its last row.
    var gridLine: CGFloat { line }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let heights = rowHeights(width)
        return heights.reduce(0, +) + line * CGFloat(heights.count + 1)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let widths = columnWidths(bounds.width), heights = rowHeights(bounds.width)
        let total = CGSize(width: widths.reduce(0, +) + line * CGFloat(widths.count + 1),
                           height: heights.reduce(0, +) + line * CGFloat(heights.count + 1))
        scroll.frame = bounds
        scroll.contentSize = total
        grid.frame = CGRect(origin: .zero, size: total)
        for cell in cells {
            let x = line + span(widths, 0, cell.col) + (cell.col > 0 ? line : 0)
            let y = line + span(heights, 0, cell.row) + (cell.row > 0 ? line : 0)
            cell.frame = CGRect(x: x, y: y, width: span(widths, cell.col, cell.colSpan), height: span(heights, cell.row, cell.rowSpan))
        }
        if abs(bounds.width - lastWidth) > 0.5 { lastWidth = bounds.width }
    }

    // MARK: Editing a cell

    func focus(row: Int, col: Int) {
        guard let cell = cells.first(where: { $0.row == row && $0.col == col }) else { return }
        cell.becomeFirstResponder()
        cell.selectedRange = NSRange(location: cell.attributedText.length, length: 0)
        scroll.scrollRectToVisible(cell.frame, animated: true)
    }

    /// The next cell in reading order (Tab and Return), or the text after the table.
    func move(from cell: DocCellView, forward: Bool) {
        let ordered = cells.sorted { ($0.row, $0.col) < ($1.row, $1.col) }
        guard let i = ordered.firstIndex(of: cell) else { return }
        let j = forward ? i + 1 : i - 1
        if ordered.indices.contains(j) {
            focus(row: ordered[j].row, col: ordered[j].col)
        } else if forward {
            owner.editor?.leaveTable(id, forward: true)
        }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let cell = textView as? DocCellView, owner.editor?.store.role.edits == true else { return false }
        if text == "\n" { move(from: cell, forward: true); return false }
        do {
            try owner.model.cellReplace(id: id, row: UInt32(cell.row), col: UInt32(cell.col), from: UInt32(range.location),
                                        to: UInt32(NSMaxRange(range)), text: text)
        } catch { return false }
        // Own edit: the cell already shows it; the change event is dropped here, a co-author's comes through `reload`.
        owner.editor?.dropOwnTableChange(id)
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        let before = bounds.height
        if abs(fittingHeight(width: bounds.width) - before) > 0.5 { owner.relayout(id) }
        setNeedsLayout()
        owner.editor?.onSelection?()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        if let cell = textView as? DocCellView {
            scroll.scrollRectToVisible(cell.frame, animated: true)
            // The cell with the caret has a frame in the text's colour (as Numbers and Notes mark it).
            cell.layer.borderWidth = 2
            cell.layer.borderColor = UIColor.pairxText.resolvedColor(with: traitCollection).cgColor
        }
        owner.editor?.onSelection?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        textView.layer.borderWidth = 0
        owner.editor?.onSelection?()
    }

    // MARK: Table actions (the keyboard bar in table mode)

    func edit(_ edit: DocTableEdit) {
        try? owner.model.tableEdit(id: id, edit: edit)
        owner.editor?.pull()
    }
}

/// One cell: its own text view on TextKit 2, the model's undo, Tab to the next cell.
final class DocCellView: UITextView {
    var row = 0, col = 0, rowSpan = 1, colSpan = 1
    weak var table: DocTableView?

    /// The document's undo (the model's), not the cell's own.
    override var undoManager: UndoManager? { table?.documentUndo ?? super.undoManager }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isScrollEnabled = false
        adjustsFontForContentSizeCategory = true
        textContainerInset = UIEdgeInsets(top: 9, left: 6, bottom: 9, right: 6)
        tintColor = .pairxText
        smartInsertDeleteType = .no
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var keyCommands: [UIKeyCommand]? {
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(nextCell))
        let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previousCell))
        tab.wantsPriorityOverSystemBehavior = true
        back.wantsPriorityOverSystemBehavior = true
        return [tab, back]
    }

    @objc private func nextCell() { table?.move(from: self, forward: true) }
    @objc private func previousCell() { table?.move(from: self, forward: false) }
}

// MARK: - Picture

/// A picture on the text's width: tap for «Подпись», «Заменить», «Удалить»; its caption under it.
final class DocImageView: UIView, DocSizedObject {
    let id: String
    private unowned let owner: DocAttachments
    private let button = UIButton(type: .custom)
    /// What VoiceOver's «Изображения» rotor lands on: the picture's button with its caption and actions.
    var focusTarget: UIView { button }
    private let picture = UIImageView()
    private let caption = UILabel()
    private var ref: DocImageRef?
    private var loaded: String?
    /// The picture being read (true: it is there): printing waits for it (DocPaper).
    private(set) var loading: Task<Bool, Never>?
    /// On paper, a picture that is not here is an empty frame (its caption stays under it), not the screen's grey stand-in.
    func emptyFrame() {
        picture.image = nil
        picture.backgroundColor = .clear
        picture.layer.borderWidth = 1
        picture.layer.borderColor = UIColor.pairxMuted.resolvedColor(with: traitCollection).cgColor
    }

    /// What the picture is called for people: its caption, or «Фото».
    var title: String { (ref?.alt.isEmpty ?? true) ? Strings.Docs.picture : ref?.alt ?? Strings.Docs.picture }

    init(id: String, owner: DocAttachments) {
        self.id = id
        self.owner = owner
        super.init(frame: .zero)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = 12
        picture.layer.cornerCurve = .continuous
        picture.backgroundColor = .pairxSurface
        picture.tintColor = .pairxMuted
        button.addSubview(picture)
        picture.isUserInteractionEnabled = false
        button.showsMenuAsPrimaryAction = true
        addSubview(button)
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = .pairxMuted
        caption.numberOfLines = 0
        caption.textAlignment = .center
        addSubview(caption)
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reload() {
        ref = owner.model.image(id: id)?.image
        caption.text = ref?.alt
        caption.isHidden = ref?.alt.isEmpty ?? true
        button.accessibilityLabel = (ref?.alt.isEmpty ?? true) ? Strings.Docs.picture : ref?.alt
        button.accessibilityHint = Strings.Docs.pictureHint
        button.menu = menu()
        if let ref, loaded != ref.blob {
            loaded = ref.blob
            picture.image = UIImage(systemName: "photo")
            picture.contentMode = .center
            loading = Task { [weak self] in
                guard let self, let image = await self.owner.image(for: ref) else { return false }
                self.picture.contentMode = .scaleAspectFill
                self.picture.image = image
                return true
            }
        }
        setNeedsLayout()
    }

    private func menu() -> UIMenu? {
        guard owner.editor?.store.role.edits == true else { return nil }
        let id = id
        return UIMenu(children: [
            UIAction(title: Strings.Docs.caption, image: UIImage(systemName: "text.below.photo")) { [weak self] _ in self?.askCaption() },
            UIAction(title: Strings.Docs.replacePicture, image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                self?.owner.editor?.deleteObject(id: id)
                self?.owner.editor?.pickPhoto()
            },
            UIAction(title: Strings.Docs.deletePicture, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.owner.editor?.deleteObject(id: id)
            },
        ])
    }

    private func askCaption() {
        let alert = UIAlertController(title: Strings.Docs.caption, message: nil, preferredStyle: .alert)
        alert.addTextField { [ref] in $0.text = ref?.alt; $0.autocapitalizationType = .sentences }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Docs.saveCaption, style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            try? self.owner.model.setImageAlt(id: self.id, alt: alert?.textFields?.first?.text ?? "")
            self.owner.editor?.pull()
        })
        owner.editor?.present?(alert)
    }

    private func pictureHeight(width: CGFloat) -> CGFloat {
        guard let ref, ref.width > 0 else { return width * 0.6 }
        // Tall pictures stop at 1.25 of the width, as in Notes: the rest is cropped.
        return min(width * CGFloat(ref.height) / CGFloat(ref.width), width * 1.25)
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let captionHeight = caption.isHidden ? 0 : ceil(caption.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height) + 6
        return pictureHeight(width: width) + captionHeight + 4
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = pictureHeight(width: bounds.width)
        button.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        picture.frame = button.bounds
        caption.frame = CGRect(x: 0, y: h + 6, width: bounds.width, height: max(0, bounds.height - h - 6))
    }
}

extension DocEditorView {
    /// From the last cell on: the caret goes to the paragraph after the table.
    func leaveTable(_ id: String, forward: Bool) {
        var found: Int?
        storage.enumerateAttribute(.docObject, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value as? String == id { found = range.location; stop.pointee = true }
        }
        guard let at = found else { return }
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: min(at + 2, max(storage.length - 1, 0)), length: 0)
    }

    /// A cell's own edit is already on screen: its change event is not shown again.
    func dropOwnTableChange(_ id: String) {
        let changes = model.takeChanges().filter {
            if case .table(.local, id) = $0 { return false }
            return true
        }
        if !changes.isEmpty { show(changes, own: false) }
    }
}

// MARK: - Divider

/// «Разделитель»: a hairline across the column with air around it.
final class DocDividerView: UIView, DocSizedObject {
    private let line = UIView()

    init() {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = Strings.Docs.divider
        addSubview(line)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func restyle() { line.backgroundColor = PairxChatPalette.resolved(dark: traitCollection.userInterfaceStyle == .dark).line }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { restyle() }
    }

    func fittingHeight(width: CGFloat) -> CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 16) }

    override func layoutSubviews() {
        super.layoutSubviews()
        line.frame = CGRect(x: 0, y: (bounds.height / 2).rounded(), width: bounds.width, height: 1)
    }
}
