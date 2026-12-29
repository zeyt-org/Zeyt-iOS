import SwiftUI
import UIKit

/// Where story screens open from SwiftUI pages that have no host of their own (profile).
@MainActor enum StoryPresenter {
    static var kit: StoriesKit? { ChatRuntime.shared.session?.stories }
    static var session: ChatSession? { ChatRuntime.shared.session }

    /// The app's own window, not the call's that may still be key (AppsRuntime.topController).
    static func top() -> UIViewController? { AppsRuntime.topController() }

    /// A fixed list of stories (a section of «Актуальное», the archive) in the viewer.
    static func open(title: String, stories: [Story], start: Int = 0, users: [StoryUser] = []) {
        // Its stories came from the network: a cover tapped twice opens one viewer, not two.
        guard let kit, let session, !stories.isEmpty, !(top() is StoryViewerController) else { return }
        kit.store.remember(users)
        let viewer = StoryViewerController(kit: kit, session: session, fixed: stories, title: title, start: start)
        onTop { $0.present(viewer, animated: true) }
    }

    /// A tap that opens a screen: right after the one before has gone, and not a second time over one still coming.
    private static func onTop(_ present: @escaping @MainActor (UIViewController) -> Void) {
        guard var top = top() else { return }
        while top.isBeingDismissed, let under = top.presentingViewController { top = under }
        guard !top.isBeingPresented else { return }
        let presenter = top
        presenter.whenFree { [weak presenter] in if let presenter { present(presenter) } }
    }

    static func sheet<Content: View>(_ content: Content, large: Bool = false) {
        guard let session else { return }
        let host = UIHostingController(rootView: content.environment(\.colorScheme, session.current.dark ? .dark : .light).pairxTint())
        host.sheetPresentationController?.detents = large ? [.large()] : [.medium(), .large()]
        host.sheetPresentationController?.prefersGrabberVisible = true
        onTop { $0.present(host, animated: true) }
    }

    static func camera() {
        guard let kit, let session else { return }
        onTop { StoryComposer.start(kit: kit, session: session, from: $0) }
    }

    /// A person's active stories from their photo (mine from my profile).
    static func person(_ user: String) {
        guard let kit, let session else { return }
        let viewer = StoryViewerController(kit: kit, session: session, peers: [user], start: user)
        viewer.onPlace = { room, title in StoryPlaces.open(room: room, title: title) }
        onTop { $0.present(viewer, animated: true) }
    }
}

/// My stories around my profile photo: a ring while some are active, and «Открыть историю».
@MainActor final class MyStoriesRing: ObservableObject {
    @Published private(set) var ring: StoryRing?
    private var listener: UUID?
    private weak var kit: StoriesKit?

    func start() {
        if listener == nil, let kit = StoryPresenter.kit {
            self.kit = kit
            listener = kit.listen { [weak self] in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        if let listener, let kit { kit.stopListening(listener) }
        listener = nil
    }

    func open() {
        guard let kit = StoryPresenter.kit else { return }
        StoryPresenter.person(kit.store.selfID)
    }

    private func refresh() {
        guard let kit = StoryPresenter.kit, kit.offered, let mine = kit.store.mine else { ring = nil; return }
        ring = StoryRing(unread: mine.hasUnread, closeFriends: false)
    }
}

/// The ring of `StoryRingOutline` for SwiftUI photos.
struct StoryRingCircle: View {
    let ring: StoryRing
    var lineWidth: CGFloat = 3

    var body: some View {
        Circle().strokeBorder(AngularGradient(colors: colors, center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)),
                              lineWidth: ring.unread ? lineWidth : max(1, lineWidth * 0.65))
            .allowsHitTesting(false)
    }

    private var colors: [Color] {
        guard ring.unread else { return [Color(uiColor: .systemGray3), Color(uiColor: .systemGray3)] }
        let stops = (ring.closeFriends ? StoryRingView.closeGradient : StoryRingView.gradient).map { Color(cgColor: $0) }
        return stops + [stops[0]]
    }
}

/// «Актуальное» of my profile, right under the photo and above every list, as Instagram shows it: a bare row of circles,
/// «Новое» first even without sections. The order of the sections is in a circle's menu.
struct StoriesProfileStrip: View {
    @State private var highlights: [StoryHighlight] = []
    @State private var listener: UUID?
    /// The kit changes with every view, reaction and upload step: the sections are read again once it settles.
    @State private var reload: Task<Void, Never>?

