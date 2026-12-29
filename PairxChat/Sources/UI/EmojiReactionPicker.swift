import SwiftUI

/// The reaction picker's catalog from the app bundle (PairxEmoji/emoji.tsv, from assets/emoji), read once.
enum EmojiLibrary {
    static let shared: EmojiCatalog = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("PairxEmoji/emoji.tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return EmojiCatalog.parse("") }
        return EmojiCatalog.parse(text)
    }()
}

/// «+» on the reaction bar: search, the reactions used lately and every emoji by category, with the
/// categories along the bottom to jump between. My reactions on the message are marked; a tap on one takes it off.
struct EmojiReactionPicker: View {
    let mine: Set<String>
    /// «Реакция» over a message; the sticker editor says «Эмодзи».
    var title = Strings.Reactions.title
    let close: () -> Void
    let pick: (String) -> Void
    @State private var query = ""
    private let recents = EmojiRecents.list()
    private let catalog = EmojiLibrary.shared
    private static let recentID = -1
    private static let symbols = ["face.smiling", "pawprint", "fork.knife", "soccerball", "car", "lightbulb", "heart", "flag"]
    private let columns = [GridItem(.adaptive(minimum: 44, maximum: 56), spacing: 2)]
    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
                        if !term.isEmpty {
                            let found = catalog.find(term)
                            Section { cells(found, in: "found") } header: { header(found.isEmpty ? Strings.ChatList.noResults : Strings.Reactions.results) }
                        } else {
                            if !recents.isEmpty {
                                Section { cells(recents, in: "recent") } header: { header(Strings.Reactions.recent) }.id(Self.recentID)
                            }
                            ForEach(catalog.groups) { group in
                                Section { cells(group.emoji, in: String(group.id)) } header: { header(group.title) }.id(group.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 12)
                }
                .scrollDismissesKeyboard(.immediately)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if term.isEmpty && !catalog.groups.isEmpty { categories(proxy).padding(.bottom, 6) }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.Reactions.search)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel, action: close) } }
        }
        .pairxTint()
    }

    /// The picker in a sheet over the chat, half height first; it closes itself before `pick`.
    static func sheet(mine: Set<String>, dark: Bool, title: String = Strings.Reactions.title, pick: @escaping (String) -> Void) -> UIViewController {
        let sheet = UIHostingController(rootView: AnyView(EmptyView()))
        sheet.rootView = AnyView(EmojiReactionPicker(mine: mine, title: title, close: { [weak sheet] in if let sheet, !sheet.isBeingDismissed { sheet.presentingViewController?.dismiss(animated: true) } }) { [weak sheet] emoji in
            // The chat re-renders on the reaction; it is sent once the sheet has gone, as «Новый чат» opens a dialog.
            // A second tap while it goes down would put the reaction and take it off again.
            guard let sheet, !sheet.isBeingDismissed, let presenter = sheet.presentingViewController else { return }
            presenter.dismiss(animated: true) { pick(emoji) }
        }.environment(\.colorScheme, dark ? .dark : .light))
        sheet.overrideUserInterfaceStyle = dark ? .dark : .light
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        return sheet
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color.friendsMuted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 4)
    }

    /// An emoji may be both recent and in its category: identities are per section, or the grid would show it once.
    private func cells(_ emoji: [String], in section: String) -> some View {
        ForEach(emoji.map { (id: section + ":" + $0, value: $0) }, id: \.id) { item in
            let value = item.value
            Button { pick(value) } label: {
                Text(value).font(.system(size: 30)).frame(width: 44, height: 44)
                    .background(Circle().fill(Color.friendsAccent.opacity(mine.contains(value) ? 0.22 : 0)))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(mine.contains(value) ? .isSelected : [])
        }
    }

    /// Recent first, then each category; a tap scrolls to it.
    private func categories(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            if !recents.isEmpty { category("clock", Strings.Reactions.recent, id: Self.recentID, proxy) }
            ForEach(catalog.groups) { group in
                category(Self.symbols[min(group.id, Self.symbols.count - 1)], group.title, id: group.id, proxy)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .friendsGlass()
        .padding(.horizontal, 12)
    }
    private func category(_ symbol: String, _ title: String, id: Int, _ proxy: ScrollViewProxy) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) } } label: {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Color.friendsMuted)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
