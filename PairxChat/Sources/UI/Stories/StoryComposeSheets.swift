import SwiftUI
import UIKit

/// A sticker answering a story: it goes as its emoji, shown large in the chat.
struct StoryReplyStickers: View {
    let pick: (String?) -> Void
    private static let more = ["🤔", "😴", "🤗", "😇", "🙃", "😅", "🫶", "🤝", "👌", "✌️", "🤞", "🙌", "💔", "💜", "💚", "🧡", "🌸", "🌈", "⭐️", "⚡️",
                               "🎂", "🍿", "🎬", "📸", "🏆", "🥇", "🎯", "🎸", "🚗", "✈️"]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                    ForEach(StoryStickerSheet.emoji + Self.more, id: \.self) { item in
                        Button { pick(item) } label: { Text(item).font(.system(size: 46)).frame(maxWidth: .infinity, minHeight: 58) }
                            .buttonStyle(.plain).accessibilityLabel(Strings.Story.replyWith(item))
                    }
                }.padding()
            }
            .navigationTitle(Strings.Story.replySticker).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { pick(nil) } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close) } }
        }
    }
}

/// Stickers for a story: the interactive ones (mention, link, place on the campus map, reaction) and emoji.
struct StoryStickerSheet: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    let pick: (StoryCanvasItem.Kind?) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var mode: Mode?
    @State private var link = "https://"
    @State private var placeQuery = ""

    enum Mode: String, Identifiable { case mention, link, place, reaction; var id: String { rawValue } }
    static let emoji = ["😀", "😂", "🥰", "😍", "😎", "🤩", "🥳", "😭", "😡", "🤯", "👍", "👏", "🙏", "💪", "🔥", "✨", "💯", "🎉", "❤️", "💙",
                                "📚", "✏️", "🎓", "🧪", "💻", "☕️", "🍕", "⚽️", "🎮", "🎧", "📍", "🚀", "🌙", "☀️", "🌧️", "❄️", "🍀", "🐱", "🐶", "👀"]
    private static let reactions = ["❤️", "🔥", "😂", "😮", "👏", "😢", "🎉", "👍"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        chip(Strings.Story.mention, "at") { mode = .mention }
                        chip(Strings.Story.areaLink, "link") { mode = .link }
                        chip(Strings.Story.place, "mappin.and.ellipse") { mode = .place }
                        chip(Strings.Story.reaction, "heart.circle") { mode = .reaction }
                    }
                    Text(Strings.Story.emoji).font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(Self.emoji, id: \.self) { item in
                            Button { pick(.emoji(item)) } label: { Text(item).font(.system(size: 38)) }.buttonStyle(.plain)
                        }
                    }
                }.padding()
            }
            .navigationTitle(Strings.Composer.stickers).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { pick(nil) } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close) } }
            .sheet(item: $mode) { mode in
                Group {
                    switch mode {
                    case .mention:
                        StoryPersonPicker(kit: kit, session: session) { person in
                            self.mode = nil
                            if let person { pick(.mention(user: person.id, name: person.name)) }
                        }
                    case .link:
                        NavigationStack {
                            Form {
                                Section {
                                    TextField("https://", text: $link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                } footer: { Text(Strings.Story.linkNote) }
                            }
                            .navigationTitle(Strings.Story.areaLink).navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { self.mode = nil } }
                                ToolbarItem(placement: .confirmationAction) {
                                    CommitButton(Strings.Group.add) { self.mode = nil; pick(.link(link.trimmingCharacters(in: .whitespaces))) }.disabled(!Self.valid(link))
                                }
                            }
                        }.presentationDetents([.medium])
                    case .place:
                        NavigationStack {
                            List {
                                if !placeQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                                    Button { self.mode = nil; pick(.place(title: placeQuery.trimmingCharacters(in: .whitespaces), building: nil, room: nil)) } label: {
                                        Label("«\(placeQuery)»", systemImage: "mappin")
                                    }
                                }
                            }
                            .searchable(text: $placeQuery, prompt: Strings.Story.placeSearch)
                            .navigationTitle(Strings.Story.place).navigationBarTitleDisplayMode(.inline)
                            .storyCloseButton { self.mode = nil }
                        }
                    case .reaction:
                        NavigationStack {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 18) {
                                ForEach(Self.reactions, id: \.self) { item in
                                    Button { self.mode = nil; pick(.reaction(item)) } label: { Text(item).font(.system(size: 46)) }.buttonStyle(.plain)
                                }
                            }.padding()
                            .navigationTitle(Strings.Story.reaction).navigationBarTitleDisplayMode(.inline)
                            .storyCloseButton { self.mode = nil }
                        }.presentationDetents([.medium])
                    }
                }.storyScheme(scheme)
            }
        }
    }

    private func chip(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 14)
                .contentShape(RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).glassTile(cornerRadius: 14)
    }

    static func valid(_ link: String) -> Bool {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
        return !(url.host ?? "").isEmpty
    }
}