    var body: some View {
        if let kit = StoryPresenter.kit, kit.offered {
            // To the screen's edges, so the circles scroll under them; the first one lines up with the groups.
            // Only once there is a section: an empty strip held a lone «Новое» circle (it is a row of «Мои истории» now).
            Group {
                if highlights.isEmpty {
                    Color.clear.frame(height: 0)
                } else {
                    HighlightsStrip(kit: kit, user: kit.store.selfID, highlights: highlights, own: true, inset: 16) { Task { await load(kit) } }
                        .padding(.horizontal, -20).padding(.top, 18)
                }
            }
                .task { if highlights.isEmpty { highlights = kit.knownHighlights(kit.store.selfID) }; await load(kit) }
                .onAppear { if listener == nil { listener = kit.listen { scheduleLoad(kit) } } }
                .onDisappear {
                    if let listener { kit.stopListening(listener) }
                    listener = nil
                    reload?.cancel(); reload = nil
                }
        }
    }

    private func scheduleLoad(_ kit: StoriesKit) {
        reload?.cancel()
        reload = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await load(kit)
        }
    }

    private func load(_ kit: StoriesKit) async {
        guard !kit.store.selfID.isEmpty, let found = try? await kit.highlights(kit.store.selfID) else { return }
        highlights = found
    }
}

/// «Мои истории» of the profile: the camera, the archive and the settings as rows of a group, like the rest of it.
struct StoriesProfileGroup: View {
    var body: some View {
        if let kit = StoryPresenter.kit, kit.available {
            ProfileGroup {
                ProfileRow(icon: "camera", tint: Color(uiColor: .pairxAccent), title: Strings.Story.new, plain: true) { StoryPresenter.camera() }
                ProfileDivider()
                // A section of «Актуальное»: the profile shows the strip only once there is one.
                ProfileRow(icon: "plus.circle", tint: Color(uiColor: .pairxAccent), title: Strings.Story.newHighlightSection, plain: true) {
                    StoryPresenter.sheet(HighlightEditorSheet(kit: kit, highlight: nil) {}, large: true)
                }
                ProfileDivider()
                ProfileRow(icon: "archivebox", tint: Color(uiColor: .pairxAccent), title: Strings.Story.archive, plain: true) { StoryPresenter.sheet(StoryArchiveScreen(kit: kit), large: true) }
                ProfileDivider()
                ProfileRow(icon: "gearshape", tint: Color(uiColor: .pairxAccent), title: Strings.Story.settings, plain: true) { StoryPresenter.sheet(StorySettingsScreen(kit: kit), large: true) }
            }
        }
    }
}

