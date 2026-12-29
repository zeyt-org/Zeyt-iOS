import AuthenticationServices
import SwiftUI
import UIKit

/// One's GitHub and the repositories apps are published from: one
/// model for the list and a repository's page.
@MainActor final class GitHubAppsModel: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    let backend: any AppsBackend
    @Published private(set) var account: GitHubAccount?
    @Published private(set) var sources: [AppSource] = []
    @Published private(set) var connecting = false
    @Published var problem: String?
    private var window: ASWebAuthenticationSession?

    init(backend: any AppsBackend) { self.backend = backend }

    var isConnected: Bool { account?.connection != nil }
    func source(_ id: String) -> AppSource? { sources.first { $0.id == id } }
    /// Those not taken for an app yet.
    var free: [GitHubAccount.Repository] {
        let taken = Set(sources.map(\.repository_id))
        return (account?.repositories ?? []).filter { !taken.contains($0.id) }
    }

    /// A failed refresh keeps what is shown.
    func load() async {
        do {
            async let github = backend.github()
            async let list = backend.sources()
            let (fresh, own) = (try await github, try await list)
            account = fresh; sources = own; problem = nil
        } catch is CancellationError {
        } catch { if account == nil { problem = Self.words(error, Strings.Apps.githubLoadFailed) } }
    }

    func update(_ source: AppSource) {
        if let at = sources.firstIndex(where: { $0.id == source.id }) { sources[at] = source } else { sources.insert(source, at: 0) }
    }

    /// The pass through GitHub in the system's sign-in window; closing the window is no error. The first one goes on to the
    /// choice of repositories only when none was given.
    func connect(choose: Bool = false) {
        guard !connecting else { return }
        connecting = true
        problem = nil
        Task {
            defer { connecting = false; window = nil }
            do {
                let page = try await backend.connectGitHub(choose: choose)
                let back = GitHubPass.opens(page) ? try await open(page) : page
                guard let reply = GitHubPass.reply(back) else { problem = Strings.Apps.githubFailed; return }
                account = try await backend.completeGitHub(code: reply.code, state: reply.state)
                if let own = try? await backend.sources() { sources = own }
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            } catch let error as AppsError where error.code == "github_expired" {
                // The pass is too old, or GitHub was disconnected meanwhile: what is shown may be gone too.
                await load()
                problem = Strings.Apps.githubFailed
            } catch { problem = Self.words(error, Strings.Apps.githubFailed) }
        }
    }

    private func open(_ page: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: page, callbackURLScheme: GitHubPass.scheme) { url, error in
                if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? AppsError.offline) }
            }
            session.presentationContextProvider = self
            window = session
            // When it cannot start, the session calls nothing back.
            if !session.start() { continuation.resume(throwing: AppsError(code: "internal", message: Strings.Apps.githubFailed, status: 0)) }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { AppsRuntime.topController()?.view.window ?? ASPresentationAnchor() }
    }

    func disconnect() async {
        do { try await backend.disconnectGitHub(); await load() }
        catch { problem = Self.words(error, Strings.Apps.githubDisconnectFailed) }
    }

    /// True when it is gone from the list.
    func remove(_ id: String) async -> String? {
        do { try await backend.removeSource(id); sources.removeAll { $0.id == id }; return nil }
        catch { return Self.words(error, Strings.Apps.sourceRemoveFailed) }
    }

    /// The service names everything wrong with a package at once, one problem a line.
    static func words(_ error: Error, _ fallback: String) -> String {
        guard let error = error as? AppsError, !error.message.isEmpty else { return fallback }
        return error.problems.count > 1 ? error.problems.map { "• \($0)" }.joined(separator: "\n") : error.message
    }
}

/// «Профиль → Приложения → GitHub»: signing in, the repositories apps come from, and the others to take.
struct GitHubAppsView: View {
    @StateObject private var model: GitHubAppsModel
    @State private var adding: GitHubAccount.Repository?
    @State private var disconnecting = false
    @State private var query = ""
    /// The page of the repository just taken.
    @State private var added: String?

