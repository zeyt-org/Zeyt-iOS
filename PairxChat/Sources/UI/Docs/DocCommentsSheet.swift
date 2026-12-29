import SwiftUI
import UIKit

/// Which comments the sheet opens on: one thread (a tap on commented text, «💬» in it), a new one
/// over the selection, or the list of all from «⋯ → Комментарии».
enum DocCommentRoute: Identifiable, Equatable {
    case all
    case thread(String)
    case draft(String)
    var id: String {
        switch self {
        case .all: return "all"
        case .thread(let id): return "thread-" + id
        case .draft(let id): return "draft-" + id
        }
    }
}

/// The comments' sheet on the iPhone: the logic is `DocComments` in Core/Docs (the Mac's panel calls the same);
/// here only how it looks. Cards on the surface, not glass. «Просмотр» reads and does not write.
struct DocCommentsSheet: View {
    @ObservedObject var comments: DocComments
    @ObservedObject var store: DocEditorStore
    let route: DocCommentRoute
    /// «Показать в тексте»: the sheet closes and the words are selected.
    let reveal: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var path: [String] = []
    /// Half the screen; the whole of it at the accessibility sizes, where half holds one line.
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch route {
                case .all: DocCommentsList(comments: comments, writes: store.role.edits, people: store.mentionable, between: store.moveBetween, open: { path.push($0) })
                case .thread(let id): thread(id, draft: false)
                case .draft(let id): thread(id, draft: true)
                }
            }
            .navigationDestination(for: String.self) { thread($0, draft: false) }
        }
        // The editor's capsule is under the sheet: one that comes while it is open (an invitation that did not go) shows here.
        .overlay(alignment: .bottom) {
            if let notice = store.notice, notice.floats { DocNoticeCapsule(notice: notice, retry: { store.retryGrant() }).padding(.bottom, 64) }
        }
        .animation(.easeInOut(duration: 0.25), value: store.notice)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onAppear { if typeSize.isAccessibilitySize { detent = .large } }
        .pairxTint()
    }

    private func thread(_ id: String, draft: Bool) -> some View {
        DocThreadView(comments: comments, store: store, threadId: id, draft: draft, inList: route == .all,
                      reveal: { reveal($0); dismiss() }, close: { dismiss() })
    }
}

// MARK: - All comments

