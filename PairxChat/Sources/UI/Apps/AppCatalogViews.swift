import SwiftUI
import UIKit

/// The catalog: no tab of its own — «Приложения» in the
/// attachments of a chat and in the search of chats. Every version of an app here was looked at by a person.

/// Pages of the catalog for one query and category; a late answer to an older query is dropped.
@MainActor final class CatalogModel: ObservableObject {
    @Published private(set) var apps: [CatalogApp] = []
    @Published private(set) var categories: [CatalogCategory] = []
    @Published private(set) var next: Int?
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published private(set) var problem: String?
    private var generation = 0

    func load(_ backend: any AppsBackend, query: String, category: String?, more: Bool = false) async {
        if more && next == nil { return }
        generation += 1
        let mine = generation
        loading = true
        let memory = ChatRuntime.shared.session?.store.memory, key = "catalog:\(query):\(category ?? "")"
        if !more, let known = memory?.recall(key, as: CatalogPage.self) {
            apps = known.apps; categories = known.categories; next = known.next; loaded = true
        }
        do {
            let page = try await backend.catalog(query: query, category: category, offset: more ? next ?? 0 : 0)
            guard mine == generation else { return }
            apps = more ? apps + page.apps.filter { app in !apps.contains { $0.id == app.id } } : page.apps
            categories = page.categories
            next = page.next
            if !more { memory?.keep(page, key) }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            guard mine == generation else { return }
            if !more { apps = [] }
            problem = (error as? AppsError)?.message ?? Strings.Apps.catalogUnavailable
        }
        loading = false
        loaded = true
    }
}

/// A row of the catalog: the app's square, name and the line about it. Every app is for everyone: there is no «18+».
struct CatalogRow: View {
    let app: CatalogApp

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(name: app.name, size: 44, icon: app.icon)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name).font(.body.weight(.medium)).lineLimit(1).foregroundStyle(Color(uiColor: .pairxText))
                    if app.isOfficial { Image(systemName: "checkmark.seal.fill").font(.subheadline).foregroundStyle(.blue).accessibilityLabel(Strings.Apps.officialLabel) }
                }
                Text(app.summary ?? app.category_title ?? Strings.Moderation.app).font(.subheadline).lineLimit(2).foregroundStyle(Color(uiColor: .pairxMuted))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}


/// Categories as chips; «Все» clears the choice. With `games`, the «Игры» chip opens the games' screen (GamesView)
/// instead of filtering, and wears its colours.
struct CatalogChips: View {
    let categories: [CatalogCategory]
    @Binding var selected: String?
    var games: (() -> Void)?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(Strings.Privacy.everyone, nil)
                ForEach(categories) { category in
                    if category.id == "games", let games { gamesChip(category.title, games) } else { chip(category.title, category.id) }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
    }

