import SwiftUI
import UIKit

/// Who viewed my story: the count in the title, then the people — those who reacted
/// first, then the most recent — with their reaction. Nothing else on the sheet; a name search only once the list is
/// long. After a day past the story's end only the numbers remain.
struct StoryViewersSheet: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    let story: Story
    let open: (String) -> Void
    @State private var viewers: [StoryViewer] = []
    @State private var counters: StoryCounters?
    @State private var expired = false
    @State private var next: String?
    @State private var loading = false
    @State private var error = ""
    @State private var query = ""
    @State private var blocking: String?
    @State private var notice = ""
    /// The latest first page asked for: a reply to an older query is dropped, not shown over the new one.
    @State private var generation = 0
    /// Lists this long get a search field.
    private static let searchFrom = 20

    var body: some View {
        NavigationStack {
            list
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) {
                    if !notice.isEmpty {
                        Text(notice).font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10)
                            .friendsGlass().padding(.bottom, 8).transition(.opacity)
                    }
                }
        }
        .onAppear {
            guard viewers.isEmpty, let known = kit.memory.recall(memoryKey, as: Known.self) else { return }
            viewers = known.viewers; counters = known.counters; expired = known.expired
        }
        .task(id: query) {
            try? await Task.sleep(nanoseconds: query.isEmpty ? 0 : 300_000_000)
            guard !Task.isCancelled else { return }
            await load(more: false)
        }
        .confirmationDialog(blocking.map { Strings.Story.blockQuestion(kit.store.name(of: $0)) } ?? "", isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }),
                            titleVisibility: .visible) {
            Button(Strings.Chat.block, role: .destructive) { if let user = blocking { block(user) } }
            Button(Strings.Common.cancel, role: .cancel) { blocking = nil }
        } message: {
            Text(Strings.Story.blockNote)
        }
    }

    @ViewBuilder private var list: some View {
        let rows = List {
            ForEach(viewers) { viewer in
                Button { open(viewer.user_id) } label: {
                    HStack(spacing: 12) {
                        ChatAvatar(url: session?.avatars.url(for: kit.store.users[viewer.user_id]?.mobile_account_id),
                                   name: kit.store.name(of: viewer.user_id), seed: Int(viewer.user_id), size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kit.store.name(of: viewer.user_id)).lineLimit(1)
                            Text(StoryViewerController.ago(viewer.viewed_at)).font(.caption).foregroundStyle(Color.friendsMuted)
                        }
                        Spacer()
                        if let reaction = viewer.reaction { Text(reaction).font(.title2) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .onAppear { if viewer.id == viewers.last?.id, next != nil { Task { await load(more: true) } } }
                    // As in Instagram: from a viewer straight to a message, hiding my stories or a block.
                    .contextMenu { actions(viewer.user_id) }
                    .swipeActions {
                        Button { blocking = viewer.user_id } label: { Label(Strings.Chat.block, systemImage: "hand.raised") }.tint(.red)
                        Button { hide(viewer.user_id) } label: { Label(Strings.Story.hideMineShort, systemImage: "eye.slash") }.tint(.orange)
                    }
            }
            if viewers.isEmpty && !loading {
                VStack(spacing: 8) {
                    // Nobody yet, or the list did not come; a search with no match and an expired list keep the plain line.
                    if query.isEmpty && !expired {
                        PairxAnimationImage(animation: error.isEmpty ? .views : .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                    }
                    Text(placeholder).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 24).listRowBackground(Color.clear)
            }
            if loading && viewers.isEmpty { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        if (counters?.views ?? 0) >= Self.searchFrom && !expired { rows.searchable(text: $query, prompt: Strings.ChatList.search) } else { rows }
    }

    /// «2 просмотра»; «Просмотры» until the numbers come.
    private var title: String {
        guard let views = counters?.views else { return Strings.Story.viewsTitle }
        if views == 0 { return Strings.Story.noViews }
        return Strings.Thread.views(views)
    }

    private var placeholder: String {
        if !error.isEmpty { return error }
        if expired { return Strings.Story.viewersKept }
        return query.isEmpty ? Strings.Story.noViewersYet : Strings.Common.nobodyFound
    }

    @ViewBuilder private func actions(_ user: String) -> some View {
        Button { open(user) } label: { Label(Strings.Profile.message, systemImage: "bubble.left") }
        Button { hide(user) } label: { Label(Strings.Story.hideMine, systemImage: "eye.slash") }
        Button(role: .destructive) { blocking = user } label: { Label(Strings.Chat.block, systemImage: "hand.raised") }
    }

    private func hide(_ user: String) {
        Task {
            let failure = await kit.store.hideMine(from: user)
            say(failure ?? Strings.Story.hiddenFrom(kit.store.name(of: user)))
        }
    }

    private func block(_ user: String) {
        blocking = nil
        Task {
            guard let session else { return }
            let failure = await session.store.blockPerson(user)
            if failure == nil { viewers.removeAll { $0.user_id == user } }
            say(failure ?? Strings.Story.userBlocked)
        }
    }

    private func say(_ text: String) {
        withAnimation { notice = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation { if notice == text { notice = "" } }
        }
    }

    private struct Known { let viewers: [StoryViewer], counters: StoryCounters?, expired: Bool }
    private var memoryKey: String { "viewers:" + story.id }

    /// A first page always goes (a new query replaces whatever was loading); more pages one at a time.
    private func load(more: Bool) async {
        if more { guard !loading, next != nil else { return } }
        generation += 1
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        do {
            let page = try await kit.store.service.viewers(story: story.id, cursor: more ? next : nil, query: query, friendsOnly: false, reactionsFirst: true)
            guard mine == generation else { return }
            kit.store.remember(page.users ?? [])
            counters = page.counters
            expired = page.expired
            viewers = more ? viewers + page.viewers : page.viewers
            next = page.next_cursor
            if !more, query.isEmpty { kit.memory.keep(Known(viewers: page.viewers, counters: page.counters, expired: page.expired), memoryKey) }
            error = ""
        } catch {
            guard mine == generation else { return }
            self.error = (error as? ChatError)?.message ?? Strings.Space.listFailed
        }
    }
}

/// «Поделиться»: the story itself into chats (up to 20), with a comment; each recipient sees it only if the story is
/// visible to them.
struct StoryShareSheet: View {
    let session: ChatSession
    let kit: StoriesKit
    let story: Story
    let done: (String?) -> Void
    @State private var picked: Set<String> = []
    @State private var comment = ""
    @State private var query = ""
    @State private var sending = false
    @State private var problem = ""
    /// One key for the sheet: «Отправить» again after an unknown result reaches each chat once (the gateway derives
    /// each chat's message key from it).
    @State private var key = UUID().uuidString.lowercased()

    private var chats: [Conversation] {
        let term = query.trimmingCharacters(in: .whitespaces)
        return session.store.conversations.filter { !$0.blocked && (term.isEmpty || $0.name.localizedCaseInsensitiveContains(term)) }
    }

    var body: some View {
        NavigationStack {
            // A grid of round faces: a tap marks a chat.
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 18) {
                    ForEach(chats, id: \.id) { c in
                        let chosen = picked.contains(c.id)
                        Button {
                            if chosen { picked.remove(c.id) } else if picked.count < 20 { picked.insert(c.id) }
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            VStack(spacing: 6) {
                                ChatAvatar(url: c.isGroup ? session.groupPhotoURL(c) : session.avatars.url(for: c.mobile_account_id),
                                           name: c.is_saved ? Strings.ChatList.notes : c.name, seed: c.is_saved ? nil : c.colorSeed, size: 60)
                                    .scaleEffect(chosen ? 0.86 : 1)
                                    .overlay(Circle().stroke(Color.friendsAccentFill, lineWidth: 2.5).opacity(chosen ? 1 : 0))
                                    .overlay(alignment: .bottomTrailing) {
                                        if chosen {
                                            Image(systemName: "checkmark.circle.fill").font(.title3)
                                                .symbolRenderingMode(.palette).foregroundStyle(Color.friendsOnAccentFill, Color.friendsAccentFill)
                                                .background(Circle().fill(Color(uiColor: .systemBackground)).padding(1))
                                        }
                                    }
                                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: chosen)
                                Text(c.is_saved ? Strings.ChatList.notes : c.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }.padding(.horizontal, 12).padding(.vertical, 8)
                if chats.isEmpty { Text(query.isEmpty ? Strings.Story.noChats : Strings.Common.nothingFound).foregroundStyle(Color.friendsMuted).padding(.top, 40) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.Story.searchChats)
            .safeAreaInset(edge: .bottom) {
                if !picked.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        // A failure keeps the chosen chats and the comment: the person tries again.
                        if !problem.isEmpty { Text(problem).font(.footnote).foregroundStyle(.red) }
                        else if picked.count == 20 { Text(Strings.Story.shareLimit).font(.footnote).foregroundStyle(Color.friendsMuted) }
                        HStack(spacing: 10) {
                            TextField(Strings.Story.comment, text: $comment)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            Button { send() } label: {
                                if sending { ProgressView().tint(.white) } else { Text(Strings.Chat.send).fontWeight(.semibold).foregroundStyle(.white) }
                            }.glassButton(prominent: true).disabled(sending)
                        }
                    }.padding().background(.bar)
                }
            }
            .navigationTitle(Strings.Chat.linkShare).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { done(nil) } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
                }
            }
        }
    }

    private func send() {
        // `disabled` comes with the next drawing: the second of two quick taps is still in time.
        guard !sending else { return }
        sending = true
        problem = ""
        Task {
            do {
                // What was being written in those chats stays: the server clears a chat's draft with every message.
                let chats = Array(picked)
                let result = try await session.store.keepingDrafts(of: chats) {
                    try await kit.store.service.share(story.user_id, story: story.id, conversations: chats, comment: comment, key: key)
                }
                done(result.failed.isEmpty ? Strings.Story.sent : Strings.Story.sentPartly)
            } catch {
                sending = false
                problem = (error as? ChatError)?.message ?? Strings.Story.sendFailed
            }
        }
    }
}

/// «В актуальное»: one of my sections or a new one.
struct HighlightPickerSheet: View {
    let kit: StoriesKit
    let story: Story
    let done: (String?) -> Void
    @State private var sections: [StoryHighlight] = []
    @State private var loaded = false
    /// The sections holding the story, read again on open: the viewer's copy is from when it was shown.
    @State private var memberOf: Set<String>?
    @State private var creating = false
    /// One change on its way: a second tap would put the story in and take it out.
    @State private var busy = false
    @State private var title = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            // The circles of «Актуальное» as the profile shows them, as Instagram's «Добавить в актуальное»: «Новое» first,
            // a tap puts the story in a section or, on a marked one, takes it out.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    Button { creating = true } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "plus").font(.title2).frame(width: 64, height: 64)
                                .overlay(Circle().stroke(Color.friendsMuted.opacity(0.5), lineWidth: 1.5))
                            Text(Strings.Story.newSection).font(.caption).lineLimit(1)
                        }.frame(width: 72)
                    }.buttonStyle(.plain)
                    ForEach(sections) { section in
                        let chosen = contains(section)
                        Button { chosen ? remove(from: section) : add(to: section) } label: {
                            VStack(spacing: 6) {
                                HighlightCover(cover: section.cover).frame(width: 64, height: 64)
                                    .overlay(Circle().stroke(chosen ? Color.friendsAccentFill : Color.friendsMuted.opacity(0.35), lineWidth: chosen ? 2.5 : 1.5).padding(-3))
                                    .overlay(alignment: .bottomTrailing) {
                                        if chosen {
                                            Image(systemName: "checkmark.circle.fill").font(.title3)
                                                .symbolRenderingMode(.palette).foregroundStyle(Color.friendsOnAccentFill, Color.friendsAccentFill)
                                                .background(Circle().fill(Color(uiColor: .systemBackground)).padding(1)).offset(x: 3, y: 3)
                                        }
                                    }
                                Text(section.title).font(.caption).lineLimit(1)
                            }.frame(width: 72)
                        }.buttonStyle(.plain)
                            .accessibilityLabel(section.title).accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                    if !loaded, sections.isEmpty { ProgressView().frame(width: 64, height: 64) }
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .safeAreaInset(edge: .bottom) {
                Text(error.isEmpty ? (sections.isEmpty ? Strings.Story.highlightsEmpty : Strings.Story.highlightsHint) : error)
                    .font(.footnote).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding()
            }
            .navigationTitle(Strings.Story.toHighlights).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { done(nil) } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
                }
            }
            .alert(Strings.Story.newHighlight, isPresented: $creating) {
                TextField(Strings.Space.nameSection, text: $title)
                Button(Strings.Chat.create) { create() }
                Button(Strings.Common.cancel, role: .cancel) {}
            } message: { Text(Strings.Story.highlightRule) }
        }
        .onAppear { if sections.isEmpty { sections = kit.knownHighlights(kit.store.selfID) } }
        .task {
            do {
                sections = try await kit.highlights(kit.store.selfID)
                if let fresh = try? await kit.store.service.stories(kit.store.selfID, ids: [story.id]).0.first, fresh.isFull {
                    memberOf = Set(fresh.highlight_ids ?? [])
                }
            } catch { self.error = (error as? ChatError)?.message ?? Strings.Story.highlightsFailed }
            loaded = true
        }
    }

    private func contains(_ section: StoryHighlight) -> Bool {
        if let memberOf { return memberOf.contains(section.id) }
        return section.story_ids?.contains(story.id) == true || story.highlight_ids?.contains(section.id) == true
    }

    /// A second tap takes the story out again, as Instagram's «Добавить в актуальное» does.
    private func remove(from section: StoryHighlight) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await kit.store.service.saveHighlight(["highlight_id": section.id, "remove_ids": [story.id]])
                kit.highlightsChanged()
                done(Strings.Story.removedFrom(section.title))
            } catch { self.error = (error as? ChatError)?.message ?? Strings.Story.removeFailed }
        }
    }

    private func add(to section: StoryHighlight) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await kit.store.service.saveHighlight(["highlight_id": section.id, "add_ids": [story.id]])
                kit.highlightsChanged()
                done(Strings.Story.addedTo(section.title))
            } catch { self.error = (error as? ChatError)?.message ?? Strings.Story.addFailed }
        }
    }

    private func create() {
        let name = String(title.trimmingCharacters(in: .whitespaces).prefix(32))
        guard !name.isEmpty, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await kit.store.service.saveHighlight(["client_request_id": UUID().uuidString.lowercased(), "title": name, "story_ids": [story.id]])
                kit.highlightsChanged()
                done(Strings.Story.highlightCreated(name))
            } catch { self.error = (error as? ChatError)?.message ?? Strings.Story.highlightCreateFailed }
        }
    }
}

