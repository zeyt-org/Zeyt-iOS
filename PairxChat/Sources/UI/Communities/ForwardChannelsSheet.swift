import SwiftUI

/// «Переслать в…» a community: its chats and announcement feeds by category, as its page lists
/// them, the way Discord's «Share» picks a channel. Voice rooms are left out; a chat where I may not write is shown, greyed,
/// and not offered — the server would refuse it.
struct ForwardChannelsSheet: View {
    let store: ChatStore
    let spaceID: String
    let pick: (Space, SpaceSection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var space: Space?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(space?.title ?? Strings.Chat.forwardTo)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } } }
        }
        .task {
            if let known = store.space(spaceID) { space = known }
            do { space = try await store.loadSpace(spaceID) } catch { if space == nil { failed = true } }
        }
    }

    @ViewBuilder private var content: some View {
        if let space {
            List {
                ForEach(Array(groups(space).enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group.sections) { section in row(space, section) }
                    } header: {
                        if let category = group.category { Text(category.name) }
                    }
                }
            }
            .listStyle(.insetGrouped)
        } else if failed {
            Text(Strings.Chat.forwardChannelsFailed).font(.subheadline).foregroundStyle(Color.friendsMuted)
                .multilineTextAlignment(.center).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The chats a message may go to, by category; a category with none of them is not shown.
    private func groups(_ space: Space) -> [SpaceGroup] {
        SpaceLayout.groups(space).compactMap { group in
            let chats = group.sections.filter { !$0.isVoice && !$0.isCategory }
            return chats.isEmpty ? nil : SpaceGroup(category: group.category, sections: chats)
        }
    }

    private func row(_ space: Space, _ section: SpaceSection) -> some View {
        let writes = section.rights & SpaceRights.send != 0
        let (emoji, name) = CommunityKit.split(section.name)
        return Button {
            dismiss()
            pick(space, section)
        } label: {
            HStack(spacing: 12) {
                if let emoji { Text(emoji).font(.system(size: 20)).frame(width: 28) }
                else { Image(systemName: CommunityKit.icon(section)).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.friendsMuted).frame(width: 28) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body).foregroundStyle(Color.friendsText).lineLimit(1)
                    if !writes { Text(Strings.Chat.forwardReadOnly).font(.footnote).foregroundStyle(Color.friendsMuted) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .opacity(writes ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!writes)
        .accessibilityLabel([CommunityKit.kind(section) + " " + section.name, writes ? nil : Strings.Chat.forwardReadOnly].compactMap { $0 }.joined(separator: ", "))
    }
}
