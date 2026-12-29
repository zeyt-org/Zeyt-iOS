import SwiftUI

// Polls on iOS: creating a poll or a quiz, and an open poll's results with who
// voted for what. The bubble itself is `ChatPollCell`; the server checks everything again.

/// «Новый опрос»: the question, 2–10 options in order, anonymity, several answers, a quiz with its right answer and
/// explanation, an end. «Создать» queues it like a message.
struct PollComposer: View {
    /// A protected group: its polls are never anonymous.
    var protected = false
    /// Takes the poll, or says why nothing may go now: the poll then stays here, as typed.
    let send: (PollDraft) -> String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.attachBack) private var back
    @State private var refusal: String?
    @State private var question = ""
    @State private var options: [Option] = [Option(), Option()]
    @State private var anonymous = true
    @State private var multiple = false
    @State private var quiz = false
    @State private var correct: UUID?
    @State private var explanation = ""
    @State private var ends = false
    @State private var endsAt = Date().addingTimeInterval(86_400)
    @State private var discarding = false
    /// Made already: a second tap as the sheet goes makes no second poll.
    @State private var made = false
    @FocusState private var focus: UUID?

    struct Option: Identifiable, Equatable { let id = UUID(); var text = "" }

    private var draft: PollDraft {
        PollDraft(question: question, options: options.map(\.text), public_voters: protected || !anonymous, multiple: multiple, quiz: quiz,
                  correct_option: options.firstIndex { $0.id == correct } ?? -1, explanation: quiz ? explanation : nil,
                  closes_at: ends ? endsAt.timeIntervalSince1970 : nil)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField(Strings.Poll.ask, text: $question, axis: .vertical).lineLimit(1...4)
                        .onChange(of: question) { value in if value.count > 255 { question = String(value.prefix(255)) } }
                } header: { Text(Strings.Poll.question) }
                Section {
                    ForEach($options) { $option in
                        HStack(spacing: 10) {
                            if quiz {
                                Button { correct = option.id } label: {
                                    Image(systemName: correct == option.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(correct == option.id ? Color.green : Color.friendsMuted)
                                }.buttonStyle(.plain).accessibilityLabel(correct == option.id ? Strings.Poll.correctAnswer : Strings.Poll.markCorrectLabel)
                            }
                            TextField(Strings.Poll.option, text: $option.text).focused($focus, equals: option.id).submitLabel(.next)
                                .onChange(of: option.text) { value in if value.count > 100 { option.text = String(value.prefix(100)) } }
                                .onSubmit { addIfLast(option.id) }
                        }
                        .deleteDisabled(options.count <= 2)
                    }
                    .onDelete { offsets in if options.count - offsets.count >= 2 { options.remove(atOffsets: offsets) } }
                    .onMove { from, to in options.move(fromOffsets: from, toOffset: to) }
                    if options.count < 10 {
                        Button { let new = Option(); options.append(new); focus = new.id } label: { Label(Strings.Poll.addOption, systemImage: "plus.circle.fill") }
                    }
                } header: { Text(Strings.Poll.options) } footer: {
                    Text(options.count < 10 ? Strings.Poll.canAddMore(10 - options.count) : Strings.Poll.maxOptions)
                }
                Section {
                    if !protected { Toggle(Strings.Poll.anonymous, isOn: $anonymous) }
                    Toggle(Strings.Poll.multiple, isOn: $multiple).disabled(quiz)
                    Toggle(Strings.Poll.quiz, isOn: $quiz.animation()).onChange(of: quiz) { on in if on { multiple = false; correct = correct ?? options.first?.id } }
                } footer: {
                    Text(protected ? (quiz ? Strings.Poll.protectedQuizNote : Strings.Poll.protectedNote)
                         : quiz ? Strings.Poll.quizNote : anonymous ? Strings.Poll.anonymousNote : Strings.Poll.publicNote)
                }
                if quiz {
                    Section {
                        TextField(Strings.Poll.explanation, text: $explanation, axis: .vertical).lineLimit(1...4)
                            .onChange(of: explanation) { value in if value.count > 200 { explanation = String(value.prefix(200)) } }
                    } footer: { Text(Strings.Poll.explanationNote) }
                }
                Section {
                    Toggle(Strings.Poll.limitTime, isOn: $ends.animation())
                    if ends {
                        DatePicker(Strings.Chat.stop, selection: $endsAt, in: Date().addingTimeInterval(300)...Date().addingTimeInterval(30 * 86_400))
                            .environment(\.locale, AppLanguage.locale)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(quiz ? Strings.Poll.newQuiz : Strings.Poll.newPoll).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // A typed poll is not dropped unasked, as the folder and group editors: «Отмена» asks, a swipe down holds.
                    AttachCancelButton { if typed { discarding = true } else { leave() } }
                        .confirmationDialog(quiz ? Strings.Poll.discardQuiz : Strings.Poll.discardPoll, isPresented: $discarding, titleVisibility: .visible) {
                            Button(Strings.Space.discard, role: .destructive) { leave() }
                            Button(Strings.Folders.keepEditing, role: .cancel) {}
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    CommitButton(Strings.Chat.create) {
                        guard !made else { return }
                        refusal = send(draft)
                        if refusal == nil { made = true; dismiss() }
                    }.disabled(draft.problem != nil)
                }
            }
            .interactiveDismissDisabled(typed)
            .safeAreaInset(edge: .bottom) {
                if let refusal {
                    Text(refusal).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center).padding(8).frame(maxWidth: .infinity).background(.bar)
                } else if let problem = draft.problem, !question.isEmpty || options.contains(where: { !$0.text.isEmpty }) {
                    Text(problem).font(.footnote).foregroundStyle(Color.friendsMuted).padding(8).frame(maxWidth: .infinity).background(.bar)
                }
            }
            .onAppear { if question.isEmpty { focus = nil } }
        }.pairxTint()
    }
    private func leave() { if let back { back() } else { dismiss() } }
    private var typed: Bool {
        let filled = { (text: String) in !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return filled(question) || options.contains { filled($0.text) } || filled(explanation)
    }
    private func addIfLast(_ id: UUID) {
        guard options.last?.id == id, options.count < 10, !(options.last?.text.isEmpty ?? true) else { return }
        let new = Option(); options.append(new); focus = new.id
    }
}