    private func gamesChip(_ title: String, _ games: @escaping () -> Void) -> some View {
        Button(action: games) {
            Label(title, systemImage: "gamecontroller.fill").font(.subheadline.weight(.heavy))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(Color.white)
                .background(LinearGradient(colors: [Arcade.pink, Arcade.cyan], startPoint: .leading, endPoint: .trailing), in: Capsule())
                .overlay(Capsule().stroke(Arcade.ink, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityHint(Strings.Apps.opensGames)
    }

    private func chip(_ title: String, _ id: String?) -> some View {
        let on = selected == id
        return Button { selected = id } label: {
            Text(title).font(.subheadline.weight(on ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(on ? Color.friendsOnAccentFill : Color(uiColor: .pairxText))
                .background(on ? Color.friendsAccentFill : Color(uiColor: .secondarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The page of an app of the catalog: who made it, what it is, «Открыть» in one's own context and, where the page
/// knows a chat or can ask for one, «Отправить в чат».
struct AppCatalogPage: View {
    let app: CatalogApp
    /// Nil where there is nowhere to send it.
    var send: ((CatalogApp) -> Void)?
    let open: (CatalogApp) -> Void
    @State private var copied = false

    var body: some View {
        // A game's page is the arcade's, wherever it opens from (GamesView, the catalog, the apps' screen).
        if app.category == "games" { ArcadeGamePage(app: app, send: send, open: open) } else { standard }
    }

    private var standard: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    AppIconView(name: app.name, size: 76, icon: app.icon)
                    HStack(spacing: 6) {
                        Text(app.name).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                    }
                    if app.isOfficial { OfficialBadge(prefix: Strings.Apps.appPrefix) }
                    else { Text(app.publisher.map { Strings.Apps.appBy($0) } ?? Strings.Apps.userApp).font(.subheadline).foregroundStyle(Color.friendsMuted) }
                    // The app's own buttons: glass, the main one in the brand blue with white text.
                    HStack(spacing: 10) {
                        Button { open(app) } label: { Text(Strings.Common.open).frame(maxWidth: .infinity) }
                            .glassButton(prominent: true)
                        if let send {
                            Button { send(app) } label: { Label(Strings.Chat.send, systemImage: "paperplane").frame(maxWidth: .infinity) }
                                .glassButton()
                        }
                    }
                    .controlSize(.large)
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            if let summary = app.summary, !summary.isEmpty {
                Section { Text(summary) }
            }
            Section {
                if let category = app.category_title { LabeledContent(Strings.Moderation.category, value: category) }
                LabeledContent(Strings.Moderation.versionLabel, value: "\(app.version)")
                Button {
                    UIPasteboard.general.string = app.link
                    copied = true
                } label: { Label(copied ? Strings.Common.linkCopied : Strings.Common.copyLink, systemImage: copied ? "checkmark" : "link") }
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if !Task.isCancelled { copied = false }
                    }
            } footer: {
                Text(app.isOfficial ? Strings.Apps.officialCatalogNote : Strings.Apps.authorCatalogNote)
            }
        }
        .navigationTitle(app.name).navigationBarTitleDisplayMode(.inline)
    }
}

/// The whole catalog with search and categories, for «Показать все» in the search of chats and «Весь каталог» in the
/// attachments.
struct AppCatalogBrowser: View {
    let backend: any AppsBackend
    var initialQuery = ""
    var send: ((CatalogApp) -> Void)?
    let open: (CatalogApp) -> Void
    @StateObject private var model = CatalogModel()
    @State private var query = ""
    @State private var category: String?
    @State private var started = false

    private struct Key: Equatable { let query: String; let category: String? }

    var body: some View {
        List {
            if !model.categories.isEmpty {
                Section { CatalogChips(categories: model.categories, selected: $category) }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section {
                ForEach(model.apps) { app in
                    NavigationLink { AppCatalogPage(app: app, send: send, open: open) } label: { CatalogRow(app: app) }
                }
                if model.next != nil {
                    Button(model.loading ? Strings.Common.loading : Strings.Common.showMore) { Task { await model.load(backend, query: query, category: category, more: true) } }
                        .disabled(model.loading)
                }
            } footer: {
                if let problem = model.problem { Text(problem) }
                else if model.loaded && model.apps.isEmpty && query.isEmpty {
                    VStack(spacing: 8) {
                        PairxAnimationImage(animation: .catalog).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                        Text(Strings.Apps.catalogEmpty).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity)
                } else if model.loaded && model.apps.isEmpty { Text(Strings.Apps.nothingFound) }
            }
            if !model.loaded { Section { HStack { Spacer(); ProgressView(); Spacer() } }.listRowBackground(Color.clear) }
        }
        .searchable(text: $query, prompt: Strings.Apps.search)
        .navigationTitle(Strings.Apps.catalog).navigationBarTitleDisplayMode(.inline)
        .onAppear { if !started { started = true; query = initialQuery } }
        .task(id: Key(query: query, category: category)) {
            // Typing settles before a request goes.
            if model.loaded { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard !Task.isCancelled else { return }
            await model.load(backend, query: query, category: category)
        }
        .pairxTint()
    }
}

/// «В каталог…» on one's own app: a short name for zeyt.me/app/<name>, a category, the line the catalog shows and
/// the rules for developers. A person looks at the version, usually within a day; afterwards every new version waits
/// for a look before it goes out.
struct AppCatalogSubmitView: View {
    let backend: any AppsBackend
    let app: OwnedApp
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var slug = ""
    @State private var category = "study"
    @State private var summary = ""
    @State private var description = ""
    @State private var categories: [CatalogCategory] = []
    @State private var accepted = false
    @State private var busy = false
    @State private var problem: String?

    private var cleanSlug: String { slug.trimmingCharacters(in: .whitespaces).lowercased() }
    private var slugProblem: String? {
        cleanSlug.isEmpty || CatalogSubmission.isSlug(cleanSlug) ? nil : Strings.Apps.slugRule
    }
    private var cleanSummary: String { summary.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool {
        CatalogSubmission.isSlug(cleanSlug) && accepted && !busy && (!cleanSummary.isEmpty || !description.isEmpty) && cleanSummary.count <= 200
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    AppIconView(name: app.name, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.headline)
                        Text(app.released.map { Strings.Moderation.version($0) } ?? Strings.Apps.inReview).font(.subheadline).foregroundStyle(Color.friendsMuted)
                    }
                }
            }
            Section {
                HStack(spacing: 0) {
                    Text(Brand.links + "/app/").foregroundStyle(Color.friendsMuted)
                    TextField(Strings.Apps.slugPlaceholder, text: $slug)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                }
            } header: { Text(Strings.Apps.shortLink) } footer: {
                Text(slugProblem ?? Strings.Apps.shortLinkNote)
                    .foregroundStyle(slugProblem == nil ? Color.friendsMuted : Color.red)
            }
            Section(Strings.Moderation.category) {
                Picker(Strings.Moderation.category, selection: $category) {
                    ForEach(categories.isEmpty ? [CatalogCategory(id: "study", title: Strings.Apps.categoryStudy)] : categories) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.menu)
            }
            Section {
                TextField(description.isEmpty ? Strings.Apps.whatItDoes : description, text: $summary, axis: .vertical).lineLimit(2...4)
            } header: { Text(Strings.Apps.description) } footer: {
                Text(description.isEmpty ? Strings.Apps.descriptionRule : Strings.Apps.descriptionEmpty)
            }
            Section {
                Toggle(isOn: $accepted) {
                    Text(.init(Strings.Apps.acceptRules)).tint(Color.friendsAccent)
                }
            } footer: {
                Text(Strings.Apps.catalogSubmitNote)
            }
            if let problem { Section { Text(problem).foregroundStyle(.red) } }
        }
        .navigationTitle(Strings.Apps.toCatalogTitle).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else { CommitButton(Strings.Chat.send) { submit() }.disabled(!ready) }
            }
        }
        .task {
            async let page = try? backend.catalog(query: nil, category: nil, offset: 0)
            async let info = try? backend.app(app.id)
            categories = await page?.categories ?? []
            description = await info?.info.version.manifest.description ?? ""
            if slug.isEmpty, let own = app.catalog?.slug { slug = own }
        }
        .pairxTint()
    }

    private func submit() {
        busy = true
        problem = nil
        let submission = CatalogSubmission(slug: cleanSlug, category: category, summary: cleanSummary.isEmpty ? nil : cleanSummary, terms: CatalogSubmission.termsVersion)
        Task {
            do {
                let version = try await backend.submitToCatalog(app: app.id, submission: submission)
                done(Strings.Apps.submitted(app.name, version))
                dismiss()
            } catch {
                problem = (error as? AppsError)?.message ?? Strings.Apps.sendFailedShort
            }
            busy = false
        }
    }
}