/// «Изменить»: the caption, who sees it and sharing; the media and the term stay.
struct StoryEditSheet: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    let story: Story
    /// The story as saved, for the screen showing it.
    var saved: (Story) -> Void = { _ in }
    let done: (String?) -> Void
    @State private var caption: String
    @State private var audience: StoryAudience
    @State private var sharing: Bool
    @State private var allow: [String]
    @State private var except: [String]
    @State private var areas: [StoryArea]
    @State private var mentions: [StoryMentionLabel]
    @State private var mentioning = false
    @State private var saving = false
    @Environment(\.colorScheme) private var scheme
    @State private var leaving = false

    init(kit: StoriesKit, session: ChatSession?, story: Story, saved: @escaping (Story) -> Void = { _ in }, done: @escaping (String?) -> Void) {
        self.kit = kit; self.session = session; self.story = story; self.saved = saved; self.done = done
        _caption = State(initialValue: story.caption ?? "")
        _audience = State(initialValue: story.audience ?? .friends)
        _sharing = State(initialValue: story.sharable)
        _allow = State(initialValue: story.allow ?? [])
        _except = State(initialValue: story.except ?? [])
        _areas = State(initialValue: story.areas ?? [])
        _mentions = State(initialValue: StoryCaption.mentions(caption: story.caption ?? "", entities: story.entities ?? []))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(Strings.Story.caption) {
                    TextField(Strings.Story.caption, text: $caption, axis: .vertical).lineLimit(3...8)
                    Button { mentioning = true } label: { Label(Strings.Story.mention, systemImage: "at") }
                    if caption.utf16.count > 2048 { Text(Strings.Story.captionLimit).font(.footnote).foregroundStyle(.red) }
                }
                StoryAudienceSection(kit: kit, session: session, audience: $audience, allow: $allow, except: $except)
                Section {
                    Toggle(Strings.Story.allowSharing, isOn: $sharing)
                }
                // The stickers stay drawn in the story; a removed area only stops answering taps.
                if !areas.isEmpty {
                    Section {
                        ForEach(Array(areas.enumerated()), id: \.offset) { index, area in
                            if area.type == "link" {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(Strings.Story.areaLink, systemImage: Self.icon(area)).font(.subheadline).foregroundStyle(Color.friendsMuted)
                                    TextField("https://", text: Binding(get: { areas.indices.contains(index) ? areas[index].url ?? "" : "" },
                                                                        set: { if areas.indices.contains(index) { areas[index].url = $0 } }))
                                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                }
                            } else {
                                Label(Self.title(area, kit: kit), systemImage: Self.icon(area))
                            }
                        }
                        .onDelete { areas.remove(atOffsets: $0) }
                    } header: { Text(Strings.Story.areas) } footer: {
                        Text(Strings.Story.areasNote)
                    }
                }
            }
            .sheet(isPresented: $mentioning) {
                StoryPersonPicker(kit: kit, session: session) { person in
                    mentioning = false
                    guard let person else { return }
                    let label = "@" + person.name
                    caption += (caption.isEmpty || caption.hasSuffix(" ") ? "" : " ") + label + " "
                    mentions.append(StoryMentionLabel(text: label, userID: person.id))
                }.storyScheme(scheme)
            }
            // «Изменить историю» was cut to «Изменить ист…» between «Отмена» and «Сохранить».
            .navigationTitle(Strings.Story.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Typed changes are not dropped unasked, as in the group and folder editors.
                    Button(Strings.Common.cancel) { if changed { leaving = true } else { done(nil) } }
                        .confirmationDialog(valid ? Strings.Common.saveChangesQuestion : Strings.Common.leaveUnsavedQuestion, isPresented: $leaving, titleVisibility: .visible) {
                            if valid { Button(Strings.Common.save) { save() } }
                            Button(Strings.Common.dontSave, role: .destructive) { done(nil) }
                            Button(Strings.Common.keepEditing, role: .cancel) {}
                        } message: { if !valid { Text(linksValid ? Strings.Story.captionTooLong : Strings.Story.linkInvalid) } }
                }
                ToolbarItem(placement: .confirmationAction) { CommitButton(Strings.Common.save) { save() }.disabled(saving || !valid) }
            }
        }
        .interactiveDismissDisabled(changed)
    }

    private var valid: Bool { linksValid && caption.utf16.count <= 2048 }

    private var changed: Bool {
        caption != (story.caption ?? "") || audience != (story.audience ?? .friends) || sharing != story.sharable
            || allow != (story.allow ?? []) || except != (story.except ?? []) || areas != (story.areas ?? [])
    }

    /// Only http(s) addresses with a host, as when the sticker was placed.
    private var linksValid: Bool {
        areas.allSatisfy { area in
            guard area.type == "link" else { return true }
            guard let url = URL(string: (area.url ?? "").trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased() else { return false }
            return (scheme == "https" || scheme == "http") && !(url.host ?? "").isEmpty
        }
    }

    private func save() {
        guard !saving else { return }
        areas = areas.map { area in
            var area = area
            if area.type == "link" { area.url = area.url?.trimmingCharacters(in: .whitespaces) }
            return area
        }
        saving = true
        var changes: [String: Any] = ["audience": audience.rawValue, "allow_sharing": sharing]
        let entities = StoryCaption.entities(caption: caption, mentions: mentions)
        if caption != (story.caption ?? "") || entities != (story.entities ?? []) {
            changes["caption"] = caption
            changes["entities"] = entities.map(\.payload)
        }
        if areas != (story.areas ?? []) { changes["areas"] = areas.map(\.payload) }
        changes["allow"] = audience == .selected ? allow : []
        changes["except"] = audience == .everyone || audience == .friends ? except : []
        Task {
            do {
                let fresh = try await kit.store.service.edit(story: story.id, changes: changes)
                kit.store.replace(fresh)
                saved(fresh)
                done(Strings.Common.saved)
            } catch {
                saving = false
                done((error as? ChatError)?.message ?? Strings.Common.saveFailed)
            }
        }
    }
}

