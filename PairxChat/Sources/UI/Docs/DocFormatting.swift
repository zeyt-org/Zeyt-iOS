import SwiftUI
import UIKit

/// «Aa»: the paragraph's style, bold, italic, underline, strikethrough, lists, indent and
/// alignment. On iOS 18 and later — the system's formatting panel (`UITextFormattingViewController`) with Zeyt's styles;
/// before — a sheet of the same arrangement. Typeface and colours are the selection's: in its edit menu
/// («Оформление»), because the system panel offers any font and any colour and the model keeps three and nine.
extension DocEditorView {
    func showFormatting() {
        if #available(iOS 18.0, *) {
            let formatting = DocSystemFormatting(editor: self)
            formattingHolder = formatting
            // Monochrome, as the rest of Zeyt, not the system blue: the text's colour on the light theme; on the dark
            // one the muted grey, because the panel draws the chosen item's symbol white over the tint.
            formatting.controller.view.tintColor = UIColor { traits in
                traits.userInterfaceStyle == .dark ? .pairxMuted.resolvedColor(with: traits) : .pairxText.resolvedColor(with: traits)
            }
            present?(formatting.controller)
        } else {
            let sheet = UIHostingController(rootView: DocFormattingSheet(editor: self))
            sheet.sheetPresentationController?.detents = [.medium(), .large()]
            sheet.sheetPresentationController?.prefersGrabberVisible = true
            present?(sheet)
        }
    }

    /// The paragraph's kind without toggling (the sheet shows the current one as chosen).
    func applyBlock(_ kind: DocBlockKind) {
        guard store.role.edits else { return }
        let current = selectionState.block
        let block = DocBlock(kind: kind, depth: kind.isListKind ? current.depth : 0)
        let selection = textView.selectedRange
        try? model.setBlock(from: UInt32(selection.location), to: UInt32(NSMaxRange(selection)), block: block)
        pull()
        textView.selectedRange = selection
    }
}

enum DocStyleKey: String, CaseIterable {
    case title, heading, subheading, body, quote, code

    var kind: DocBlockKind {
        switch self {
        case .title: return .heading(level: 1)
        case .heading: return .heading(level: 2)
        case .subheading: return .heading(level: 3)
        case .body: return .paragraph
        case .quote: return .quote
        case .code: return .code
        }
    }

    init?(_ block: DocBlock) {
        switch block.kind {
        case .heading(1): self = .title
        case .heading(2): self = .heading
        case .heading: self = .subheading
        case .paragraph: self = .body
        case .quote: self = .quote
        case .code: self = .code
        case .bullet, .numbered, .task: return nil
        }
    }

    var title: String {
        switch self {
        case .title: return Strings.Docs.styleTitle
        case .heading: return Strings.Docs.styleHeading
        case .subheading: return Strings.Docs.styleSubheading
        case .body: return Strings.Docs.styleBody
        case .quote: return Strings.Docs.styleQuote
        case .code: return Strings.Docs.styleCode
        }
    }
}

@available(iOS 18.0, *)
@MainActor final class DocSystemFormatting: NSObject, UITextFormattingViewController.Delegate {
    let controller: UITextFormattingViewController
    private weak var editor: DocEditorView?

    init(editor: DocEditorView) {
        self.editor = editor
        let groups: [UITextFormattingViewController.ComponentGroup] = [
            .group([.component(.formattingStyles, .automatic)]),
            .group([.component(.fontAttributes, .regular)]),
            .group([.component(.listStyles, .regular), .component(.textIndentation, .regular)]),
            .group([.component(.textAlignment, .regular)]),
        ]
        let config = UITextFormattingViewController.Configuration(groups: groups)
        config.formattingStyles = DocStyleKey.allCases.map { key in
            UITextFormattingViewController.FormattingStyle(
                styleKey: key.rawValue, title: LocalizedStringResource(String.LocalizationValue(key.title)),
                attributes: [.font: DocTextStyle.font(DocBlock(kind: key.kind, depth: 0), attrs: .plain)])
        }
        controller = UITextFormattingViewController(configuration: config)
        super.init()
        controller.delegate = self
        describe()
    }

    /// What the selection is, so the panel shows it chosen.
    private func describe() {
        guard let editor else { return }
        var descriptor = UITextFormattingViewController.FormattingDescriptor()
        let state = editor.selectionState
        let block = state.block
        descriptor.fonts = [DocTextStyle.font(.paragraph, attrs: DocAttrs.with(bold: state.bold, italic: state.italic))]
        descriptor.underlinePresent = state.underline
        descriptor.strikethroughPresent = state.strike
        let natural: NSTextAlignment
        switch state.align {
        case .left: natural = .left
        case .center: natural = .center
        case .right: natural = .right
        case .justify: natural = .justified
        }
        descriptor.textAlignments = [UITextFormattingViewController.TextAlignment(nsTextAlignment: natural)]
        descriptor.formattingStyleKey = DocStyleKey(block)?.rawValue
        switch block.kind {
        case .bullet: descriptor.textLists = [.disc]
        case .numbered: descriptor.textLists = [.decimal]
        default: descriptor.textLists = []
        }
        controller.formattingDescriptor = descriptor
    }