/// «⋯ → Комментарии»: open or resolved threads in the order of their text.
private struct DocCommentsList: View {
    @ObservedObject var comments: DocComments
    let writes: Bool
    let people: [DocMentionCandidate]
    /// The move's kind for a carried entry's line.
    var between = true
    let open: (String) -> Void
    @State private var resolved = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = comments.ordered(resolved: resolved)
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(shown) { thread in
                    Button { open(thread.id) } label: { DocThreadRow(comments: comments, thread: thread, people: people, between: between) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .overlay {
            if shown.isEmpty {
                VStack(spacing: 10) {
                    PairxAnimationImage(animation: .emptyChats).frame(width: 96, height: 96).accessibilityHidden(true)
                    Text(resolved ? Strings.Docs.noResolved : Strings.Docs.noComments)
                        .font(.headline).foregroundStyle(Color(uiColor: .pairxText)).multilineTextAlignment(.center)
                    if !resolved && writes {
                        Text(Strings.Docs.noCommentsHint).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
            }
        }
        .background(Color(uiColor: .appBackground))
        .navigationTitle(Strings.Docs.comments)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker(Strings.Docs.comments, selection: $resolved) {
                Text(Strings.Docs.openComments).tag(false)
                Text(Strings.Docs.resolvedPlural).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { DocSheetClose { dismiss() } } }
    }
}

/// A thread in the list: the words it is on, the first entry, how many answers.
private struct DocThreadRow: View {
    @ObservedObject var comments: DocComments
    let thread: DocCommentThread
    let people: [DocMentionCandidate]
    var between = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DocQuote(text: comments.quote(of: thread.id))
            if let first = thread.entries.first {
                DocEntryHeader(entry: first)
                // The grey line in the list too: the thread opens with it a button that explains.
                if let line = DocEntrySecondLine.of(first, between: between) {
                    Text(line.text).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let first = thread.entries.first {
                Text(DocMentionText.make(first.text, people: people, linked: false)).font(.body).foregroundStyle(Color(uiColor: .pairxText)).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if thread.entries.count > 1, let last = thread.entries.last {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left").font(.caption)
                    Text("\(last.author): \(last.text)").font(.subheadline).lineLimit(1)
                }
                .foregroundStyle(Color(uiColor: .pairxMuted))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DocThreadRow.label(comments: comments, thread: thread))
        .accessibilityAddTraits(.isButton)
    }

    static func label(comments: DocComments, thread: DocCommentThread) -> String {
        var parts = [Strings.Docs.commentOn(comments.quote(of: thread.id))]
        parts += thread.entries.map { "\($0.author), \(DocCommentTime.full($0.at)): \($0.text)" }
        if thread.resolved { parts.append(Strings.Docs.commentResolved) }
        return parts.joined(separator: ". ")
    }
}

// MARK: - One thread

/// A thread: its words, the entries, and the field for a reply (or the first entry of a new comment). My own entries
/// have «Изменить» and «Удалить»; «Решено» in the bar. A typed, unsent comment is not dropped by a swipe: closing asks.
private struct DocThreadView: View {
    /// The app's theme here: the access sheet takes it (UIKit presents it with the system's).
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var comments: DocComments
    @ObservedObject var store: DocEditorStore
    let threadId: String
    let draft: Bool
    let inList: Bool
    let reveal: (String) -> Void
    let close: () -> Void

    @State private var text = ""
    @State private var editing: DocCommentThread.Entry?
    @State private var deleting: DocCommentThread.Entry?
    /// The entry whose second line's explanation is open.
    @State private var explained: String?
    @State private var leaving = false
    @State private var asking: [DocMentionCandidate] = []
    @State private var role: DocRole = .view
    @FocusState private var focused: Bool
    /// The send button grows with the text (Dynamic Type), its arrow stays inside.
    @ScaledMetric(relativeTo: .body) private var sendSide: CGFloat = 44

    private var thread: DocCommentThread? { comments.threads.first { $0.id == threadId } }
    private var writes: Bool { store.role.edits && thread?.resolved != true }
    @ScaledMetric(relativeTo: .subheadline) private var face: CGFloat = 28
    /// How much of the sheet the keyboard covers: the sheet does not always rise above it (presented over the editor,
    /// whose text view holds its own keyboard). Zero when the system has already moved the sheet.
    @State private var frame: CGRect = .zero
    @State private var keyboardTop: CGFloat = DocKeyboard.shared.top
    private var keyboardOverlap: CGFloat { max(0, frame.maxY - keyboardTop) }
    private var unsent: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let quote = comments.quote(of: threadId)
                    if !quote.isEmpty {
                        Button { reveal(threadId) } label: { DocQuote(text: quote) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Strings.Docs.commentOn(quote))
                            .accessibilityHint(Strings.Docs.showInText)
                    }
                    ForEach(thread?.entries ?? []) { entry in entryView(entry).id(entry.id) }
                    if draft && thread == nil {
                        // The first entry is mine: who writes it is shown before it is sent.
                        HStack(spacing: 8) {
                            DocFace(person: comments.me, size: min(face, 40))
                            Text(comments.me.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText))
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A sent entry is shown: the thread scrolls to its end.
            .onChange(of: thread?.entries.last?.id) { last in
                guard let last else { return }
                withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .appBackground))
        .navigationTitle(Strings.Docs.commentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) { if writes { composer.padding(.bottom, keyboardOverlap) } }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { frame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { next in frame = next }
        })
        .onReceive(DocKeyboard.shared.$top) { keyboardTop = $0 }
        .toolbar {
            if !inList {
                ToolbarItem(placement: .cancellationAction) {
                    DocSheetClose { if unsent { leaving = true } else { close() } }
                        .confirmationDialog(Strings.Docs.discardCommentTitle, isPresented: $leaving, titleVisibility: .visible) {
                            Button(Strings.Docs.discardComment, role: .destructive) { text = ""; close() }
                            Button(Strings.Docs.keepWriting, role: .cancel) {}
                        }
                }
            }
            if store.role.edits, let thread, !draft || thread.entries.count > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button(thread.resolved ? Strings.Docs.reopen : Strings.Docs.resolve) {
                        let resolving = !thread.resolved
                        comments.resolve(threadId, resolving)
                        // «Решено» takes the thread out of the document: the sheet goes with it.
                        if resolving { inList ? () : close() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(unsent)
        .confirmationDialog(Strings.Docs.deleteCommentTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(Strings.Docs.deleteComment, role: .destructive) {
                if let entry = deleting {
                    let last = (thread?.entries.count ?? 0) <= 1
                    comments.delete(entry.id, in: threadId)
                    if last && !inList { close() }
                }
                deleting = nil
            }
            Button(Strings.Common.cancel, role: .cancel) { deleting = nil }
        } message: { Text(Strings.Docs.deleteCommentNote) }
        .sheet(isPresented: Binding(get: { !asking.isEmpty }, set: { if !$0 { asking = [] } })) { accessSheet.preferredColorScheme(scheme) }
        .onAppear {
            comments.activeThread = threadId
            if draft { DispatchQueue.main.async { focused = true } }
        }
        .onDisappear {
            // A new comment closed without a word: its anchor goes (the text loses the dotted line).
            if draft, comments.draftAnchor == threadId { comments.cancelDraft() }
            if comments.activeThread == threadId { comments.activeThread = nil }
        }
    }

    // MARK: Entries

    private func entryView(_ entry: DocCommentThread.Entry) -> some View {
        let mine = comments.isMine(entry) && store.role.edits
        return VStack(alignment: .leading, spacing: 6) {
            // The name keeps clear of «⋯» in the corner.
            DocEntryHeader(entry: entry).padding(.trailing, mine ? 36 : 0)
            if let line = secondLine(entry) {
                // The line itself is the button that explains; its text is its name, the hint says what it does.
                Button { explained = entry.id } label: {
                    Text(line.text).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -12)
                .accessibilityHint(Strings.DocsMove.carriedExplainHint)
                .popover(isPresented: Binding(get: { explained == entry.id }, set: { if !$0 { explained = nil } })) {
                    Text(line.note).font(.subheadline).foregroundStyle(Color(uiColor: .pairxText))
                        .fixedSize(horizontal: false, vertical: true).padding(16).frame(idealWidth: 300)
                        .modifier(DocCompactPopover())
                }
            }
            Text(DocMentionText.make(entry.text, people: store.mentionable, linked: store.onOpenPerson != nil))
                .font(.body).foregroundStyle(Color(uiColor: .pairxText))
                .tint(Color(uiColor: .pairxText))
                .environment(\.openURL, OpenURLAction { url in
                    guard let id = DocMentionText.person(url) else { return .systemAction }
                    store.onOpenPerson?(id)
                    return .handled
                })
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .overlay(alignment: .topTrailing) {
            if mine {
                Menu {
                    Button { edit(entry) } label: { Label(Strings.Docs.editComment, systemImage: "pencil") }
                    Button(role: .destructive) { deleting = entry } label: { Label(Strings.Docs.deleteComment, systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").font(.body).foregroundStyle(Color(uiColor: .pairxMuted))
                        .frame(width: 44, height: 44)
                }
                .padding(.top, 4).padding(.trailing, 2)
                .accessibilityLabel(Strings.Docs.more)
            }
        }
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            if mine {
                Button { edit(entry) } label: { Label(Strings.Docs.editComment, systemImage: "pencil") }
                Button(role: .destructive) { deleting = entry } label: { Label(Strings.Docs.deleteComment, systemImage: "trash") }
            }
        }
        // «Аня, вторник, 2 декабря 2026 г., 7:21: Это до возвратов или после?» — who, when (in full) and what, at once; an
        // entry with a second line keeps it a button of its own.
        .modifier(DocEntryAccessibility(label: "\(entry.author), \(DocCommentTime.full(entry.at)): \(entry.text)"
                                            + (entry.edited ? ", \(Strings.Docs.edited)" : ""),
                                        combined: secondLine(entry) == nil))
        .accessibilityActions {
            if mine {
                Button(Strings.Docs.editComment) { edit(entry) }
                Button(Strings.Docs.deleteComment) { deleting = entry }
            }
        }
    }

    private func secondLine(_ entry: DocCommentThread.Entry) -> (text: String, note: String)? {
        DocEntrySecondLine.of(entry, between: store.moveBetween)
    }

    private func edit(_ entry: DocCommentThread.Entry) {
        editing = entry
        text = entry.text
        focused = true
    }

    // MARK: The field

    private var composer: some View {
        VStack(spacing: 8) {
            if let query = DocComments.mentionQuery(in: text, caret: (text as NSString).length) {
                mentions(DocComments.candidates(query, among: store.mentionable))
            }
            if editing != nil {
                HStack {
                    Label(Strings.Docs.editingComment, systemImage: "pencil").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .pairxText))
                    Spacer()
                    Button { editing = nil; text = "" } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxMuted))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(Strings.Common.cancel)
                }
                .padding(.leading, 6)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(draft && thread == nil ? Strings.Docs.commentPlaceholder : Strings.Docs.replyPlaceholder, text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                Button(action: send) {
                    let side = min(sendSide, 56)
                    Image(systemName: editing != nil ? "checkmark" : "arrow.up")
                        .font(.system(size: side * 0.4, weight: .semibold))
                        .foregroundStyle(Color(uiColor: unsent ? .pairxOnAccentFill : .appBackground))
                        .frame(width: side, height: side)
                        .background(Circle().fill(Color(uiColor: unsent ? .pairxAccentFill : .pairxMuted)))
                }
                .disabled(!unsent)
                .accessibilityLabel(editing != nil ? Strings.Docs.saveComment : (draft && thread == nil ? Strings.Docs.comment : Strings.Docs.reply))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color(uiColor: .appBackground))
    }

    /// «@» suggests people with access first, then Zeyt contacts.
    private func mentions(_ people: [DocMentionCandidate]) -> some View {
        VStack(spacing: 0) {
            ForEach(people.prefix(4)) { person in
                Button { insert(person) } label: {
                    HStack(spacing: 10) {
                        DocFace(person: DocCoauthor(id: person.id, name: person.name, seed: person.seed), size: min(face, 40))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(person.name).font(.body).foregroundStyle(Color(uiColor: .pairxText))
                            Text(person.hasAccess ? Strings.Docs.hasAccess : Strings.Docs.contact)
                                .font(.caption).foregroundStyle(Color(uiColor: .pairxMuted))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Strings.Docs.mentionPeople)
    }

    /// The «@…» being typed becomes «@Имя ».
    private func insert(_ person: DocMentionCandidate) {
        guard let query = DocComments.mentionQuery(in: text, caret: (text as NSString).length) else { return }
        text = String(text.dropLast(query.count + 1)) + "@" + person.name + " "
    }

    private func send() {
        guard unsent else { return }
        if let entry = editing {
            comments.edit(entry.id, in: threadId, text: text)
            editing = nil
            text = ""
            return
        }
        let mentioned = DocComments.mentions(in: text, among: store.mentionable)
        let without = DocComments.withoutAccess(mentioned)
        if !without.isEmpty { role = .view; asking = without; return }
        post(mentioned)
    }

    private func post(_ mentioned: [DocMentionCandidate]) {
        comments.send(text, to: threadId, mentions: mentioned.map(\.id))
        text = ""
        UIAccessibility.post(notification: .announcement, argument: draft ? Strings.Docs.commentTitle : Strings.Docs.reply)
    }

    // MARK: Mentioning without access

    /// «Борис: нет доступа к документу» with the temporary words of §14.4: in a shared folder access is given
    /// to all of it — «Дать доступ к папке «X»» with a role («Просмотр» by default, the design notes в. 4); in the person's own
    /// «Файлы» one document cannot be given — «Отправить копию»; «Упомянуть без доступа» either way. Before «Файлы» say
    /// where it lies, and in the demonstration, the general words.
    private var accessSheet: some View {
        let names = asking.map(\.name).joined(separator: ", ")
        let place = store.preview ? nil : store.accessPlace
        return NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(Strings.Docs.noAccessTitle(names)).font(.title3.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText))
                    .accessibilityAddTraits(.isHeader)
                Text(accessNote(place, names: names)).font(.body).foregroundStyle(Color(uiColor: .pairxMuted))
                    .fixedSize(horizontal: false, vertical: true)
                if place != .personal {
                    Picker(Strings.Docs.accessRole, selection: $role) {
                        Text(Strings.Docs.roleView).tag(DocRole.view)
                        Text(Strings.Docs.roleEdit).tag(DocRole.edit)
                    }
                    .pickerStyle(.segmented)
                }
                Spacer(minLength: 0)
                switch place {
                case .personal?:
                    Menu {
                        Button(Strings.Docs.exportPdf) { mentionWithout(); store.onSendCopy?(false) }
                        if store.canExportWord { Button(Strings.Docs.exportDocx) { mentionWithout(); store.onSendCopy?(true) } }
                    } label: { Text(Strings.Docs.sendCopy).frame(maxWidth: .infinity) }
                    .appButton(prominent: true)
                case .folder(_, let folder)?:
                    Button { giveAccess() } label: { Text(Strings.Docs.giveFolderAccess(folder)).frame(maxWidth: .infinity) }
                        .appButton(prominent: true)
                case nil:
                    Button { giveAccess() } label: { Text(Strings.Docs.giveAccessMention).frame(maxWidth: .infinity) }
                        .appButton(prominent: true)
                }
                Button { mentionWithout() } label: { Text(Strings.Docs.mentionWithoutAccess).frame(maxWidth: .infinity) }
                    .appButton(prominent: false)
            }
            .padding(20)
            .toolbar { ToolbarItem(placement: .cancellationAction) { DocSheetClose { asking = [] } } }
        }
        .presentationDetents([.medium, .large])
        .pairxTint()
    }

    private func accessNote(_ place: DocAccessPlace?, names: String) -> String {
        switch place {
        case .folder(_, let folder)?: Strings.Docs.folderAccessNote(folder, names)
        case .personal?: Strings.Docs.personalNote
        case nil: Strings.Docs.noAccessNote
        }
    }

    /// Access first (the comment goes whatever it comes to), then the comment.
    private func giveAccess() {
        store.gaveAccess(to: Set(asking.map(\.id)), role: role)
        mentionWithout()
    }

    private func mentionWithout() {
        let mentioned = DocComments.mentions(in: text, among: store.mentionable)
        asking = []
        post(mentioned)
    }
}

// MARK: - Parts

/// The commented words: muted, with a line on the left (as a quote in the text).
private struct DocQuote: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            Text(text).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted)).lineLimit(3)
                .multilineTextAlignment(.leading)
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { Capsule().fill(Color(uiColor: .pairxMuted).opacity(0.6)).frame(width: 3) }
        }
    }
}

