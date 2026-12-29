import SwiftUI
import UIKit

/// «Сейчас в документе»: who is here, in their colours, «Перейти» to their place, and «Показывать
/// курсоры».
struct DocPeopleSheet: View {
    @ObservedObject var store: DocEditorStore
    let go: (DocCoauthor) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.coauthors) { presence in
                        HStack(spacing: 12) {
                            DocFace(person: presence, size: 36)
                            Text(presence.name).foregroundStyle(Color(uiColor: .pairxText))
                            Circle().fill(Color(uiColor: DocTextStyle.personColor(presence.seed))).frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                            Spacer()
                            Button(Strings.Docs.goTo) { go(presence) }
                                .rowButton(prominent: false)
                                .accessibilityLabel(Strings.Docs.goToPerson(presence.name))
                        }
                        .frame(minHeight: 44)
                    }
                }
                Section {
                    Toggle(Strings.Docs.showCursors, isOn: $store.showsCursors)
                }
            }
            .pairxTint()
            .navigationTitle(Strings.Docs.peopleTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Strings.Common.close).tint(.primary)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// «Оглавление»: the headings, a tap goes there (Docs «Структура документа», Word «Навигация»).
struct DocOutlineSheet: View {
    let model: DocTextModel
    let go: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // An empty heading (a new document's title line before anything is typed) is no entry: nothing to go to.
        let headings = model.outline().filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        NavigationStack {
            Group {
                if headings.isEmpty {
                    // Whole lines on the largest text: centred while it fits, scrolled once it does not.
                    let empty = VStack(spacing: 8) {
                        Text(Strings.Docs.outlineEmptyTitle).font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(Strings.Docs.outlineEmptyMessage).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(32)
                    ViewThatFits(in: .vertical) {
                        empty.frame(maxWidth: .infinity, maxHeight: .infinity)
                        ScrollView { empty.frame(maxWidth: .infinity) }
                    }
                } else {
                    List(headings, id: \.at) { heading in
                        Button {
                            dismiss()
                            go(Int(heading.at))
                        } label: {
                            Text(heading.text)
                                .font(heading.level == 1 ? .headline : .body)
                                .foregroundStyle(Color(uiColor: .pairxText))
                                .padding(.leading, CGFloat(Int(heading.level) - 1) * 16)
                                .frame(minHeight: 36, alignment: .leading)
                        }
                        .accessibilityLabel(Strings.Docs.headingLevel(Int(heading.level), heading.text))
                    }
                }
            }
            .navigationTitle(Strings.Docs.outline)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Strings.Common.close).tint(.primary)
                }
            }
        }
        // On the accessibility sizes the sheet opens whole, as the system's own sheets do: half of it hides the hint.
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
}

/// «Сведения»: the counts, and the one phrase about who can open it (the design notes — no lock anywhere else).
struct DocInfoSheet: View {
    @ObservedObject var store: DocEditorStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let text = store.model.plainText().replacingOccurrences(of: "\u{FFFC}", with: "")
        let words = text.split { $0.isWhitespace || $0.isNewline }.filter { $0.contains { $0.isLetter || $0.isNumber } }.count
        let characters = text.filter { !$0.isNewline }.count
        NavigationStack {
            List {
                Section {
                    LabeledContent(Strings.Docs.words, value: words.formatted())
                    LabeledContent(Strings.Docs.characters, value: characters.formatted())
                } footer: {
                    Text(Strings.Docs.onlyMembers)
                }
            }
            .navigationTitle(store.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Strings.Common.close).tint(.primary)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

extension DocEditorView {
    /// The role may change while the document is open: no caret and no bar for «Просмотр».
    func roleChanged() {
        let edits = store.role.edits
        guard textView.isEditable != edits else { return }
        textView.isEditable = edits
        textView.inputAccessoryView = edits ? bar : nil
        if !edits { window?.endEditing(true) }
        for table in attachments.tables.values { table.reload() }
    }
}
