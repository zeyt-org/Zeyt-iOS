import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The apps' screen, one wherever an app is chosen, in the style of
/// Telegram and Discord: the search; «Недавние», a shelf of large icons, the one opened last first (a tap does the screen's
/// action, holding opens it for oneself); «От Pairx»; the catalog's categories and its popular apps, each with the action on
/// its right and its page on a tap; «Новое из кода»; one's own apps.
struct AppPickerSheet: View {
    let backend: any AppsBackend
    /// Chosen for a group's video chat: it goes to the group and opens for everyone.
    var video = false
    /// «Профиль → Приложения» → «Все приложения»: the action is «Открыть» for oneself, nothing goes to a chat.
    var opening = false
    /// The search's words when it opens: «Все приложения» from the chats' search keeps them.
    var initialQuery = ""
    let send: (AppRef) -> Void
    /// What a tap on an app does here.
    private var action: String { opening ? Strings.Common.open : video ? Strings.Apps.launch : Strings.Chat.send }
    private var actionSymbol: String { opening ? "arrow.up.forward.app" : video ? "play.fill" : "paperplane" }
    @ObservedObject private var runtime = AppsRuntime.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.attachBack) private var back
    @Environment(\.colorScheme) private var scheme
    @StateObject private var catalog = CatalogModel()
    @State private var owned: [OwnedApp] = []
    @State private var opened: [OpenedApp] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var category: String?
    /// The «Игры» chip: the games' screen with this screen's action.
    @State private var games = false
    @State private var chosen = false

    private struct Key: Equatable { let query: String; let category: String? }
    /// The catalog's first apps here; «Весь каталог» has the rest.
    private static let shown = 6

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ name: String) -> Bool { term.isEmpty || name.localizedCaseInsensitiveContains(term) }
    private var sendable: [OwnedApp] { owned.filter { $0.released != nil && !$0.blocked && matches($0.name) } }
    /// The one opened last first (`opened_at`; an older service gives the consent's time). One's own draft is among the
    /// opened once its preview was allowed something, but only a released app opens and is sent from here.
    private var recent: [OpenedApp] {
        let drafts = Set(owned.filter { $0.released == nil }.map(\.id))
        return opened.filter { !drafts.contains($0.id) && matches($0.name) }.sorted { $0.openedAt > $1.openedAt }
    }
    /// Nothing anywhere: no recent, own, official or catalog app — the screen offers only «Новое из кода».
    private var empty: Bool {
        loaded && catalog.loaded && term.isEmpty && category == nil && recent.isEmpty && sendable.isEmpty && runtime.official.isEmpty && catalog.apps.isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                // The way to the games (GamesView) above everything while nobody searches: the «Игры» chip shows only with
                // the catalog's own apps, and today its games are all Pairx's.
                if term.isEmpty && category == nil {
                    Section {
                        Button { games = true } label: { GamesBanner() }.buttonStyle(.plain)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0)).listRowBackground(Color.clear)
                }
                if !recent.isEmpty && category == nil { recentShelf }
                // Pairx's own apps, with its check.
                let official = runtime.official.filter { matches($0.name) }
                if !official.isEmpty && category == nil {
                    Section {
                        ForEach(official) { app in row(name: app.name, id: app.id, icon: app.icon, official: true) }
                    } header: { Text(Strings.Apps.fromApp) }
                }
                if !empty { catalogSection }
                if term.isEmpty {
                    Section {
                        if empty { Text(Strings.Apps.noneYet).foregroundStyle(Color.friendsMuted) }
                        NavigationLink {
                            AppComposerView(backend: backend) { made in choose(AppRef(id: made.app.id, name: made.app.name)) }
                        } label: { Label(Strings.Apps.newFromCode, systemImage: "chevron.left.forwardslash.chevron.right") }
                        if !empty { NavigationLink { AppHowToView() } label: { Label(Strings.Apps.howTo, systemImage: "questionmark.circle") } }
                    } footer: { Text(Strings.Apps.pasteHint) }
                }
                if !sendable.isEmpty {
                    Section(Strings.Apps.mine) {
                        ForEach(sendable) { app in row(name: app.name, id: app.id) }
                    }
                }
                if !loaded { Section { HStack { Spacer(); ProgressView(); Spacer() } } }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.Apps.search)
            .navigationDestination(isPresented: $games) {
                GamesView(backend: backend, action: opening ? Strings.Apps.play : action, play: { sendCatalog($0) }, send: { sendCatalog($0) }, open: open)
            }
            .navigationTitle(video ? Strings.Apps.inVideoChat : Strings.ChatList.sectionApps).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { AttachCancelButton { if let back { back() } else { dismiss() } } } }
        }
        .pairxTint()
        .task {
            async let mine = try? backend.ownedApps()
            async let me = try? backend.me()
            owned = await mine ?? []
            opened = await me?.opened ?? []
            loaded = true
        }
        .onAppear { runtime.refreshOfficial(); if query.isEmpty && !initialQuery.isEmpty { query = initialQuery } }
        .task(id: Key(query: term, category: category)) {
            if catalog.loaded { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard !Task.isCancelled else { return }
            await catalog.load(backend, query: term, category: category)
        }
    }

    /// Hidden while the catalog is empty and nobody is looking for anything in it.
    @ViewBuilder private var catalogSection: some View {
        let empty = shownCatalog.isEmpty && term.isEmpty && category == nil
        if !(catalog.loaded && empty) || catalog.problem != nil && !term.isEmpty {
            Section {
                if !catalog.categories.isEmpty && term.isEmpty {
                    CatalogChips(categories: catalog.categories, selected: $category) { games = true }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                ForEach(shownCatalog.prefix(Self.shown)) { app in
                    // The row's page on a tap, the screen's action on the button at its right.
                    HStack(spacing: 8) {
                        NavigationLink { AppCatalogPage(app: app, send: { sendCatalog($0) }, open: open) } label: { CatalogRow(app: app) }
                        Button { sendCatalog(app) } label: {
                            Image(systemName: actionSymbol).font(.body.weight(.semibold)).foregroundStyle(Color.friendsAccent).frame(width: 44, height: 44)
                        }.buttonStyle(.borderless).accessibilityLabel("\(action) «\(app.name)»")
                    }
                }
                if catalog.problem != nil {
                    Button(Strings.Common.retry) { Task { await catalog.load(backend, query: term, category: category) } }
                }
                if shownCatalog.count > Self.shown || catalog.next != nil {
                    NavigationLink(Strings.Apps.wholeCatalog) { AppCatalogBrowser(backend: backend, initialQuery: term, send: { sendCatalog($0) }, open: open) }
                }
            } header: { Text(term.isEmpty && category == nil ? Strings.Apps.popular : Strings.Apps.catalog) } footer: {
                if let problem = catalog.problem { Text(problem) }
                else if catalog.loaded && catalog.apps.isEmpty { Text(Strings.Apps.nothingFound) }
            }
        }
    }

    /// Without a search or a category, official apps are above in «От Pairx» and not repeated here.
    private var shownCatalog: [CatalogApp] {
        term.isEmpty && category == nil && !runtime.official.isEmpty ? catalog.apps.filter { !$0.isOfficial } : catalog.apps
    }

    /// One choice for a sheet: a second tap as it goes sent the app twice.
    private func choose(_ app: AppRef) {
        guard !chosen else { return }
        chosen = true
        send(app)
        dismiss()
    }

    private func sendCatalog(_ app: CatalogApp) {
        choose(AppRef(id: app.id, name: app.name))
    }

    /// «Недавние»: large icons, the one opened last first, as Discord's app launcher; a tap does the screen's action, holding
    /// opens the app for oneself.
    private var recentShelf: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(recent) { app in
                        Button { choose(AppRef(id: app.id, name: app.name)) } label: {
                            VStack(spacing: 6) {
                                AppIconView(name: app.name, size: 60, icon: app.icon)
                                Text(app.name).font(.caption).foregroundStyle(Color.primary).lineLimit(2).multilineTextAlignment(.center).frame(width: 72)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { openOwn(app.id) } label: { Label(Strings.Apps.openOwn, systemImage: "arrow.up.forward.app") }
                        }
                        .accessibilityLabel("\(action) «\(app.name)»")
                        .accessibilityAction(named: Strings.Apps.openOwn) { openOwn(app.id) }
                    }
                }.padding(.vertical, 6)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } header: { Text(Strings.Reactions.recent) }
    }

    private func openOwn(_ id: String) {
        guard let presenter = AppsRuntime.topController() else { return }
        AppsRuntime.shared.open(appID: id, dark: scheme == .dark, from: presenter)
    }

    /// In one's own context, over this sheet: the chat gets it only with «Отправить».
    private func open(_ app: CatalogApp) {
        guard let presenter = AppsRuntime.topController() else { return }
        AppsRuntime.shared.open(appID: app.id, dark: scheme == .dark, from: presenter, known: app)
    }

    private func row(name: String, id: String, icon: String? = nil, official: Bool = false) -> some View {
        Button {
            choose(AppRef(id: id, name: name))
        } label: {
            HStack(spacing: 12) {
                AppIconView(name: name, size: 36, icon: icon)
                // Up to two lines: Pairx's check does not go behind an ellipsis at large text sizes.
                Text(name).foregroundStyle(Color.primary).lineLimit(2)
                if official { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue).accessibilityLabel(Strings.Apps.officialLabel) }
                Spacer()
                Image(systemName: actionSymbol).foregroundStyle(Color.friendsAccent)
            }
        }
        .accessibilityLabel("\(action) «\(name)»")
    }
}