    init(backend: any AppsBackend) { _model = StateObject(wrappedValue: GitHubAppsModel(backend: backend)) }

    private var free: [GitHubAccount.Repository] { query.isEmpty ? model.free : model.free.filter { $0.name.localizedCaseInsensitiveContains(query) } }

    var body: some View {
        Group {
            if model.account == nil {
                if let problem = model.problem {
                    VStack(spacing: 14) {
                        Text(problem).multilineTextAlignment(.center).foregroundStyle(Color.friendsMuted)
                        Button(Strings.Common.retry) { Task { await model.load() } }.glassButton()
                    }.padding(24)
                } else { ProgressView() }
            } else if model.isConnected || !model.sources.isEmpty { list } else { intro }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(Strings.Apps.githubTitle).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.isConnected {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if let connection = model.account?.connection { Section("@" + connection.login) { disconnectButton } } else { disconnectButton }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel(Strings.Chat.moreActions)
                    .confirmationDialog(Strings.Apps.githubDisconnectQuestion, isPresented: $disconnecting, titleVisibility: .visible) {
                        Button(Strings.Study.disconnect, role: .destructive) { Task { await model.disconnect() } }
                    } message: { Text(Strings.Apps.githubDisconnectNote) }
                }
            }
        }
        .task { await model.load() }
        .navigationDestination(isPresented: Binding(get: { added != nil }, set: { if !$0 { added = nil } })) {
            if let added { AppSourceView(model: model, id: added) }
        }
        .sheet(item: $adding) { repository in
            NavigationStack { AppSourceAddView(model: model, repository: repository) { added = $0 } }.pairxTint()
        }
        .pairxTint()
    }

    private var disconnectButton: some View {
        Button(role: .destructive) { disconnecting = true } label: { Label(Strings.Apps.githubDisconnect, systemImage: "xmark.circle") }
    }

    private var intro: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 44, weight: .medium)).foregroundStyle(Color.friendsAccent)
                    .padding(.top, 56).accessibilityHidden(true)
                Text(Strings.Apps.githubIntro).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                Text(Strings.Apps.githubRights).font(.subheadline).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                if let problem = model.problem { Text(problem).font(.subheadline).foregroundStyle(.red).multilineTextAlignment(.center) }
            }.padding(.horizontal, 28)
        }
        .safeAreaInset(edge: .bottom) {
            Button { model.connect() } label: {
                Group { if model.connecting { ProgressView() } else { Text(Strings.Apps.githubConnect) } }.frame(maxWidth: .infinity)
            }
            .appButton(prominent: true).disabled(model.connecting).padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    private var list: some View {
        List {
            if let problem = model.problem { Section { Text(problem).foregroundStyle(.red) } }
            if !model.sources.isEmpty && query.isEmpty {
                Section(Strings.Apps.githubPublished) {
                    ForEach(model.sources) { source in
                        NavigationLink { AppSourceView(model: model, id: source.id) } label: {
                            RepositoryLabel(name: source.repository, isPrivate: source.private, detail: AppSourceText.line(source))
                        }
                    }
                }
            }
            if model.isConnected {
                if !free.isEmpty {
                    Section(Strings.Apps.githubRepositories) {
                        ForEach(free) { repository in
                            Button { adding = repository } label: {
                                HStack {
                                    RepositoryLabel(name: repository.name, isPrivate: repository.private, detail: repository.pushed_at.map(AppSourceText.date))
                                    Spacer(minLength: 8)
                                    Image(systemName: "plus").foregroundStyle(Color.friendsAccent).accessibilityHidden(true)
                                }
                            }
                            .accessibilityLabel("\(Strings.Apps.sourceAdd) \(repository.name)")
                        }
                    }
                } else if model.sources.isEmpty && query.isEmpty {
                    Section { Text(Strings.Apps.githubNone).foregroundStyle(Color.friendsMuted) }
                }
                Section {
                    Button { model.connect(choose: true) } label: { busyLabel(Strings.Apps.githubChoose, "checklist") }.disabled(model.connecting)
                } footer: { Text(Strings.Apps.githubChooseNote) }
            } else {
                Section { Button { model.connect() } label: { busyLabel(Strings.Apps.githubConnect, "link") }.disabled(model.connecting) } footer: { Text(Strings.Apps.githubRights) }
            }
        }
        .searchableWhen((model.account?.repositories.count ?? 0) > 10, text: $query, prompt: Strings.Apps.githubSearch)
        .refreshable { await model.load() }
    }

    private func busyLabel(_ title: String, _ symbol: String) -> some View {
        HStack { Label(title, systemImage: symbol); if model.connecting { Spacer(); ProgressView() } }
    }
}

