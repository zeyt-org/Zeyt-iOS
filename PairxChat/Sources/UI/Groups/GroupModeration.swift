import SwiftUI

// Moderation in a group (4.1–4.2): the term of a restriction or a ban, and Telegram's «Удалить» on
// someone else's message for a moderator — the message, everything its author wrote, a restriction or a ban and a
// spam report in one action. The server checks every right; the sheet only offers what the reader may do.

/// The term of a restriction or a ban: a day, a week, a month, for good, or a date.
struct RestrictionTermPicker: View {
    /// One of `RestrictionText.terms` by index, or nil for a date of one's own.
    @Binding var preset: Int?
    @Binding var custom: Date
    var body: some View {
        ForEach(RestrictionText.terms.indices, id: \.self) { index in
            choice(RestrictionText.terms[index].title, selected: preset == index) { preset = index }
        }
        choice(Strings.Invite.chooseDate, selected: preset == nil) { preset = nil }
        if preset == nil {
            DatePicker(Strings.Invite.until, selection: $custom, in: Date().addingTimeInterval(60)...Date().addingTimeInterval(366 * 86_400))
                .environment(\.locale, AppLanguage.locale)
        }
    }
    /// When the term ends; nil is for good.
    static func until(preset: Int?, custom: Date, now: Date = Date()) -> Date? {
        if let preset { return RestrictionText.terms[preset].seconds.map { now.addingTimeInterval($0) } }
        return custom
    }
    static var forever: Int? { RestrictionText.terms.firstIndex { $0.seconds == nil } }
    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(title).foregroundStyle(Color.friendsText); Spacer(); if selected { Image(systemName: "checkmark").foregroundStyle(Color.friendsAccent) } }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// «Удалить сообщение» for a moderator: delete this message, or everything its author wrote here;
/// block or restrict them; report the message as spam. One request: all of it happens or none.
struct GroupModerationSheet: View {
    enum Punishment: Hashable { case ban, restrict }
    let session: ChatSession
    let conversation: Conversation
    let message: Message
    @Environment(\.dismiss) private var dismiss
    @State private var author: ChatGroupMember?
    @State private var allowed = 0
    @State private var loaded = false
    @State private var deleteAll = false
    @State private var report = false
    @State private var punish = false
    @State private var punishment: Punishment = .ban
    @State private var keeps = 0
    @State private var preset: Int? = RestrictionTermPicker.forever
    @State private var custom = Date().addingTimeInterval(86_400)
    @State private var busy = false
    @State private var error = ""

    private var store: ChatStore { session.store }
    private var name: String { author?.name ?? message.sender_name ?? Strings.ChatSearch.member }
    /// Admins are acted on only by the owner or by the admin who appointed them; the owner by nobody.
    private var reachable: Bool {
        guard let author else { return false }
        return author.role == "member" || (author.role == "admin" && (conversation.role == "owner" || author.appointed_by_me))
    }
    private var mayBan: Bool { GroupRights.has(conversation.rights, GroupRights.ban) && reachable }
    private var until: Date? { RestrictionTermPicker.until(preset: preset, custom: custom) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        FriendsAvatar(name: name, image: GroupAvatars.image(session.avatars.url(for: author?.mobile_account_id ?? message.sender_account_id)), size: 44, id: message.sender_id)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.headline).lineLimit(1)
                            Text(PreviewMark.plain(messageText(message))).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }.padding(.vertical, 2).accessibilityElement(children: .combine)
                }
                Section {
                    Toggle(Strings.Moderation.deleteAllFrom(name), isOn: $deleteAll)
                    if store.reportsSupported { Toggle(Strings.Moderation.reportSpam, isOn: $report) }
                    if mayBan { Toggle(Strings.Moderation.punish, isOn: $punish.animation()) }
                } footer: {
                    // Only of one the server told of: without its answer nothing is known of who may act on them.
                    if author != nil, !mayBan, GroupRights.has(conversation.rights, GroupRights.ban) {
                        Text(Strings.Moderation.onlyOwner)
                    }
                }
                if punish && mayBan {
                    Section {
                        Picker(Strings.Moderation.what, selection: $punishment) {
                            Text(Strings.Chat.block).tag(Punishment.ban)
                            if author?.role == "member" { Text(Strings.Group.restrict).tag(Punishment.restrict) }
                        }.pickerStyle(.segmented)
                        if punishment == .restrict {
                            ForEach(RestrictionText.rights, id: \.right) { item in
                                Toggle(item.title, isOn: Binding(get: { keeps & item.right != 0 }, set: { keeps = $0 ? keeps | item.right : keeps & ~item.right }))
                                    .disabled(allowed & item.right == 0)
                            }
                        }
                    } footer: {
                        Text(punishment == .ban ? Strings.Moderation.banNote(name)
                             : Strings.Moderation.restrictNote)
                    }
                    Section { RestrictionTermPicker(preset: $preset, custom: $custom) } header: { Text(Strings.Group.term) } footer: {
                        Text(until.map { Strings.Moderation.applies + RestrictionText.term($0) + "." } ?? Strings.Moderation.appliesUntilLifted)
                    }
                }
                if !error.isEmpty {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button(role: .destructive, action: submit) {
                        HStack { Spacer(); if busy { ProgressView() } else { Text(deleteAll ? Strings.Group.purge : Strings.Common.delete) }; Spacer() }
                    }.disabled(busy)
                }
            }
            .navigationTitle(Strings.Moderation.deleteMessage).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } } }
            .task {
                guard !loaded else { return }
                async let member = try? store.groupMember(conversation.id, user: message.sender_id)
                async let info = try? store.groupInfo(conversation.id)
                author = await member
                allowed = (await info)?.member_rights ?? 0
                keeps = allowed & ~GroupRights.send
                loaded = true
            }
        }.pairxTint()
    }

    private func submit() {
        guard !busy else { return }
        busy = true; error = ""
        let action: ChatStore.ModerationAction = !(punish && mayBan) ? .none : punishment == .ban ? .ban : .restrict(keep: keeps & allowed)
        Task {
            do {
                try await store.moderate(conversation.id, user: message.sender_id, message: message.id, deleteAll: deleteAll,
                                         action: action, until: action == .none ? nil : until, report: report)
                dismiss()
            } catch {
                self.error = (error as? ChatError)?.message ?? Strings.Invite.failed
            }
            busy = false
        }
    }
}