/// «Актуальное»: circles of sections with their covers, as Instagram's highlights; mine with «Новое».
struct HighlightsStrip: View {
    let kit: StoriesKit
    let user: String
    let highlights: [StoryHighlight]
    let own: Bool
    /// The margin inside the scroll view: wider where the strip runs to the screen's edges.
    var inset: CGFloat = 2
    var changed: () -> Void = {}
    @State private var deleting: StoryHighlight?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 16) {
                if own {
                    Button { StoryPresenter.sheet(HighlightEditorSheet(kit: kit, highlight: nil) { changed() }, large: true) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "plus").font(.title2).frame(width: 62, height: 62)
                                .overlay(Circle().stroke(Color(uiColor: .pairxMuted).opacity(0.5), lineWidth: 1.5))
                            Text(Strings.Story.newSection).font(.caption).lineLimit(1)
                        }.frame(width: 70)
                    }.buttonStyle(.plain)
                }
                ForEach(highlights) { section in
                    Button { open(section) } label: {
                        VStack(spacing: 6) {
                            HighlightCover(cover: section.cover).frame(width: 62, height: 62)
                                .overlay(Circle().stroke(Color(uiColor: .pairxMuted).opacity(0.35), lineWidth: 1.5).padding(-3))
                            Text(section.title).font(.caption).lineLimit(1)
                        }.frame(width: 70)
                    }.buttonStyle(.plain)
                        .contextMenu {
                            if own {
                                Button { StoryPresenter.sheet(HighlightEditorSheet(kit: kit, highlight: section) { changed() }, large: true) } label: { Label(Strings.Common.change, systemImage: "pencil") }
                                if highlights.count > 1 {
                                    Button { StoryPresenter.sheet(HighlightOrderSheet(kit: kit, highlights: highlights) { changed() }, large: true) } label: {
                                        Label(Strings.Story.reorder, systemImage: "arrow.up.arrow.down")
                                    }
                                }
                                Button(role: .destructive) { deleting = section } label: { Label(Strings.Story.deleteSection, systemImage: "trash") }
                            }
                        }
                }
            // The cover's ring stands 3 pt outside its circle: room for it inside the scroll view, which clips.
            }.padding(.horizontal, inset).padding(.vertical, 4)
        }
        .confirmationDialog(Strings.Story.deleteSectionQuestion(deleting?.title ?? ""), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { section in
            Button(Strings.Common.delete, role: .destructive) { Task { try? await kit.store.service.deleteHighlight(section.id); changed() } }
        } message: { _ in Text(Strings.Story.stayInArchive) }
    }

    private func open(_ section: StoryHighlight) {
        Task {
            guard let page = try? await kit.store.service.highlightStories(section.id, cursor: nil) else { return }
            StoryPresenter.open(title: section.title, stories: page.stories, users: page.users)
        }
    }
}

/// Stories' covers for grids, circles and cards, decoded to the size they are shown at, off the main thread: whole, a
/// 1080×1920 cover takes eight megabytes and was decoded as it was first drawn. A few stay in memory until sign-out.
@MainActor enum StoryCovers {
    private static let memory: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 32 * 1024 * 1024; return c }()
    /// Which account's covers these are: one decoded across a sign-out is not kept.
    private static var generation = 0

    /// The cover of a story's file, its long side at most `side` pixels.
    static func image(_ file: URL, side: Int) async -> UIImage? {
        let key = "\(file.path)#\(side)" as NSString
        if let image = memory.object(forKey: key) { return image }
        let started = generation
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            MediaEditRendering.decode(file, maxEdge: side).map { UIImage(cgImage: $0) }
        }.value
        guard let image, started == generation else { return nil }
        memory.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        return image
    }

    static func clear() {
        generation += 1
        memory.removeAllObjects()
    }
}

/// A section's cover: the story's poster, the blurred placeholder until it loads.
struct HighlightCover: View {
    let cover: StoryHighlightCover?
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Circle().fill(Color(uiColor: .pairxMuted).opacity(0.2))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if let thumb = cover.flatMap({ Data(base64Encoded: $0.thumb) }).flatMap(UIImage.init(data:)) {
                Image(uiImage: thumb).resizable().scaledToFill().blur(radius: 4)
            }
        }
        .clipShape(Circle())
        .task(id: cover?.poster) {
            guard let cover, let kit = StoryPresenter.kit else { return }
            let media = StoryMedia(kind: "photo", url: cover.poster, poster: cover.poster, thumb: cover.thumb, width: 0, height: 0, duration_ms: nil)
            // The largest circle is 64 pt wide, a cover 9:16.
            guard let file = await kit.file(media), let picture = await StoryCovers.image(file, side: 360), !Task.isCancelled else { return }
            image = picture
        }
    }
}