private extension View {
    /// A short list needs no search.
    @ViewBuilder func searchableWhen(_ on: Bool, text: Binding<String>, prompt: String) -> some View {
        if on { searchable(text: text, prompt: prompt) } else { self }
    }
}

private struct RepositoryLabel: View {
    let name: String
    let isPrivate: Bool
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(name).foregroundStyle(Color(uiColor: .pairxText))
                if isPrivate { Image(systemName: "lock.fill").font(.caption).foregroundStyle(Color.friendsMuted).accessibilityLabel(Strings.Apps.githubPrivate) }
            }
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.friendsMuted) }
        }
    }
}

enum AppSourceText {
    static func date(_ at: Double) -> String { Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .omitted) }

    static func state(_ latest: AppSource.Latest) -> String {
        if latest.released { return Strings.Apps.sourceStateReleased }
        switch latest.state {
        case "rejected": return Strings.Moderation.stateRejected
        case "blocked": return Strings.Moderation.stateBlocked
        case "review": return Strings.Moderation.stateReview
        default: return latest.review == nil ? Strings.Apps.sourceStateDraft : Strings.Moderation.stateReview
        }
    }

    static func line(_ source: AppSource) -> String {
        source.latest.map { "\(Strings.Moderation.version($0.version)) · \(state($0))" } ?? Strings.Apps.githubNotPublished
    }

    /// Under the version: why it was refused or what happens after the review.
    static func note(_ latest: AppSource.Latest) -> String? {
        if let note = latest.note { return note }
        if latest.releasable { return Strings.Apps.sourceDraftNote }
        guard !latest.released, latest.state == "review" || latest.review != nil && latest.state == "checked" else { return nil }
        return latest.auto_release ? Strings.Apps.sourceAutoRelease : Strings.Apps.sourceManualRelease
    }
}

/// Taking a repository for an app: where its finished files are, and the rules for developers.
struct AppSourceAddView: View {
    @ObservedObject var model: GitHubAppsModel
    let repository: GitHubAccount.Repository
    let added: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var branch = ""
    @State private var folder = ""
    @State private var accepted = false
    @State private var busy = false
    @State private var problem: String?

    private func clean(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    var body: some View {
        Form {
            Section { RepositoryLabel(name: repository.name, isPrivate: repository.private, detail: nil) } footer: {
                if repository.private { Text(Strings.Apps.sourcePrivateNote) }
            }
            Section {
                field(Strings.Apps.sourceBranch, repository.branch, $branch)
                field(Strings.Apps.sourceFolder, Strings.Apps.sourceFolderAuto, $folder)
            } header: { Text(Strings.Apps.sourceAdvanced) } footer: { Text(Strings.Apps.sourceAdvancedNote) }
            Section { Toggle(isOn: $accepted) { Text(.init(Strings.Apps.acceptRules)).tint(Color.friendsAccent) } }
            if let problem { Section { Text(problem).foregroundStyle(.red) } }
        }
        .navigationTitle(Strings.Apps.sourceNewTitle).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else { CommitButton(Strings.Apps.sourceAdd) { add() }.disabled(!accepted) }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func field(_ title: String, _ placeholder: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(placeholder, text: text).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }

    private func add() {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                let source = try await model.backend.addSource(repository: repository.id, branch: clean(branch), folder: clean(folder), terms: CatalogSubmission.termsVersion)
                model.update(source)
                dismiss()
                added(source.id)
            } catch { problem = GitHubAppsModel.words(error, Strings.Apps.sourceAddFailed) }
        }
    }
}