/// One person for a mention.
struct StoryPersonPicker: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    let pick: (StoryUser?) -> Void
    @State private var people: [StoryUser] = []
    @State private var loaded = false
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(people.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }, id: \.id) { person in
                Button { pick(person) } label: {
                    HStack(spacing: 12) {
                        ChatAvatar(url: session?.avatars.url(for: person.mobile_account_id), name: person.name, seed: Int(person.id), size: 36)
                        VStack(alignment: .leading) {
                            Text(person.name)
                            if let username = person.username { Text("@" + username).font(.caption).foregroundStyle(Color.friendsMuted) }
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .overlay {
                if !loaded { ProgressView() }
                else if people.isEmpty { Text(Strings.Story.nobodyToMention).foregroundStyle(Color.friendsMuted) }
            }
            .searchable(text: $query, prompt: Strings.Story.mentionSearch)
            .navigationTitle(Strings.Story.mention).navigationBarTitleDisplayMode(.inline)
            .storyCloseButton { pick(nil) }
        }
        .task { people = await StoryPeople.load(kit: kit, session: session, friendsOnly: false); loaded = true }
    }
}

/// Before publishing: who sees it, for how long, screenshots and sharing, «Актуальное», the caption.
struct StoryPublishSheet: View {
    let kit: StoriesKit
    weak var session: ChatSession?
    @State var draft: StoryDraft
    /// Several picked at once: each becomes a story with these settings.
    var count = 1
    /// The batch limit leaves the end of a long video out.
    var cut = false
    /// The story as edited, beside the caption, as Instagram's last step shows it.
    var preview: UIImage?
    let done: (StoryDraft?) -> Void
    @State private var highlights: [StoryHighlight] = []
    @State private var mentions: [StoryMentionLabel] = []
    @State private var mentioning = false
    @Environment(\.colorScheme) private var scheme

    private static func checkmark(_ scheme: ColorScheme) -> UIImage {
        let color = UIColor.pairxOnAccentFill.resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
        return UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))!
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    private func publish() {
        var result = draft
        result.entities = StoryCaption.entities(caption: result.caption, mentions: mentions)
        done(result)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        if let preview {
                            Image(uiImage: preview).resizable().scaledToFill().frame(width: 54, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(alignment: .bottomTrailing) {
                                    if count > 1 {
                                        Text("\(count)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(.black.opacity(0.6))).padding(4)
                                    }
                                }
                                .accessibilityHidden(true)
                        }
                        TextField(Strings.Story.captionPlaceholder, text: $draft.caption, axis: .vertical).lineLimit(preview == nil ? 2...6 : 4...6)
                    }
                    Button { mentioning = true } label: { Label(Strings.Story.mention, systemImage: "at") }
                    // The count only near the limit.
                    if draft.caption.utf16.count > 1900 {
                        Text(Strings.Story.captionCount(draft.caption.utf16.count)).font(.footnote.monospacedDigit())
                            .foregroundStyle(draft.caption.utf16.count > 2048 ? Color.red : Color.friendsMuted)
                    }
                } header: { Text(Strings.Story.caption) } footer: {
                    Text(cut ? Strings.Story.countCut(count)
                         : count > 1 ? Strings.Story.countSplit(count)
                         : Strings.Story.linksTappable)
                }
                StoryAudienceSection(kit: kit, session: session, audience: $draft.audience, allow: $draft.allow, except: $draft.except,
                                     note: draft.areas.contains(where: { $0.type == "mention" }) ? Strings.Story.mentionRule : nil)
                Section(Strings.Story.period) {
                    Picker(Strings.Story.period, selection: $draft.period) {
                        ForEach(StoryPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                        // The segments are a track of their own: a card around them was a second backing.
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    Toggle(Strings.Story.allowSharing, isOn: $draft.allowSharing)
                } footer: { Text(Strings.Story.sharingNote) }
                if !highlights.isEmpty {
                    // The sections' circles, as «В актуальное» in the viewer and the profile draw them.
                    Section(Strings.Story.addToHighlights) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(highlights) { section in
                                    let chosen = draft.highlightIDs.contains(section.id)
                                    Button {
                                        if let index = draft.highlightIDs.firstIndex(of: section.id) { draft.highlightIDs.remove(at: index) } else { draft.highlightIDs.append(section.id) }
                                        UISelectionFeedbackGenerator().selectionChanged()
                                    } label: {
                                        VStack(spacing: 6) {
                                            HighlightCover(cover: section.cover).frame(width: 56, height: 56)
                                                .overlay(Circle().stroke(chosen ? Color.friendsAccentFill : Color.friendsMuted.opacity(0.35), lineWidth: chosen ? 2.5 : 1.5).padding(-3))
                                                .overlay(alignment: .bottomTrailing) {
                                                    if chosen {
                                                        Image(systemName: "checkmark.circle.fill").font(.body)
                                                            .symbolRenderingMode(.palette).foregroundStyle(Color.friendsOnAccentFill, Color.friendsAccentFill)
                                                            .background(Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)).padding(1)).offset(x: 3, y: 3)
                                                    }
                                                }
                                            Text(section.title).font(.caption).lineLimit(1)
                                        }.frame(width: 66)
                                    }.buttonStyle(.plain)
                                        .accessibilityLabel(section.title).accessibilityAddTraits(chosen ? .isSelected : [])
                                }
                            }.padding(.horizontal, 16).padding(.vertical, 10)
                        }
                        .listRowInsets(EdgeInsets())
                    }
                }
            }
            .navigationTitle(Strings.Story.publishing).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // As the system sheets of iOS 26: a back chevron and the prominent ✓; words before iOS 26.
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button { done(nil) } label: { Label(Strings.Common.back, systemImage: "chevron.backward") }.tint(.primary)
                    } else {
                        Button(Strings.Common.back) { done(nil) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    let blocked = draft.caption.utf16.count > 2048 || (draft.audience == .selected && draft.allow.isEmpty)
                    if #available(iOS 26.0, *) {
                        // The prominent glass of the other sheets' commit buttons (CommitButton): the toolbar
                        // paints a template glyph with the tint, so the ✓ is drawn in the fill's own ink already.
                        Button(action: publish) {
                            Label { Text(Strings.Story.publish) } icon: { Image(uiImage: Self.checkmark(scheme)) }
                        }
                        .buttonStyle(.glassProminent).tint(.friendsAccentFill).disabled(blocked)
                    } else {
                        Button(Strings.Story.publish, action: publish).bold().disabled(blocked)
                    }
                }
            }
        }
        .task { highlights = (try? await kit.store.service.highlights(kit.store.selfID)) ?? [] }
        .sheet(isPresented: $mentioning) {
            StoryPersonPicker(kit: kit, session: session) { person in
                mentioning = false
                guard let person else { return }
                let label = "@" + person.name
                draft.caption += (draft.caption.isEmpty || draft.caption.hasSuffix(" ") ? "" : " ") + label + " "
                mentions.append(StoryMentionLabel(text: label, userID: person.id))
            }.storyScheme(scheme)
        }
    }
}