/// Quick mode: one HTML file becomes an app. Preview runs it locally and saves nothing; «Отправить» publishes it and
/// puts its card in the chat, unless the automatic check sends it to a person first.
///
/// With `update` it is «Новая версия» of one's own quick app («Профиль → Приложения»): the same code and name,
/// and «Выпустить» makes the next version of that app — its data in the chats stays, and the service refuses a version
/// that breaks the rules of its stores.
struct AppComposerView: View {
    /// The app a new version is for.
    struct Update { let app: String; let name: String }

    let backend: any AppsBackend
    var update: Update?
    /// Released, or (after the person has read why) held for review when it is a new version.
    let sent: (QuickResult) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var html: String?
    @State private var source = ""
    @State private var title = ""
    @State private var importing = false
    @State private var busy = false
    @State private var problem: String?
    @State private var review: QuickResult?
    /// The running version of the app being updated, once loaded.
    @State private var current: AppInfo?

    static let maxBytes = 512 * 1024

    var body: some View {
        List {
            if let update {
                Section {
                    HStack(spacing: 12) {
                        AppIconView(name: current?.name ?? update.name, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(current?.name ?? update.name).lineLimit(1)
                            Text(current.map { Strings.Apps.currentVersion($0.version.number) } ?? Strings.Space.loading).font(.caption).foregroundStyle(Color.friendsMuted)
                        }
                    }
                }
            }
            Section {
                if let html {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.text").font(.title2).foregroundStyle(Color.friendsAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source).lineLimit(1)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(html.utf8.count), countStyle: .file)).font(.caption).foregroundStyle(Color.friendsMuted)
                        }
                        Spacer()
                        Button(Strings.Study.remove, role: .destructive) { self.html = nil; if update == nil { title = "" } }.buttonStyle(.borderless)
                    }
                    Text(html.prefix(400)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.friendsMuted).lineLimit(6)
                } else {
                    // The system's own paste button: reading the pasteboard after it asks no permission.
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in paste(strings.first) }
                    }
                    .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).pairxTint()
                    Button { importing = true } label: { Label(Strings.Apps.chooseHtml, systemImage: "folder") }
                }
            } header: { Text(Strings.Apps.code) } footer: {
                Text(Strings.Apps.codeRule)
            }
            Section {
                TextField(Strings.Space.nameSection, text: $title)
                    .onChange(of: title) { value in if value.count > 64 { title = String(value.prefix(64)) } }
            } footer: {
                if update != nil {
                    Text(Strings.Apps.updateStorageNote)
                } else {
                    Text(Strings.Apps.userCodeNote)
                }
            }
            Section {
                Button { preview() } label: { Label(Strings.Apps.preview, systemImage: "eye") }.disabled(html == nil)
                NavigationLink { AppHowToView() } label: { Label(Strings.Apps.writeWithAi, systemImage: "sparkles") }
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
        }
        .navigationTitle(update == nil ? Strings.Apps.newApp : Strings.Apps.newVersion).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else { CommitButton(update == nil ? Strings.Chat.send : Strings.Apps.release) { publish() }.disabled(html == nil) }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.html, .plainText]) { result in
            switch result {
            case .success(let url): load(url)
            case .failure: problem = Strings.Apps.fileFailed
            }
        }
        .alert(update == nil ? Strings.Apps.codeInReview : Strings.Apps.versionInReview, isPresented: Binding(get: { review != nil }, set: { if !$0 { reviewed() } })) {
            Button(Strings.Common.ok) { reviewed() }
        } message: {
            Text(reviewText)
        }
        .interactiveDismissDisabled(html != nil)
        .task { await loadCurrent() }
    }

    private var reviewText: String {
        let reasons = (review?.findings ?? []).filter(\.review).prefix(3).map { "• \($0.detail)" }.joined(separator: "\n")
        let after = update == nil
            ? Strings.Apps.afterReview
            : Strings.Apps.reviewRunning(current.map { Strings.Apps.versionLower($0.version.number) } ?? Strings.Apps.previousVersion)
        // In the catalog every version is looked at, signs or not.
        if review?.review == "catalog" {
            return Strings.Apps.catalogReview(reasons.isEmpty ? "" : reasons + "\n", after)
        }
        return Strings.Apps.autoReview(reasons, after)
    }

    /// A new version under review is done here: the profile shows where it stands.
    private func reviewed() {
        guard let result = review else { return }
        review = nil
        if update != nil { sent(result) }
    }

    /// The running version: its name is kept unless the author changes it. Every app is for everyone: no «18+».
    private func loadCurrent() async {
        guard let update, current == nil, let info = try? await backend.app(update.app).info else { return }
        current = info
        if title.isEmpty { title = info.name }
    }

    private func paste(_ text: String?) {
        problem = nil
        guard let text, !text.isEmpty else { problem = Strings.Apps.clipboardEmpty; return }
        accept(text, source: Strings.Apps.pastedCode)
    }

    private func load(_ url: URL) {
        problem = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maxBytes else { problem = Strings.Apps.fileTooBig; return }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { problem = Strings.Apps.notUtf8; return }
        accept(text, source: url.lastPathComponent)
    }

    private func accept(_ text: String, source: String) {
        guard text.utf8.count <= Self.maxBytes else { problem = Strings.Apps.codeTooBig; return }
        guard text.range(of: "<", options: .literal) != nil else { problem = Strings.Apps.notHtml; return }
        html = text
        self.source = source
        if title.isEmpty { title = Self.title(in: text) ?? "" }
    }

    /// The page's `<title>`, as the service names the app without one given.
    static func title(in html: String) -> String? {
        guard let open = html.range(of: "<title>", options: .caseInsensitive),
              let close = html.range(of: "</title>", options: .caseInsensitive, range: open.upperBound..<html.endIndex) else { return nil }
        let value = html[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : String(value.prefix(64))
    }

    /// Without a name a new version keeps the app's own.
    private var name: String {
        let given = title.trimmingCharacters(in: .whitespaces)
        return given.isEmpty ? update?.name ?? Strings.Moderation.app : given
    }

    private func preview() {
        guard let html, let presenter = AppsRuntime.topController() else { return }
        AppsRuntime.shared.preview(html: html, title: name, dark: scheme == .dark, from: presenter)
    }

    private func publish() {
        guard let html, !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                let result: QuickResult
                if let update {
                    result = try await backend.quickVersion(app: update.app, html: html, title: name, ageRating: nil)
                } else {
                    result = try await backend.quick(html: html, title: name, ageRating: nil)
                }
                if result.released { sent(result) } else { review = result }
            } catch {
                problem = describe(error)
            }
        }
    }

    /// The service names everything wrong at once, one problem a line; a version that breaks the rules of the stores
    /// is listed as such.
    private func describe(_ error: Error) -> String {
        guard let error = error as? AppsError else { return update == nil ? Strings.Apps.sendFailed : Strings.Apps.releaseFailed }
        let problems = error.problems
        guard error.code == "unsupported", update != nil || problems.count > 1 else { return error.message }
        return ([update == nil ? Strings.Apps.codeRefused : Strings.Apps.versionRefused] + problems.map { "• \($0)" }).joined(separator: "\n")
    }
}