/// A repository's page: its app's version and where it stands, publishing, preview and update, the author's servers.
struct AppSourceView: View {
    @ObservedObject var model: GitHubAppsModel
    let id: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    private enum Work { case publish, preview, release }
    @State private var busy: Work?
    @State private var problem: String?
    @State private var notice: String?
    @State private var servers: AuthorServers?
    @State private var removing = false
    /// What a private repository's first release waits to do: its files become everyone's.
    @State private var confirming: Work?

    var body: some View {
        List {
            if let source = model.source(id) { content(source) }
        }
        .navigationTitle(model.source(id)?.repository.split(separator: "/").last.map(String.init) ?? Strings.Apps.githubTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load(); await loadServers() }
        .refreshable { await model.load(); await loadServers() }
        .pairxTint()
    }

    @ViewBuilder private func content(_ source: AppSource) -> some View {
        Section {
            if let url = URL(string: source.url), GitHubPass.opens(url) {
                Link(destination: url) {
                    HStack {
                        RepositoryLabel(name: source.repository, isPrivate: source.private, detail: nil)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Color.friendsMuted).accessibilityHidden(true)
                    }
                }
            }
            if let branch = source.branch { LabeledContent(Strings.Apps.sourceBranch, value: branch) }
            if let folder = source.folder, !folder.isEmpty { LabeledContent(Strings.Apps.sourceFolder, value: folder) }
        } footer: { if source.private { Text(Strings.Apps.sourcePrivateNote) } }

        if let latest = source.latest {
            Section {
                LabeledContent(Strings.Moderation.versionLabel, value: "\(latest.version)")
                LabeledContent(Strings.Apps.sourceState, value: AppSourceText.state(latest))
                if let at = source.published_at { LabeledContent(Strings.Apps.sourceUpdated, value: AppSourceText.date(at)) }
                if let commit = source.shortCommit { LabeledContent(Strings.Apps.sourceCommit) { Text(commit).monospaced() } }
                if latest.released, let app = source.app {
                    Button { open(app) } label: { Label(Strings.Common.open, systemImage: "arrow.up.forward.app") }
                }
            } footer: {
                // An operator can approve the version only when its servers are confirmed.
                if latest.state == "review", servers?.allConfirmed == false { Text(Strings.Apps.sourceServerFirst) }
                else if let note = AppSourceText.note(latest) { Text(note) }
            }
        }

        if let servers, !servers.servers.isEmpty, let app = source.app {
            Section {
                NavigationLink { AuthorServersView(backend: model.backend, app: app, servers: servers) { self.servers = $0 } } label: {
                    LabeledContent(Strings.Apps.serversTitle, value: AuthorServersText.summary(servers))
                }
            }
        }