/// My archive: every story, newest first, in a grid of covers by month; a tap plays from there.
struct StoryArchiveScreen: View {
    let kit: StoriesKit
    @State private var stories: [Story] = []
    @State private var next: String?
    @State private var loading = false
    /// The next page is on its way, not the first anew.
    @State private var further = false
    @State private var users: [StoryUser] = []
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if stories.isEmpty && !loading {
                    VStack(spacing: 10) {
                        PairxAnimationImage(animation: problem == nil ? .archive : .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                        Text(problem ?? Strings.Story.archiveEmpty)
                            .multilineTextAlignment(.center).foregroundStyle(Color(uiColor: .pairxMuted))
                        if problem != nil { Button(Strings.Common.retry) { Task { await load(more: false) } }.glassButton().padding(.top, 4) }
                    }.padding(40)
                }
                // By month, newest first, as the Photos library and Instagram's archive group them.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(months, id: \.title) { month in
                        Section {
                            ForEach(month.items, id: \.story.id) { item in
                                Button { StoryPresenter.open(title: Strings.ChatList.archive, stories: stories, start: item.index, users: users) } label: {
                                    StoryGridCell(story: item.story)
                                }.buttonStyle(.plain)
                                    .onAppear { if item.index == stories.count - 1, next != nil { Task { await load(more: true) } } }
                            }
                        } header: {
                            Text(month.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                if loading, stories.isEmpty || further { ProgressView().padding() }
            }
            .navigationTitle(Strings.Story.archive).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
                }
            }
        }
        .onAppear { if stories.isEmpty, let known = kit.memory.recall("archive", as: StoryPage.self) { stories = known.stories; users = known.users } }
        .task { await load(more: false) }
    }

    /// The stories in months, each with its place in the whole list (the viewer plays from there).
    private var months: [(title: String, items: [(index: Int, story: Story)])] {
        let calendar = Calendar.current
        let thisYear = calendar.component(.year, from: Date())
        var result: [(title: String, items: [(index: Int, story: Story)])] = []
        for (index, story) in stories.enumerated() {
            let date = Date(timeIntervalSince1970: story.date)
            let title = Date.formatter(calendar.component(.year, from: date) == thisYear ? "LLLL" : "LLLL yyyy").string(from: date).capitalized(with: AppLanguage.locale)
            if result.last?.title == title { result[result.count - 1].items.append((index, story)) } else { result.append((title, [(index, story)])) }
        }
        return result
    }

    private func load(more: Bool) async {
        guard !loading else { return }
        loading = true; further = more
        defer { loading = false }
        let page: StoryPage
        do { page = try await kit.store.service.archive(cursor: more ? next : nil) } catch {
            if !more { problem = (error as? ChatError)?.message ?? Strings.Story.archiveFailed }
            return
        }
        problem = nil
        if !more { kit.memory.keep(page, "archive") }
        stories = more ? stories + page.stories : page.stories
        users = page.users
        next = page.next
    }
}

struct StoryGridCell: View {
    let story: Story
    var selected: Bool? = nil
    @State private var image: UIImage?
    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(uiColor: .pairxMuted).opacity(0.2))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if let thumb = story.media?.thumbData.flatMap(UIImage.init(data:)) { Image(uiImage: thumb).resizable().scaledToFill().blur(radius: 6) }
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.day(story.date)).font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.4), in: Capsule())
                Spacer()
                HStack {
                    if story.media?.isVideo == true { Image(systemName: "play.fill").font(.caption).foregroundStyle(.white) }
                    Spacer()
                    if let selected { Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Color.friendsAccent : .white) }
                }
            }.padding(6)
        }
        .aspectRatio(9 / 16, contentMode: .fill)
        .clipped()
        .task(id: story.id) {
            guard let media = story.media, let kit = StoryPresenter.kit, let file = await kit.file(media, poster: true),
                  // A third of the screen's width, 9:16.
                  let picture = await StoryCovers.image(file, side: 800), !Task.isCancelled else { return }
            image = picture
        }
    }

    static func day(_ date: Double) -> String {
        Date.formatter("d MMM").string(from: Date(timeIntervalSince1970: date))
    }
}