/// Face, name, time («7:21», «вчера, 7:21», «2 дек., 7:21» — `DocCommentTime`) and «изменено».
private struct DocEntryHeader: View {
    let entry: DocCommentThread.Entry
    @ScaledMetric(relativeTo: .subheadline) private var face: CGFloat = 28
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // A comment of an imported file is written by the account that made the copy: its face as anyone's, the file's
            // name in the line under it.
            DocFace(person: DocCoauthor(id: entry.author, name: entry.author, seed: entry.authorSeed), size: min(face, 40))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { name; time }.frame(minHeight: min(face, 40))
                VStack(alignment: .leading, spacing: 1) { name; time }
            }
        }
    }
    private var name: some View {
        Text(entry.author).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText)).lineLimit(1)
    }
    private var time: some View {
        Text(DocCommentTime.short(entry.at) + (entry.edited ? " · " + Strings.Docs.edited : ""))
            .font(.caption).foregroundStyle(Color(uiColor: .pairxMuted)).lineLimit(1)
    }
}

/// The sheet's close button: the system's «✕» on iOS 26, «Закрыть» before.
struct DocSheetClose: View {
    let action: () -> Void
    var body: some View {
        if #available(iOS 26.0, *) {
            Button(role: .close, action: action)
        } else {
            Button(Strings.Common.close, action: action)
        }
    }
}