    func textFormattingViewController(_ viewController: UITextFormattingViewController, didChangeValue changeValue: UITextFormattingViewController.ChangeValue) {
        guard let editor else { return }
        switch changeValue {
        case .formattingStyle(let key):
            if let style = DocStyleKey(rawValue: key) { editor.applyBlock(style.kind) }
        case .textList(let list):
            switch list {
            case .decimal?: editor.applyBlock(.numbered)
            case nil: editor.applyBlock(.paragraph)
            default: editor.applyBlock(.bullet)
            }
        case .increaseIndentation: editor.indent(1)
        case .decreaseIndentation: editor.indent(-1)
        case .bold(let on): editor.set(.bold, on: on)
        case .italic(let on): editor.set(.italic, on: on)
        case .underline(let on): editor.set(.underline, on: on)
        case .strikethrough(let on): editor.set(.strike, on: on)
        case .textAlignment(let alignment):
            switch alignment.nsTextAlignment {
            case .center: editor.setAlign(.center)
            case .right: editor.setAlign(.right)
            case .justified: editor.setAlign(.justify)
            default: editor.setAlign(.left)
            }
        default: break
        }
        describe()
    }

    func textFormattingDidFinish(_ viewController: UITextFormattingViewController) {
        editor?.formattingHolder = nil
    }
}

/// «Aa» before iOS 18: the styles as large samples, then lists and indent (Pages' brush, Docs' «Текст»).
struct DocFormattingSheet: View {
    let editor: DocEditorView
    @State private var state: DocEditorView.Selection
    private var block: DocBlock { state.block }
    @Environment(\.dismiss) private var dismiss

    init(editor: DocEditorView) {
        self.editor = editor
        _state = State(initialValue: editor.selectionState)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(DocStyleKey.allCases, id: \.self) { key in
                        Button {
                            editor.applyBlock(key.kind)
                            refresh()
                        } label: {
                            HStack {
                                Text(key.title).font(font(key)).foregroundStyle(Color(uiColor: .pairxText))
                                Spacer()
                                if DocStyleKey(block) == key { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: .pairxText)) }
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityAddTraits(DocStyleKey(block) == key ? .isSelected : [])
                    }
                }
                Section {
                    HStack(spacing: 0) {
                        markButton("bold", Strings.Docs.bold, \.bold, .bold)
                        markButton("italic", Strings.Docs.italic, \.italic, .italic)
                        markButton("underline", Strings.Docs.underline, \.underline, .underline)
                        markButton("strikethrough", Strings.Docs.strikethrough, \.strike, .strike)
                    }
                    Picker(Strings.Docs.alignment, selection: Binding(get: { state.align }, set: { editor.setAlign($0); refresh() })) {
                        Image(systemName: "text.alignleft").accessibilityLabel(Strings.Docs.alignLeft).tag(DocAlign.left)
                        Image(systemName: "text.aligncenter").accessibilityLabel(Strings.Docs.alignCenter).tag(DocAlign.center)
                        Image(systemName: "text.alignright").accessibilityLabel(Strings.Docs.alignRight).tag(DocAlign.right)
                        Image(systemName: "text.justify").accessibilityLabel(Strings.Docs.alignJustify).tag(DocAlign.justify)
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    listRow(Strings.Docs.bulletList, "list.bullet", .bullet)
                    listRow(Strings.Docs.numberedList, "list.number", .numbered)
                    listRow(Strings.Docs.taskList, "checklist", .task(done: false))
                    HStack {
                        Button { editor.indent(-1); refresh() } label: {
                            Label(Strings.Docs.outdent, systemImage: "decrease.indent").frame(maxWidth: .infinity, minHeight: 44)
                        }
                        Divider()
                        Button { editor.indent(1); refresh() } label: {
                            Label(Strings.Docs.indent, systemImage: "increase.indent").frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color(uiColor: .pairxText))
                }
            }
            .navigationTitle(Strings.Docs.formatting)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(Strings.Common.close)
                        .tint(.primary)
                }
            }
        }
    }

    private func font(_ key: DocStyleKey) -> Font {
        switch key {
        case .title: return .title.bold()
        case .heading: return .title2.weight(.semibold)
        case .subheading: return .title3.weight(.semibold)
        case .body: return .body
        case .quote: return .body.italic()
        case .code: return .system(.callout, design: .monospaced)
        }
    }

    private func refresh() { state = editor.selectionState }

    private func markButton(_ symbol: String, _ title: String, _ key: KeyPath<DocEditorView.Selection, Bool>, _ mark: DocMark) -> some View {
        let on = state[keyPath: key]
        return Button {
            editor.set(mark, on: !on)
            refresh()
        } label: {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(on ? Color(uiColor: .pairxText).opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color(uiColor: .pairxText))
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func listRow(_ title: String, _ symbol: String, _ kind: DocBlockKind) -> some View {
        let chosen: Bool
        switch (block.kind, kind) {
        case (.bullet, .bullet), (.numbered, .numbered), (.task, .task): chosen = true
        default: chosen = false
        }
        return Button {
            editor.applyBlock(chosen ? .paragraph : kind)
            refresh()
        } label: {
            HStack {
                Label(title, systemImage: symbol).foregroundStyle(Color(uiColor: .pairxText))
                Spacer()
                if chosen { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: .pairxText)) }
            }
            .frame(minHeight: 44)
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