/// A new section from archived stories, or changes to one: title and stories.
struct HighlightEditorSheet: View {
    let kit: StoriesKit
    let highlight: StoryHighlight?
    let changed: () -> Void
    @State private var title = ""
    @State private var stories: [Story] = []
    @State private var picked: [String] = []
    /// The section's cover, one of its stories; nil keeps the first, as the server does.
    @State private var cover: String?
    @State private var error = ""
    @State private var saving = false
    @State private var loaded = false
    @State private var leaving = false
    /// What the section held when opened, in its order: all of it, past the first page and past the loaded archive.
    @State private var original: [String] = []
    /// Why the section's stories did not load. Without all of them it is not edited: the server replaces the whole list.
    @State private var unread: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            // A system list, as the other story sheets: the grid goes row by row, so its pictures still load lazily.
            List {
                Section {
                    TextField(Strings.Story.sectionName, text: $title)
                        .onChange(of: title) { value in if value.count > 32 { title = String(value.prefix(32)) } }
                } footer: { Text(Strings.Story.highlightRule) }
                if !pickedStories.isEmpty {
                    Section(Strings.Story.cover) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(pickedStories) { story in
                                    Button { cover = story.id } label: {
                                        StoryCoverChoice(story: story, selected: (cover ?? pickedStories.first?.id) == story.id)
                                    }.buttonStyle(.plain).accessibilityLabel(Strings.Story.coverFrom(StoryGridCell.day(story.date)))
                                }
                            }.padding(.horizontal).padding(.vertical, 8)
                        }
                        .listRowInsets(EdgeInsets())
                    }
                }
                Section(Strings.Story.pickStories) {
                    if let unread {
                        Text(unread).foregroundStyle(Color.friendsMuted)
                        Button(Strings.Common.retry) { Task { await load() } }
                    } else if !loaded { ProgressView().frame(maxWidth: .infinity) }
                    else if stories.isEmpty { Text(Strings.Story.archiveEmptyPick).foregroundStyle(Color.friendsMuted) }
                    ForEach(Array(stride(from: 0, to: stories.count, by: 3)), id: \.self) { start in
                        HStack(spacing: 2) {
                            ForEach(start..<start + 3, id: \.self) { index in
                                if index < stories.count {
                                    let story = stories[index]
                                    Button { toggle(story.id) } label: { StoryGridCell(story: story, selected: picked.contains(story.id)) }.buttonStyle(.plain)
                                } else {
                                    Color.clear.aspectRatio(9 / 16, contentMode: .fit)
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 2, trailing: 0))
                        .listRowSeparator(.hidden)
                    }
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(highlight == nil ? Strings.Story.newHighlight : Strings.Story.editSection).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Strings.Common.cancel) { if edited { leaving = true } else { dismiss() } }
                        .confirmationDialog(valid ? Strings.Common.saveChangesQuestion : Strings.Common.leaveUnsavedQuestion, isPresented: $leaving, titleVisibility: .visible) {
                            if valid { Button(Strings.Common.save) { save() } }
                            Button(Strings.Common.dontSave, role: .destructive) { dismiss() }
                            Button(Strings.Common.keepEditing, role: .cancel) {}
                        } message: { if !valid { Text(Strings.Story.sectionNeeds) } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    CommitButton(highlight == nil ? Strings.Chat.create : Strings.Common.save) { save() }.disabled(saving || !loaded || !valid)
                }
            }
        }
        .interactiveDismissDisabled(edited)
        .task {
            title = highlight?.title ?? ""
            cover = highlight?.cover?.story_id
            await load()
        }
    }

    private func load() async {
        unread = nil
        if let highlight {
            do {
                let ids = try await kit.store.service.allHighlightStories(highlight.id)
                original = ids
                picked = ids
            } catch {
                unread = (error as? ChatError)?.message ?? Strings.Files.loadFailed
                return
            }
        }
        var cursor: String?
        var all: [Story] = []
        repeat {
            guard let page = try? await kit.store.service.archive(cursor: cursor) else { break }
            all += page.stories
            cursor = page.next
        } while cursor != nil && all.count < 300
        stories = all
        loaded = true
    }

    private var valid: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty && !picked.isEmpty }

    private var edited: Bool {
        guard loaded else { return false }
        return title != (highlight?.title ?? "") || Set(picked) != Set(original) || cover != highlight?.cover?.story_id
    }

    private func toggle(_ id: String) {
        if let index = picked.firstIndex(of: id) { picked.remove(at: index) } else { picked.append(id) }
        if let cover, !picked.contains(cover) { self.cover = nil }
    }

    /// The chosen stories in the section's order (oldest first).
    private var pickedStories: [Story] { stories.reversed().filter { picked.contains($0.id) } }

    private func save() {
        // `disabled` comes with the next drawing: the second of two quick taps is still in time.
        guard !saving, loaded else { return }
        saving = true
        let name = String(title.trimmingCharacters(in: .whitespaces).prefix(32))
        // In the order of the archive (oldest first), as Instagram shows a section. Stories of the section older than
        // the loaded part of the archive stay where they were, before the rest.
        let shown = Set(stories.map(\.id))
        let ordered = original.filter { !shown.contains($0) && picked.contains($0) } + stories.reversed().map(\.id).filter { picked.contains($0) }
        var payload: [String: Any] = ["title": name, "story_ids": ordered]
        if let cover, ordered.contains(cover) { payload["cover_story_id"] = cover }
        if let highlight { payload["highlight_id"] = highlight.id } else { payload["client_request_id"] = UUID().uuidString.lowercased() }
        Task {
            do {
                _ = try await kit.store.service.saveHighlight(payload)
                changed()
                dismiss()
            } catch {
                saving = false
                self.error = (error as? ChatError)?.message ?? Strings.Story.sectionSaveFailed
            }
        }
    }
}

