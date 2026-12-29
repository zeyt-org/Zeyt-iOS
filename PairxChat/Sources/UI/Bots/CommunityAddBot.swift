import SwiftUI

/// «Добавить бота» of a community's settings, for one who may change the community: a bot by
/// its username joins it, after a confirmation that says what it will see. The server's refusals (a bot that does not join
/// groups, no right) are shown as it words them; an unknown name as «Такого бота нет».
struct CommunityAddBotView: View {
    @ObservedObject var model: CommunityModel
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var added: String?
    /// The field cleared after a success: that change keeps the «добавлен» line.
    @State private var cleared = false
    @FocusState private var focused: Bool

    /// What was typed, without a leading «@».
    private var username: String { name.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: ["@"]) }
    /// As Zeyt's bot names go: 4–32 of `A-Za-z0-9_`.
    private var valid: Bool {
        (4...32).contains(username.count) && username.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }
    }

    var body: some View {
        Form { Group {
            Section {
                HStack(spacing: 2) {
                    Text("@").foregroundStyle(Color.friendsMuted)
                    TextField(Strings.Bots.spaceAddPlaceholder, text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .submitLabel(.done)
                        .focused($focused)
                        .onSubmit { if valid { confirm() } }
                        .onChange(of: name) { _ in if cleared { cleared = false } else { problem = nil; added = nil } }
                }
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(.red)
                } else if let added {
                    Label(Strings.Bots.spaceAdded(added), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Text(Strings.Bots.spaceAddNote)
                }
            }
        }.pairxRows() }
        .navigationTitle(Strings.Bots.spaceAdd).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else { Button(Strings.Group.add) { confirm() }.disabled(!valid) }
            }
        }
        .onAppear { focused = true }
    }

    /// What the bot will see, before it is added: read whole, in a sheet the height of its words.
    private func confirm() {
        guard valid, !busy else { return }
        ScreenFront.whenFree { presenter in ask(from: presenter) }
    }
    private func ask(from presenter: UIViewController) {
        let dark = presenter.traitCollection.userInterfaceStyle == .dark
        FittedSheet.present(BotConfirmSheet(title: Strings.Bots.spaceAddConfirm(username, model.space?.title ?? ""), text: Strings.Bots.spaceAddNote,
                                            action: Strings.Group.add) { add() }, dark: dark, from: presenter)
    }

    private func add() {
        guard let store = model.store, valid, !busy else { return }
        let bot = username
        busy = true; problem = nil
        Task {
            do {
                try await store.addSpaceBot(model.id, bot: bot)
                added = bot
                if !name.isEmpty { cleared = true; name = "" }
            } catch {
                // A name that is no bot is said in the app's words; any other refusal as the server words it.
                if case .server(404, _, let reason)? = error as? ChatError, reason != "space_unavailable" { problem = Strings.Bots.spaceNotFound }
                else { problem = (error as? ChatError)?.message ?? Strings.Error.checkConnection }
            }
            busy = false
        }
    }
}
