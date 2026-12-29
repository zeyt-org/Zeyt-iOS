import SwiftUI

/// «Профиль → Приложения»: one's own apps, signing the CLI in («Для разработчиков»), the
/// ones opened with what they were allowed. Revoking takes the app's permissions back; it asks
/// again on the next opening. Holding one's own app offers «Новая версия» (made from code: the quick-mode composer for
/// its next version) and «В каталог…» or «Убрать из каталога». Operators also get «Проверка». Drawn with the profile's
/// own groups, inside its scroll view.
struct AppsListView: View {
    @ObservedObject private var runtime = AppsRuntime.shared
    @Environment(\.colorScheme) private var scheme
    @State private var owned: [OwnedApp] = []
    /// The newest version of each app with nothing released yet: what the row says and what it opens.
    @State private var unreleased: [String: OwnVersion] = [:]
    @State private var opened: [OpenedApp] = []
    @State private var isOperator = false
    @State private var waiting: (count: Int, overdue: Int)?
    /// One's GitHub; nil hides its row (the server has none set up, or did not answer).
    @State private var github: GitHubAccount?
    @State private var loaded = false
    @State private var problem: String?
    @State private var notice: String?
    @State private var revoking: OpenedApp?
    @State private var updating: OwnedApp?
    @State private var submitting: OwnedApp?
    @State private var leaving: OwnedApp?
    /// «Все приложения»: the apps' screen, where an app opens for oneself.
    @State private var browsing = false
    /// The one chosen there, opened once the sheet is gone.
    @State private var chosen: String?

    private var muted: Color { Color(uiColor: .pairxMuted) }

    /// Apps from the quick mode take new versions here; a developer's go through the CLI.
    private func updatable(_ app: OwnedApp) -> Bool { app.origin == "quick" && !app.blocked }
    /// In the catalog or on the way there.
    private func inCatalog(_ app: OwnedApp) -> Bool { app.catalog?.listed == true || app.catalog?.state == "pending" }