/// A story as a candidate cover: its poster in a circle, ringed when chosen.
struct StoryCoverChoice: View {
    let story: Story
    let selected: Bool
    var body: some View {
        StoryGridCell(story: story).frame(width: 64, height: 64).clipShape(Circle())
            .overlay(Circle().stroke(selected ? Color.friendsAccent : Color.clear, lineWidth: 3).padding(-4))
            .overlay(alignment: .bottomTrailing) {
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.friendsAccent).background(Circle().fill(.background)) }
            }
            .padding(4)
    }
}

/// «Изменить порядок»: the sections dragged into place, as in Instagram; saved at once for every viewer.
struct HighlightOrderSheet: View {
    let kit: StoriesKit
    @State var highlights: [StoryHighlight]
    let changed: () -> Void
    @State private var saving = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(highlights) { section in
                        HStack(spacing: 12) {
                            HighlightCover(cover: section.cover).frame(width: 40, height: 40)
                            Text(section.title)
                            Spacer()
                            Text("\(section.count)").foregroundStyle(Color(uiColor: .pairxMuted))
                        }
                    }
                    .onMove { highlights.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text(error.isEmpty ? Strings.Story.reorderHint : error)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(Strings.Story.sectionOrder).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { CommitButton(Strings.Common.done) { save() }.disabled(saving) }
            }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            do {
                try await kit.store.service.reorderHighlights(highlights.map(\.id))
                changed()
                dismiss()
            } catch {
                saving = false
                self.error = (error as? ChatError)?.message ?? Strings.Story.orderFailed
            }
        }
    }
}

/// Конфиденциальность → Истории: defaults, replies, the archive, notifications and the lists.
struct StorySettingsScreen: View {
    let kit: StoriesKit
    @State private var settings: StorySettings?
    @State private var picking: Picking?
    @State private var closeFriends: [String] = []
    @State private var hiddenFrom: [String] = []
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    enum Picking: String, Identifiable { case close, hidden; var id: String { rawValue } }

