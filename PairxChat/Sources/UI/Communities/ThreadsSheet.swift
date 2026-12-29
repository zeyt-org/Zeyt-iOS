import SwiftUI

/// «Ветки» of a community's chat, as Discord's threads list: those going on, the
/// liveliest first, and the archive; each with its root's author and words, its count and its news for a follower.
/// Tapping one opens it over the chat.
struct ThreadsSheet: View {
    let session: ChatSession
    @Environment(\.dismiss) private var dismiss
    @State private var archived = false
    @State private var threads: [ThreadInfo]?
    @State private var roots: [String: Message] = [:]
    @State private var error: String?

    private var store: ChatStore { session.store }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(Strings.ChatSearch.threads, selection: $archived) {
                        Text(Strings.Threads.active).tag(false)
                        Text(Strings.Threads.archived).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if let error {
                    Section {
                        VStack(spacing: 8) {
                            PairxAnimationImage(animation: .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                            Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button(Strings.Common.retry) { Task { await load() } }
                        }.frame(maxWidth: .infinity).padding(.vertical, 16)
                    }.listRowBackground(Color.clear)
                } else if let threads {
                    if threads.isEmpty {
                        Section {
                            VStack(spacing: 8) {
                                PairxAnimationImage(animation: .sign).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                                Text(archived ? Strings.Threads.archiveEmpty : Strings.Threads.empty)
                                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }.frame(maxWidth: .infinity).padding(.vertical, 16)
                        }.listRowBackground(Color.clear)
                    } else {
                        Section {
                            ForEach(threads, id: \.root_id) { thread in
                                Button { store.openThread(thread); dismiss() } label: { row(thread) }.buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }.listRowBackground(Color.clear)
                }
            }
            .navigationTitle(Strings.ChatSearch.threads)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
            .onAppear { if threads == nil { recall(archived) } }
            .onChange(of: archived) { now in error = nil; recall(now) }
            .task(id: archived) { await load() }
            .refreshable { await load() }
        }
    }

    private struct Known { let threads: [ThreadInfo], roots: [String: Message] }
    /// The chat's own list: `threads` asks for the open one.
    private func key(_ archived: Bool) -> String { "threads:\(store.selected?.id ?? ""):\(archived)" }
    private func recall(_ archived: Bool) {
        let known = store.memory.recall(key(archived), as: Known.self)
        threads = known?.threads; roots = known?.roots ?? [:]
    }

    private func load() async {
        let asked = archived, key = key(archived)
        do {
            let found = try await store.threads(archived: asked)
            // Switched meanwhile: the other list's answer is not shown under this one's name.
            guard asked == archived else { return }
            threads = found.threads
            roots = Dictionary(found.roots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            store.memory.keep(Known(threads: found.threads, roots: roots), key)
            error = nil
        } catch {
            guard asked == archived, threads == nil else { return }
            self.error = (error as? ChatError)?.message ?? Strings.Threads.loadFailed
        }
    }

    private func row(_ thread: ThreadInfo) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: thread.locked ? "lock.fill" : "bubble.left.and.bubble.right.fill")
                .font(.body).foregroundStyle(Color.friendsAccent).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.title).font(.body.weight(.semibold)).foregroundStyle(Color.friendsText).lineLimit(1)
                    Spacer(minLength: 8)
                    if thread.unread_count > 0 {
                        Text(thread.unread_count > 99 ? "99+" : "\(thread.unread_count)")
                            .font(.caption.weight(.semibold)).foregroundStyle(Color.friendsOnAccentFill)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.friendsAccentFill))
                    }
                }
                if let root = roots[thread.root_id] {
                    Text(author(root) + ": " + PreviewMark.plain(messageText(root))).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(Strings.Threads.messageDeleted).font(.subheadline).italic().foregroundStyle(.secondary)
                }
                Text(ChatThreadCell.detail(thread) + (thread.following ? "" : Strings.Threads.notFollowing)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Strings.Chat.openThread)
    }

    private func author(_ m: Message) -> String { m.sender_id == store.selfID ? Strings.Chat.you : m.sender_name ?? Strings.ChatSearch.member }
}
