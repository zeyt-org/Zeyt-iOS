import SwiftUI

// Adding people to a personal call: «Добавить» on the call's screen, the people
// of my personal chats to choose from, and the tiles of those the call rings.

extension CallStore {
    /// What the screen and the folded call name the call by: a call people were added to is named by who is in it.
    var shownTitle: String {
        guard kind == .party else { return title }
        let names = remotes.map(\.name)
        return names.isEmpty ? Strings.Calls.groupCall : names.joined(separator: ", ")
    }

    /// Whom the call rings now, as tiles beside those who are in it.
    var ringingTiles: [CallParticipant] {
        guard kind == .party else { return [] }
        let here = Set(everyone.map(\.userID))
        return ringing.filter { !here.contains($0.id) }.map {
            CallParticipant(id: CallRingingTile.prefix + $0.id, userID: $0.id, name: $0.name,
                            avatarURL: CallCenter.shared.avatarURL(account: $0.mobile_account_id), micOn: true)
        }
    }
}

extension CallCenter {
    /// «Добавить» is on the screen: the call can take more people now (`CallStore.mayAdd`).
    func addOffered(_ store: CallStore) -> Bool { store.mayAdd && store.everyone.count + store.ringing.count < 10 }

    func avatarURL(account: String?) -> String? { chatSession?.avatars.url(for: account) }

    /// Whom I may add: the people of my personal chats, as «Новый звонок» lists them, matching `query` when given.
    func addCandidates(_ query: String?) -> [ChatGroupMember] {
        guard let session = chatSession else { return [] }
        let term = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return session.store.conversations
            .filter { !$0.isGroup && !$0.is_saved && !$0.blocked && !$0.peer_id.isEmpty }
            .filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || ($0.public_name ?? "").localizedCaseInsensitiveContains(term) || ($0.username ?? "").localizedCaseInsensitiveContains(term) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            .map { ChatGroupMember(id: $0.peer_id, name: $0.name, mobile_account_id: $0.mobile_account_id, role: "member", admin_rights: 0,
                                   appointed_by_me: false, username: $0.username, restricted_rights: nil, restricted_until: nil) }
    }

    /// A person of the call by their chat user: from the call's own lists (named for me by the server), else from my chats.
    func person(_ user: String, in call: CallInfo?) -> CallPerson? {
        if let known = ((call?.people ?? []) + (call?.ringing ?? [])).first(where: { $0.id == user && !$0.name.isEmpty }) {
            return CallPerson(name: known.name, avatarURL: avatarURL(account: known.mobile_account_id))
        }
        guard let chat = chatSession?.store.conversations.first(where: { !$0.isGroup && $0.peer_id == user }) else { return nil }
        return CallPerson(name: chat.name, avatarURL: avatarURL(account: chat.mobile_account_id))
    }
}

extension CallScreenModel {
    /// «Добавить»: the sheet with the people of my personal chats who are not in the call.
    func addPeople() {
        let store = store
        addingOverPersonal = store.kind == .direct
        adding = CallInviteModel(load: { query in CallCenter.shared.addCandidates(query) },
                                 here: { Set(store.everyone.map(\.userID) + store.ringing.map(\.id)) })
    }

    /// Calls the chosen people into the call: how many it rings now. Who could not be called is said over the call; so is a
    /// failure — the sheet closes either way, the word is on the call's screen.
    func add(_ users: [String]) async -> Int {
        let names = Dictionary((adding?.members ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        do {
            let result = try await store.add(users)
            if let refusal = result.refused?.first {
                let name = names[refusal.user_id] ?? Strings.Calls.participant
                switch refusal.reason {
                case "busy": say(Strings.Calls.addBusy(name))
                case "old_app": say(Strings.Calls.addOldApp(name))
                case "full": say(Strings.Calls.addFull)
                default: say(Strings.Calls.addUnavailable(name))
                }
            }
            return result.added?.count ?? 0
        } catch {
            say((error as? ChatError)?.message ?? Strings.Calls.addFailed)
            return 0
        }
    }
}

/// The sheet of «Добавить», the same as a video chat's «Пригласить» with its own words.
struct CallAddSheet: View {
    @ObservedObject var model: CallScreenModel
    @ObservedObject var people: CallInviteModel
    var body: some View {
        CallInviteSheet(model: people, avatar: { CallCenter.shared.avatarURL(account: $0.mobile_account_id) },
                        words: .init(title: Strings.Calls.addTitle, send: Strings.Calls.addSend, note: Strings.Calls.addNote,
                                     nobody: Strings.Calls.addNobody, failed: Strings.Calls.addFailed, search: Strings.ChatList.search),
                        invite: { await model.add($0) }) { _ in }
    }
}

/// Someone the call rings: their face, dimmed, and «Вызов…» until they answer or the ring runs out.
struct CallRingingTile: View {
    static let prefix = "ringing:"
    let participant: CallParticipant
    var compact = false
    @State private var pulse = false
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CallBackdrop(name: participant.name, avatarURL: participant.avatarURL, blur: 40, id: participant.userID)
                .overlay(Color.black.opacity(0.35))
                .overlay(
                    VStack(spacing: compact ? 4 : 10) {
                        CallAvatar(name: participant.name, avatarURL: participant.avatarURL, size: compact ? 44 : 72, id: participant.userID)
                            .opacity(pulse ? 0.55 : 0.9)
                        Text(Strings.Calls.ringingNow).font(compact ? .caption2 : .footnote).foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(.bottom, compact ? 18 : 0))
            Text(participant.name).lineLimit(1)
                .font((compact ? Font.caption2 : Font.footnote).weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, compact ? 7 : 10).padding(.vertical, compact ? 4 : 6)
                .callGlass(Capsule())
                .padding(compact ? 5 : 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 16 : 22, style: .continuous))
        .onAppear { withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { pulse = true } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(participant.name), \(Strings.Calls.ringingNow)")
    }
}