    private var ownFooter: String {
        if owned.isEmpty { return loaded ? Strings.Apps.mineEmpty : "" }
        return owned.contains { !$0.blocked } ? Strings.Apps.mineHint : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // The apps jump out of the stack of the apps mark on each opening (PairxAnimation.appsHero).
            PairxAnimationImage(animation: .appsHero).aspectRatio(2, contentMode: .fit).frame(maxWidth: .infinity)
                .padding(.vertical, -8).accessibilityHidden(true)
            // At the top while the lists come, not under the empty groups.
            if !loaded { ProgressView().frame(maxWidth: .infinity) }
            if let problem { Text(problem).dashboardNote() }
            if let notice { Text(notice).dashboardNote() }
            if isOperator, let backend = runtime.backend {
                ProfileGroup(footer: Strings.Apps.moderationNote) {
                    NavigationLink { ModerationQueueView(backend: backend) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "checkmark.shield.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 30, height: 30).background(Color.orange, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(Strings.Moderation.title).foregroundStyle(Color(uiColor: .pairxText))
                            Spacer(minLength: 8)
                            if let waiting, waiting.count > 0 {
                                Text("\(waiting.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(waiting.overdue > 0 ? Color.red : Color.friendsAccent, in: Capsule())
                            }
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(muted.opacity(0.6))
                        }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if let backend = runtime.backend {
                NavigationLink { GamesView(backend: backend, play: { open($0.id) }, open: { open($0.id) }) } label: { GamesBanner() }
                    .buttonStyle(.plain)
                ProfileGroup {
                    ProfileRow(icon: "pairx.apps", tint: Color(uiColor: .pairxAccent), title: Strings.Apps.all, plain: true) { browsing = true }
                }
                .sheet(isPresented: $browsing, onDismiss: {
                    // Once the sheet is gone: a presentation over it would be dropped with it.
                    guard let id = chosen else { return }
                    chosen = nil
                    open(id)
                }) {
                    AppPickerSheet(backend: backend, opening: true) { app in chosen = app.id }
                }
            }
            // Pairx, the built-in app for a university (AppPairx.swift): here whatever the apps service answers.
            PairxAppsRow()
            ProfileGroup(Strings.Apps.mine, footer: ownFooter) {
                ForEach(owned) { app in
                    if app.blocked {
                        AppListRow(name: app.name, detail: state(app)) { open(app) }
                    } else {
                        AppListRow(name: app.name, detail: state(app)) { open(app) }
                            .contextMenu {
                                Button { open(app) } label: { Label(Strings.Common.open, systemImage: "arrow.up.forward.app") }
                                if updatable(app) {
                                    Button { updating = app } label: { Label(Strings.Apps.newVersion, systemImage: "arrow.up.circle") }
                                }
                                if inCatalog(app) {
                                    Button(role: .destructive) { leaving = app } label: { Label(app.catalog?.listed == true ? Strings.Moderation.unlist : Strings.Apps.withdraw, systemImage: "rectangle.stack.badge.minus") }
                                } else if app.released != nil {
                                    Button { submitting = app } label: { Label(Strings.Apps.toCatalog, systemImage: "rectangle.stack.badge.plus") }
                                }
                            }
                            .accessibilityAction(named: Strings.Apps.newVersion) { if updatable(app) { updating = app } }
                    }
                    ProfileDivider()
                }
                if let backend = runtime.backend, let github, github.available {
                    NavigationLink { GitHubAppsView(backend: backend) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "arrow.triangle.branch").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 30, height: 30).background(Color.indigo, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(github.connection == nil ? Strings.Apps.githubConnect : Strings.Apps.githubTitle).foregroundStyle(Color(uiColor: .pairxText))
                            Spacer(minLength: 8)
                            if let login = github.connection?.login { Text("@" + login).font(.subheadline).lineLimit(1).foregroundStyle(muted) }
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(muted.opacity(0.6))
                        }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    ProfileDivider()
                }
                NavigationLink { AppHowToView() } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "questionmark.circle.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30).background(Color.mint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text(Strings.Apps.howTo).foregroundStyle(Color(uiColor: .pairxText))
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(muted.opacity(0.6))
                    }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if let cli = runtime.cli { CliDeveloperGroup(logins: cli) }
            if !opened.isEmpty {
                ProfileGroup(Strings.Apps.opened, footer: Strings.Apps.openedHint) {
                    ForEach(Array(opened.enumerated()), id: \.element.id) { index, app in
                        if index > 0 { ProfileDivider() }
                        AppListRow(name: app.name, detail: app.permissions.isEmpty ? Strings.Apps.noPermissions : app.permissions.map(AppPermissionText.short).joined(separator: ", ")) {
                            // One's own draft gets here too, once its preview was allowed something.
                            if let mine = owned.first(where: { $0.id == app.id }) { open(mine) } else { open(app.id) }
                        }
                            .contextMenu {
                                Button(role: .destructive) { revoking = app } label: { Label(Strings.Apps.revoke, systemImage: "hand.raised") }
                            }
                    }
                }
            }
        }
        .onAppear { recall() }
        .task { await load() }
        .confirmationDialog(Strings.Apps.revokeQuestion(revoking?.name ?? ""), isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
            Button(Strings.Apps.revokeShort, role: .destructive) { if let app = revoking { revoke(app) } }
        }
        .confirmationDialog(leaving?.catalog?.listed == true ? Strings.Apps.unlistQuestion(leaving?.name ?? "") : Strings.Apps.withdrawQuestion(leaving?.name ?? ""),
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), titleVisibility: .visible) {
            Button(leaving?.catalog?.listed == true ? Strings.Study.remove : Strings.Apps.revokeShort, role: .destructive) { if let app = leaving { leave(app) } }
        } message: { Text(Strings.Apps.unlistNote) }
        .sheet(item: $submitting) { app in
            if let backend = runtime.backend {
                NavigationStack {
                    AppCatalogSubmitView(backend: backend, app: app) { text in
                        notice = text
                        Task { await load() }
                    }
                }
            }
        }
        .sheet(item: $updating) { app in
            if let backend = runtime.backend {
                NavigationStack {
                    AppComposerView(backend: backend, update: .init(app: app.id, name: app.name)) { result in
                        updating = nil
                        updated(result)
                    }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { updating = nil } } }
                }
                .pairxTint()
            }
        }
    }

    /// The list shows the new number (or the version still running) at once; the note says what happened.
    private func updated(_ result: QuickResult) {
        let number = result.app.version.number
        notice = result.released ? Strings.Apps.released(result.app.name, number) : Strings.Apps.versionReviewing(result.app.name, number)
        Task { await load() }
    }

    private func state(_ app: OwnedApp) -> String {
        if app.blocked { return Strings.Moderation.blocked }
        let running = app.released.map { Strings.Moderation.version($0) } ?? unreleasedState(app)
        guard let catalog = app.catalog else { return running }
        let version = catalog.version.map { Strings.Apps.versionLower($0) } ?? Strings.Apps.versionWord
        switch catalog.state {
        case "pending": return catalog.listed ? Strings.Apps.listedPending(version) : Strings.Apps.requestPending(running)
        case "listed": return Strings.Apps.listed(running)
        case "rejected": return (catalog.listed ? Strings.Apps.listedRejected(version) : Strings.Apps.requestRejected(running)) + (catalog.note.map { ": \($0)" } ?? "")
        case "removed": return Strings.Apps.unlisted(running) + (catalog.note.map { ": \($0)" } ?? "")
        default: return running
        }
    }

    /// The page as it last was, until the lists come again (ScreenMemory).
    private struct Known { let owned: [OwnedApp], unreleased: [String: OwnVersion], opened: [OpenedApp], isOperator: Bool, github: GitHubAccount? }
    private var memory: ScreenMemory? { ChatRuntime.shared.session?.store.memory }
    private func recall() {
        guard !loaded, let known = memory?.recall("apps", as: Known.self) else { return }
        owned = known.owned; unreleased = known.unreleased; opened = known.opened; isOperator = known.isOperator; github = known.github; loaded = true
    }

    /// What an app with nothing released says of its newest version: only one an operator has to look at is in review.
    private func unreleasedState(_ app: OwnedApp) -> String {
        switch unreleased[app.id]?.state {
        case "checked": return Strings.Chat.previewDraft
        case "review": return Strings.Apps.inReview
        case "rejected": return Self.capitalized(Strings.Moderation.stateRejected)
        case "blocked": return Self.capitalized(Strings.Moderation.stateBlocked)
        default: return Strings.Apps.githubNotPublished
        }
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// One request for each app with nothing released; an app whose request failed is left out.
    private func newest(of apps: [OwnedApp], from backend: any AppsBackend) async -> [String: OwnVersion] {
        await withTaskGroup(of: (String, OwnVersion?).self) { group in
            for app in apps where app.released == nil && !app.blocked {
                group.addTask { (app.id, (try? await backend.newestVersion(app: app.id)) ?? nil) }
            }
            var found: [String: OwnVersion] = [:]
            for await (id, version) in group { found[id] = version }
            return found
        }
    }

    private func load() async {
        guard let backend = runtime.backend else { problem = Strings.Apps.unavailable; loaded = true; return }
        // None of the three needs another's answer.
        async let account = try? backend.github()
        do {
            async let mine = backend.ownedApps()
            async let me = backend.me()
            let list = try await mine
            unreleased = await newest(of: list, from: backend)
            owned = list
            let info = try await me
            opened = info.opened
            isOperator = info.isOperator
            problem = nil
            loaded = true
            if let fresh = await account { github = fresh }
            memory?.keep(Known(owned: owned, unreleased: unreleased, opened: opened, isOperator: isOperator, github: github), "apps")
            if info.isOperator, let queue = try? await backend.moderationQueue() {
                waiting = (queue.reviews.count + queue.reports.count, queue.overdue)
            }
        } catch {
            problem = (error as? AppsError)?.message ?? Strings.Apps.loadFailed
            loaded = true
            if let fresh = await account { github = fresh }
        }
    }

    /// One's own app: before its first release only its author can see it, as a preview of the newest version.
    private func open(_ app: OwnedApp) {
        guard app.released == nil, let draft = unreleased[app.id] else { return open(app.id) }
        guard let presenter = AppsRuntime.topController() else { return }
        runtime.openPreview(appID: app.id, version: draft.number, dark: scheme == .dark, from: presenter)
    }

    private func open(_ id: String) {
        guard let presenter = AppsRuntime.topController() else { return }
        runtime.open(appID: id, dark: scheme == .dark, from: presenter)
    }

    private func leave(_ app: OwnedApp) {
        guard let backend = runtime.backend else { return }
        Task {
            do {
                try await backend.leaveCatalog(app: app.id)
                notice = Strings.Apps.noLongerListed(app.name)
                await load()
            } catch { problem = (error as? AppsError)?.message ?? Strings.Apps.unlistFailed }
        }
    }

    private func revoke(_ app: OpenedApp) {
        guard let backend = runtime.backend else { return }
        Task {
            do {
                try await backend.revoke(app: app.id)
                opened.removeAll { $0.id == app.id }
                // Withdrawing the consent takes the app out of the chats too (the service does it).
                runtime.refreshChatApps()
            } catch { problem = (error as? AppsError)?.message ?? Strings.Apps.revokeFailed }
        }
    }
}

/// An app in the profile's group: its square, name and one line about it.
private struct AppListRow: View {
    let name: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                AppIconView(name: name, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1).foregroundStyle(Color(uiColor: .pairxText))
                    Text(detail).font(.caption).lineLimit(2).foregroundStyle(Color(uiColor: .pairxMuted))
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxMuted).opacity(0.6))
            }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

extension AppPermissionText {
    static func short(_ permission: String) -> String {
        switch permission {
        case "storage": return Strings.Apps.permStorage
        case "profile.basic": return Strings.Apps.permName
        case "chat.members": return Strings.Apps.permMembers
        case "network": return Strings.Apps.permNetwork
        default: return permission
        }
    }
}