extension StoryEditSheet {
    static func title(_ area: StoryArea, kit: StoriesKit) -> String {
        switch area.type {
        case "mention": return Strings.Story.areaMentionPrefix + (area.user_id.map { kit.store.name(of: $0) } ?? "")
        case "link": return Strings.Story.areaLinkPrefix + (URL(string: area.url ?? "")?.host ?? area.url ?? "")
        case "place": return Strings.Story.areaPlacePrefix + (area.title ?? "")
        case "reaction": return Strings.Story.areaReactionPrefix + (area.emoji ?? "")
        default: return area.type
        }
    }
    static func icon(_ area: StoryArea) -> String {
        switch area.type { case "mention": return "at"; case "link": return "link"; case "place": return "mappin"; default: return "heart" }
    }
}

/// Who sees a story: the four audiences of Telegram with their lists of people.
struct StoryAudienceSection: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    @Binding var audience: StoryAudience
    @Binding var allow: [String]
    @Binding var except: [String]
    /// Under the section: what the choice means for the story's stickers.
    var note: String?
    @State private var picking: PickMode?
    @Environment(\.colorScheme) private var scheme

    enum PickMode: String, Identifiable { case allow, except; var id: String { rawValue } }

    var body: some View {
        Section {
            ForEach(StoryAudience.allCases, id: \.self) { option in
                Button { audience = option; if option == .selected && allow.isEmpty { picking = .allow } } label: {
                    HStack(spacing: 14) {
                        // The tiles of the profile's rows (ProfileRow): one weight and shape for the four.
                        Group {
                            // Friends wear Pairx's own mark (FriendsGlyph); the other audiences a system symbol.
                            if option == .friends { FriendsGlyph.view(side: 19) }
                            else { Image(systemName: icon(option)).font(.system(size: 15, weight: .semibold)) }
                        }.foregroundStyle(option == .friends ? Color.friendsOnAccentFill : .white)
                            .frame(width: 30, height: 30).background(tint(option), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title)
                            Text(detail(option)).font(.caption).foregroundStyle(Color.friendsMuted)
                        }
                        Spacer()
                        if audience == option { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.friendsAccent) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            // Rows that open a list, as in Settings: the title in the text colour, the value and a chevron.
            if audience == .everyone || audience == .friends {
                Button { picking = .except } label: { listRow(Strings.Story.hideFrom, except.isEmpty ? Strings.Common.nobody : "\(except.count)") }.buttonStyle(.plain)
            }
            if audience == .selected {
                Button { picking = .allow } label: { listRow(Strings.Story.showTo, "\(allow.count)") }.buttonStyle(.plain)
            }
        } header: { Text(Strings.Story.audience) } footer: { if let note { Text(note) } }
        .sheet(item: $picking) { mode in
            StoryPeoplePicker(kit: kit, session: session, title: mode == .allow ? Strings.Story.showTo : Strings.Story.hideFrom, selected: mode == .allow ? allow : except) { ids in
                if mode == .allow { allow = ids } else { except = ids }
                picking = nil
            }.storyScheme(scheme)
        }
    }

    private func listRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(Color.friendsMuted)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.friendsMuted.opacity(0.6))
        }.contentShape(Rectangle())
    }

    private func icon(_ option: StoryAudience) -> String {
        switch option { case .everyone: return "globe"; case .friends: return "person.2.fill"; case .close_friends: return "star.fill"; case .selected: return "lock.fill" }
    }
    /// Close friends green, as their ring is.
    private func tint(_ option: StoryAudience) -> Color {
        switch option { case .everyone: return .teal; case .friends: return .friendsAccentFill; case .close_friends: return .green; case .selected: return .orange }
    }
    private func detail(_ option: StoryAudience) -> String {
        switch option {
        case .everyone: return Strings.Story.audienceEveryone
        case .friends: return Strings.Story.audienceFriends
        case .close_friends: return Strings.Story.audienceClose
        case .selected: return Strings.Story.audienceSelected
        }
    }
}