    var body: some View {
        NavigationStack {
            Form {
                if let settings {
                    Section(Strings.Story.defaultAudience) {
                        Picker(Strings.Story.byDefault, selection: Binding(get: { settings.default_audience }, set: { save(["default_audience": $0.rawValue]) })) {
                            ForEach([StoryAudience.everyone, .friends, .close_friends], id: \.self) { Text($0.title).tag($0) }
                        }
                        Picker(Strings.Story.period, selection: Binding(get: { StoryPeriod(rawValue: settings.default_period) ?? .day }, set: { save(["default_period": $0.rawValue]) })) {
                            ForEach(StoryPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    Section {
                        Button { picking = .close } label: { row(Strings.Story.closeFriends, "\(closeFriends.count)", "star.fill", .green) }
                        Button { picking = .hidden } label: { row(Strings.Story.hideMineFrom, hiddenFrom.isEmpty ? Strings.Common.nobody : "\(hiddenFrom.count)", "eye.slash.fill", .gray) }
                    } footer: { Text(Strings.Story.hideFromNote) }
                    Section(Strings.Story.replies) {
                        let repliesValue = settings.replies == "friends" ? "contacts" : settings.replies
                        Picker(Strings.Story.whoCanReply, selection: Binding(get: { repliesValue }, set: { save(["replies": $0]) })) {
                            Text(Strings.Privacy.everyone).tag("everyone"); Text(Strings.Privacy.friends).tag("contacts"); Text(Strings.Privacy.nobody).tag("off")
                        }
                    }
                    Section {
                        Toggle(Strings.Story.saveToArchive, isOn: Binding(get: { settings.archive }, set: { save(["archive": $0]) }))
                        Toggle(Strings.Story.notifyReactions, isOn: Binding(get: { settings.notify_reactions }, set: { save(["notify_reactions": $0]) }))
                    } footer: { Text(Strings.Story.archiveNote) }
                } else if error.isEmpty {
                    ProgressView()
                }
                if !error.isEmpty { Text(error).foregroundStyle(Color(uiColor: .pairxMuted)) }
            }
            .navigationTitle(Strings.Story.stories).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Every change is saved as it is made: the sheet only closes.
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
                }
            }
            .sheet(item: $picking) { mode in
                StoryPeoplePicker(kit: kit, session: StoryPresenter.session, title: mode == .close ? Strings.Story.closeFriends : Strings.Story.hideFromShort,
                                  selected: mode == .close ? closeFriends : hiddenFrom, friendsOnly: mode == .close) { ids in
                    picking = nil
                    Task {
                        do {
                            if mode == .close { closeFriends = try await kit.store.service.closeFriends(ids) }
                            else { hiddenFrom = try await kit.store.service.hiddenFrom(ids) }
                        } catch { self.error = (error as? ChatError)?.message ?? Strings.Story.listSaveFailed }
                    }
                }
            }
        }
        .task {
            do {
                settings = try await kit.store.service.settings([:])
                closeFriends = try await kit.store.service.closeFriends(nil)
                hiddenFrom = try await kit.store.service.hiddenFrom(nil)
            } catch { self.error = (error as? ChatError)?.message ?? Strings.Story.settingsUnavailable }
        }
    }

    private func row(_ title: String, _ value: String, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 14) {
            // The tiles of the profile's rows (ProfileRow).
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityHidden(true)
            Text(title).foregroundStyle(Color.primary).lineLimit(1)
            Spacer()
            Text(value).foregroundStyle(Color(uiColor: .pairxMuted))
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxMuted).opacity(0.6))
        }.contentShape(Rectangle())
    }

    private func save(_ change: [String: Any]) {
        Task {
            do { settings = try await kit.store.service.settings(change) }
            catch { self.error = (error as? ChatError)?.message ?? Strings.Common.saveFailed }
        }
    }
}