/// Where the keyboard's top is now (screen points; `.greatestFiniteMagnitude` when hidden). The keyboard passes from
/// the document's text to a sheet's field without hiding, and then nothing tells the sheet it is there: this remembers
/// it from the start. The editor starts it.
@MainActor final class DocKeyboard: ObservableObject {
    static let shared = DocKeyboard()
    @Published private(set) var top: CGFloat = .greatestFiniteMagnitude
    private var watches: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        watches.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
            guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            MainActor.assumeIsolated {
                DocKeyboard.shared.top = end.minY >= UIScreen.main.bounds.height ? .greatestFiniteMagnitude : end.minY
            }
        })
        watches.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DocKeyboard.shared.top = .greatestFiniteMagnitude }
        })
    }
}

/// «@Имя» in a comment as in a chat of Zeyt: semibold in the text's colour; a link to the person's page when the screen
/// can open it (VoiceOver then lists it among the links).
enum DocMentionText {
    static func make(_ text: String, people: [DocMentionCandidate], linked: Bool) -> AttributedString {
        var out = AttributedString(text)
        for person in people.sorted(by: { $0.name.count > $1.name.count }) {
            var from = out.startIndex
            while let range = out[from...].range(of: "@" + person.name) {
                if out[range].inlinePresentationIntent == nil {
                    out[range].inlinePresentationIntent = .stronglyEmphasized
                    if linked { out[range].link = URL(string: "zeyt-doc-person:" + (person.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) }
                }
                from = range.upperBound
            }
        }
        return out
    }

    static func person(_ url: URL) -> String? {
        guard url.scheme == "zeyt-doc-person" else { return nil }
        return String(url.absoluteString.dropFirst("zeyt-doc-person:".count)).removingPercentEncoding
    }
}


/// An entry is one element for VoiceOver (who, when, what), unless it has a second line that is a button of its own.
private struct DocEntryAccessibility: ViewModifier {
    let label: String
    let combined: Bool
    func body(content: Content) -> some View {
        if combined {
            content.accessibilityElement(children: .ignore).accessibilityLabel(label)
        } else {
            content.accessibilityElement(children: .contain)
        }
    }
}

/// The explanation stays a popover by the line on a phone too (not a sheet).
private struct DocCompactPopover: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) { content.presentationCompactAdaptation(.popover) } else { content }
    }
}

/// The grey line under a comment's author: carried by a move (the design notes — the author and time are the mover's word),
/// or from an imported Word file (the design notes — the name the file gives); and what a tap on it explains.
enum DocEntrySecondLine {
    static func of(_ entry: DocCommentThread.Entry, between: Bool) -> (text: String, note: String)? {
        if let mover = entry.carriedBy {
            let name = mover.isEmpty ? Strings.Files.someone : mover
            return (between ? Strings.DocsMove.carriedMoved(name) : Strings.DocsMove.carriedShared(name), Strings.DocsMove.carriedNote)
        }
        if let author = entry.fileAuthor {
            // The format is Core's, the same on every platform («5 дек. 2025»).
            return (DocWordImport.fileAuthorLine(author, date: entry.fileDate), Strings.DocsImport.fileAuthorNote)
        }
        return nil
    }
}