/// People to choose from: friends who use the chat (`contacts`), then people from personal chats.
struct StoryPeoplePicker: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    let title: String
    @State var selected: [String]
    var friendsOnly = false
    let done: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var people: [StoryUser] = []
    @State private var loaded = false
    @State private var query = ""

    private var shown: [StoryUser] {
        let term = query.trimmingCharacters(in: .whitespaces)
        return people.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || ($0.username ?? "").localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        NavigationStack {
            List(shown, id: \.id) { person in
                Button {
                    if let index = selected.firstIndex(of: person.id) { selected.remove(at: index) } else { selected.append(person.id) }
                } label: {
                    HStack(spacing: 12) {
                        ChatAvatar(url: session?.avatars.url(for: person.mobile_account_id), name: person.name, seed: Int(person.id), size: 36)
                        Text(person.name).lineLimit(1)
                        Spacer()
                        Image(systemName: selected.contains(person.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(person.id) ? Color.friendsAccent : Color.friendsMuted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .overlay {
                if !loaded, people.isEmpty { ProgressView() }
                else if people.isEmpty { Text(friendsOnly ? Strings.Story.noFriendsInChat : Strings.Story.nobodyToPick).foregroundStyle(Color.friendsMuted) }
            }
            .searchable(text: $query, prompt: Strings.ChatList.search)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // «Отмена» leaves the people as they were: the callers keep what `done` gets (close friends go to the server).
                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { CommitButton(Strings.Common.done) { done(selected) } }
            }
        }
        .onAppear { if people.isEmpty { people = kit.memory.recall("people:\(friendsOnly)") ?? [] } }
        .task {
            let found = await StoryPeople.load(kit: kit, session: session, friendsOnly: friendsOnly)
            // Nobody at all is also what a failed request looks like: the people shown stay.
            if !found.isEmpty || people.isEmpty { people = found; kit.memory.keep(found, "people:\(friendsOnly)") }
            loaded = true
        }
    }
}

enum StoryPeople {
    private struct Contacts: Decodable { let users: [StoryUser] }

    /// Friends who use the chat, then (unless only friends) the people of personal chats.
    @MainActor static func load(kit: StoriesKit, session: ChatSession?, friendsOnly: Bool) async -> [StoryUser] {
        guard let session else { return [] }
        var people: [StoryUser] = []
        if kit.preview {
            people = kit.store.users.values.filter { $0.id != kit.store.selfID }.sorted { $0.name < $1.name }
        } else if let found = try? await session.store.client.request("contacts", [:], as: Contacts.self) {
            people = found.users
        }
        kit.store.remember(people)
        guard !friendsOnly else { return people }
        let known = Set(people.map(\.id))
        let partners = session.store.conversations.filter { !$0.isGroup && !$0.is_saved && !$0.peer_id.isEmpty && !known.contains($0.peer_id) }
            .map { StoryUser(id: $0.peer_id, name: $0.name, username: nil, mobile_account_id: $0.mobile_account_id) }
        return people + partners
    }
}