        if let findings = source.latest?.findings, !findings.isEmpty {
            Section(Strings.Apps.sourceFindings) {
                ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in AppFindingRow(finding: finding) }
            }
        }

        if source.connected {
            Section {
                if let latest = source.latest, latest.releasable {
                    action(Strings.Apps.sourceReleaseDraft(latest.version), "checkmark.circle", .release, asks: asks(source)) { release(source, latest.version) }
                }
                action(source.latest == nil ? Strings.Apps.sourcePublish : Strings.Apps.sourceUpdate, source.latest == nil ? "arrow.up.circle" : "arrow.triangle.2.circlepath", .publish, asks: asks(source)) { publish(.publish) }
                action(Strings.Apps.preview, "eye", .preview) { publish(.preview) }
            } footer: { Text(Strings.Apps.sourcePublishNote) }
        } else {
            Section {
                Button { model.connect() } label: { HStack { Label(Strings.Apps.githubConnect, systemImage: "link"); if model.connecting { Spacer(); ProgressView() } } }
                    .disabled(model.connecting)
            } footer: { Text(model.problem ?? Strings.Apps.sourceNoAccess) }
        }
        if let problem { Section { Text(problem).foregroundStyle(.red) } }
        if let notice { Section { Text(notice).foregroundStyle(Color.friendsMuted) } }

        if let skipped = source.latest?.skipped, !skipped.isEmpty {
            Section {
                DisclosureGroup(Strings.Apps.sourceSkipped) {
                    ForEach(skipped, id: \.self) { Text($0).font(.footnote.monospaced()).foregroundStyle(Color.friendsMuted) }
                }
            } footer: { Text(Strings.Apps.sourceSkippedNote) }
        }

        Section {
            Button(Strings.Apps.sourceRemove, role: .destructive) { removing = true }.disabled(busy != nil)
                .confirmationDialog(Strings.Apps.sourceRemoveQuestion(source.repository), isPresented: $removing, titleVisibility: .visible) {
                    Button(Strings.Study.disconnect, role: .destructive) { remove() }
                } message: { Text(Strings.Apps.sourceRemoveNote) }
        }
    }

    private func action(_ title: String, _ symbol: String, _ work: Work, asks: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button { if asks { confirming = work } else { run() } } label: { HStack { Label(title, systemImage: symbol); if busy == work { Spacer(); ProgressView() } } }
            .disabled(busy != nil)
            .confirmationDialog(Strings.Apps.sourcePrivateQuestion, isPresented: Binding(get: { confirming == work }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
                Button(Strings.Apps.sourcePublish, action: run)
            } message: { Text(Strings.Apps.sourcePrivateNote) }
    }

    /// Asked while no version of a private repository is out as its latest: once one is, the author knows.
    private func asks(_ source: AppSource) -> Bool { source.private && source.latest?.released != true }

    private func open(_ app: String) {
        guard let presenter = AppsRuntime.topController() else { return }
        AppsRuntime.shared.open(appID: app, dark: scheme == .dark, from: presenter)
    }

    /// Preview takes the last commit as a draft, so what the author sees is what would go out; nothing changes for people.
    private func publish(_ work: Work) {
        run(work) {
            let result = try await model.backend.publishSource(id, release: work == .publish)
            model.update(result.source)
            servers = result.servers
            if work == .preview {
                if let presenter = AppsRuntime.topController() {
                    AppsRuntime.shared.openPreview(appID: result.app.id, version: result.version, dark: scheme == .dark, from: presenter)
                }
            } else if result.unchanged { notice = Strings.Apps.sourceUnchanged }
        }
    }

    private func release(_ source: AppSource, _ version: Int) {
        guard let app = source.app else { return }
        run(.release) { try await model.backend.release(app: app, version: version); await model.load() }
    }

    private func run(_ work: Work, _ job: @escaping () async throws -> Void) {
        guard busy == nil else { return }
        busy = work
        problem = nil
        notice = nil
        Task {
            defer { busy = nil }
            do { try await job() } catch {
                problem = GitHubAppsModel.words(error, Strings.Apps.sourcePublishFailed)
                if (error as? AppsError)?.code == "github_required" { await model.load() }
            }
        }
    }

    private func remove() {
        Task { if let failed = await model.remove(id) { problem = failed } else { dismiss() } }
    }

    private func loadServers() async {
        guard let app = model.source(id)?.app, let fresh = try? await model.backend.servers(app: app) else { return }
        servers = fresh
    }
}

/// A finding of the automatic checks; a warning when it holds the version for a person.
struct AppFindingRow: View {
    let finding: AppFinding
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(finding.detail).font(.subheadline)
                Text(finding.path).font(.caption.monospaced()).foregroundStyle(Color.friendsMuted)
            }
        } icon: { Image(systemName: finding.review ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(finding.review ? Color.orange : Color.friendsMuted) }
    }
}