/// «Результаты опроса»: each option with its share and who voted for it, newest first.
struct PollResultsSheet: View {
    let session: ChatSession
    let messageID: String
    @Environment(\.dismiss) private var dismiss
    @State private var voters: [Int: [GroupReader]] = [:]
    @State private var next: [Int: String] = [:]
    @State private var error = ""
    /// Options whose voters did not come.
    @State private var missed: Set<Int> = []
    private var poll: Poll? { session.store.messages.first { $0.id == messageID }?.poll }

    var body: some View {
        NavigationStack {
            List {
                if let poll {
                    Section { Text(poll.question).font(.headline) } footer: { Text(poll.votersText) }
                    let percents = poll.percents
                    ForEach(Array(poll.options.enumerated()), id: \.offset) { index, option in
                        Section {
                            ForEach(voters[index] ?? []) { person in
                                HStack(spacing: 12) {
                                    FriendsAvatar(name: person.name, image: GroupAvatars.image(session.avatars.url(for: person.mobile_account_id)), size: 36, id: person.id)
                                    Text(person.id == session.store.selfID ? Strings.Chat.you : person.name).lineLimit(1)
                                }
                            }
                            if let cursor = next[index] { Button(Strings.Common.showMore) { load(index, cursor: cursor) } }
                            if option.voters == 0 { Text(Strings.Poll.nobodyChose).foregroundStyle(Color.friendsMuted) }
                        } header: {
                            HStack {
                                Text(option.text).lineLimit(2)
                                if poll.quiz && option.correct { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                Spacer()
                                Text("\(percents[index])% · \(option.voters)")
                            }
                        }
                    }
                }
                if !error.isEmpty {
                    Section {
                        Text(error).foregroundStyle(Color.friendsMuted)
                        if !missed.isEmpty { Button(Strings.Common.retry) { let again = missed; missed = []; for index in again { load(index, cursor: nil) } } }
                    }
                }
            }
            .navigationTitle(Strings.Chat.results).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
            .onAppear { for index in poll?.options.indices ?? 0..<0 where voters[index] == nil { voters[index] = session.store.memory.recall(key(index)) } }
            .task { for index in poll?.options.indices ?? 0..<0 where (poll?.options[index].voters ?? 0) > 0 { load(index, cursor: nil) } }
        }.pairxTint()
    }
    private func key(_ option: Int) -> String { "voters:\(messageID):\(option)" }
    private func load(_ option: Int, cursor: String?) {
        // «Показать ещё» goes while its page comes: a second tap brought the same people twice.
        next[option] = nil; error = ""
        Task {
            do {
                let page = try await session.store.pollVoters(messageID, option: option, cursor: cursor)
                voters[option] = (cursor == nil ? [] : voters[option] ?? []) + page.users
                next[option] = page.next
                if cursor == nil { session.store.memory.keep(page.users, key(option)) }
            } catch {
                next[option] = cursor; if cursor == nil { missed.insert(option) }
                self.error = (error as? ChatError)?.message ?? Strings.Poll.votesFailed
            }
        }
    }
}
