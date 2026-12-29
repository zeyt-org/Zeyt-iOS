import SwiftUI

// «Пригласить» of a group's video chat: members of the group who are not in it, with
// search; up to 10 at a time get a notification that calls them in.

@MainActor final class CallInviteModel: ObservableObject, Identifiable {
    /// At most this many are called at once, as the server takes them.
    static let limit = 10
    @Published var query = "" { didSet { if query != oldValue { schedule() } } }
    @Published private(set) var members: [ChatGroupMember] = []
    @Published private(set) var loading = true
    @Published private(set) var failed = false
    @Published private(set) var sending = false
    @Published var chosen: [String] = []
    private let load: (String?) async throws -> [ChatGroupMember]
    private let here: () -> Set<String>
    private var task: Task<Void, Never>?

    /// `load` reads the group's members (matching a query when given); `here` says who is in the video chat now.
    /// `known`: the members as last read, shown until they come again.
    init(known: [ChatGroupMember] = [], load: @escaping (String?) async throws -> [ChatGroupMember], here: @escaping () -> Set<String>) {
        self.load = load; self.here = here
        members = known; loading = known.isEmpty
        schedule(delay: 0)
    }

    /// The members who can still be called: not in the video chat, not me.
    var candidates: [ChatGroupMember] { let present = here(); return members.filter { !present.contains($0.id) } }
    func toggle(_ id: String) {
        if let index = chosen.firstIndex(of: id) { chosen.remove(at: index) }
        else if chosen.count < Self.limit { chosen.append(id) }
    }
    func retry() { schedule(delay: 0) }

    /// Sends the invitations: how many were told, or nil when they did not go.
    func send(_ invite: ([String]) async throws -> Int) async -> Int? {
        guard !chosen.isEmpty, !sending else { return nil }
        sending = true
        defer { sending = false }
        return try? await invite(chosen)
    }

    private func schedule(delay: UInt64 = 300_000_000) {
        task?.cancel()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        task = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let self, !Task.isCancelled else { return }
            if self.members.isEmpty { self.loading = true }
            do {
                let found = try await self.load(query.isEmpty ? nil : query)
                guard !Task.isCancelled else { return }
                self.members = found; self.failed = false
            } catch {
                guard !Task.isCancelled else { return }
                // A failed search keeps what was shown; a failed first load says so.
                if self.members.isEmpty { self.failed = true }
            }
            self.loading = false
        }
    }
}

struct CallInviteSheet: View {
    /// What the sheet says: a video chat's «Пригласить» by default, «Добавить в звонок» with its own (CallAdd.swift).
    struct Words {
        var title = Strings.Calls.invite
        var send = Strings.Calls.inviteSend
        var note = Strings.Calls.inviteNote
        var nobody = Strings.Calls.inviteEveryoneHere
        var failed = Strings.Calls.inviteFailed
        var search = Strings.Group.searchMembers
    }
    @ObservedObject var model: CallInviteModel
    let avatar: (ChatGroupMember) -> String?
    var words = Words()
    /// Sends the chosen people and says how many were told; the sheet closes once they went.
    let invite: ([String]) async throws -> Int
    let done: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(words.title)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: words.search)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if model.sending { ProgressView() } else {
                            CommitButton(words.send) {
                                Task {
                                    let told = await model.send(invite)
                                    done(told)
                                    if told != nil { dismiss() }
                                }
                            }
                            .disabled(model.chosen.isEmpty)
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private var content: some View {
        if model.loading && model.members.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.failed {
            VStack(spacing: 12) {
                Text(words.failed).font(.headline)
                Button(Strings.Common.retry) { model.retry() }.glassButton()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.candidates.isEmpty && model.query.isEmpty {
            Text(words.nobody).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                Section(footer: Text(words.note)) {
                    ForEach(model.candidates) { member in row(member) }
                }
            }
        }
    }

    private func row(_ member: ChatGroupMember) -> some View {
        let chosen = model.chosen.contains(member.id)
        let full = model.chosen.count >= CallInviteModel.limit && !chosen
        return Button { model.toggle(member.id) } label: {
            HStack(spacing: 12) {
                ChatAvatar(url: avatar(member), name: member.name, seed: UIAvatarView.colorSeed(id: member.id, name: member.name))
                Text(member.name).font(.body).foregroundStyle(Color(uiColor: .label)).lineLimit(1)
                Spacer()
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(chosen ? Color(uiColor: .pairxAccent) : Color(uiColor: .tertiaryLabel))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(full)
        .opacity(full ? 0.5 : 1)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
