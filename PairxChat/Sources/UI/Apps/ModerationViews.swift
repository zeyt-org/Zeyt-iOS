import SwiftUI

/// «Профиль → Приложения → Проверка» for operators: versions
/// waiting for a look and apps with open reports, oldest first; an app's page runs a version in the sandbox people get,
/// shows its code and findings, and takes the decisions. Only accounts the owner added on the server see it; the
/// service refuses everyone else.
struct ModerationQueueView: View {
    let backend: any AppsBackend
    @State private var queue: ModerationQueue?
    @State private var problem: String?

    var body: some View {
        List {
            if let problem { Section { Text(problem).foregroundStyle(Color.friendsMuted) } }
            if let queue {
                Section {
                    if queue.reviews.isEmpty { Text(Strings.Moderation.nothing).foregroundStyle(Color.friendsMuted) }
                    ForEach(queue.reviews) { review in
                        NavigationLink { ModerationAppView(backend: backend, appID: review.app.id) } label: {
                            ModerationRow(title: review.app.name, detail: Self.detail(review), since: review.submitted_at, overdue: review.overdue)
                        }
                    }
                } header: { Text(Strings.Moderation.reviews) } footer: { Text(Strings.Moderation.reviewsPromise) }
                Section {
                    if queue.reports.isEmpty { Text(Strings.Moderation.noReports).foregroundStyle(Color.friendsMuted) }
                    ForEach(queue.reports) { reports in
                        NavigationLink { ModerationAppView(backend: backend, appID: reports.app.id) } label: {
                            ModerationRow(title: reports.app.name, detail: "\(Self.count(reports.count)): " + reports.reasons.map(ModerationText.reason).joined(separator: ", ")
                                          + (reports.blocked ? Strings.Moderation.blockedSuffix : ""), since: reports.oldest_at, overdue: reports.overdue)
                        }
                    }
                } header: { Text(Strings.Moderation.reports) } footer: { Text(Strings.Moderation.reportsPromise) }
            } else if problem == nil {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
        }
        .navigationTitle(Strings.Moderation.title).navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        // Back from an app's page, the queue shows what was decided there.
        .onAppear { Task { await load() } }
        .pairxTint()
    }

    private func load() async {
        do { queue = try await backend.moderationQueue(); problem = nil }
        catch { problem = (error as? AppsError)?.message ?? Strings.Moderation.queueFailed }
    }

    static func detail(_ review: ModerationQueue.Review) -> String {
        var parts = [Strings.Moderation.version(review.version)]
        if review.kind == "catalog" {
            parts.append(review.listed ? Strings.Moderation.newListedVersion : Strings.Moderation.toCatalog + (review.listing?.slug.map { Strings.Moderation.asName($0) } ?? ""))
        } else {
            parts.append(Strings.Moderation.sandboxSigns)
        }
        if review.signs > 0 && review.kind == "catalog" { parts.append(Strings.Moderation.signsCount(review.signs)) }
        return parts.joined(separator: " · ")
    }

    static func count(_ n: Int) -> String {
        Strings.Moderation.reportsCount(n)
    }
}

private struct ModerationRow: View {
    let title: String
    let detail: String
    let since: Double
    let overdue: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(detail).font(.subheadline).foregroundStyle(Color.friendsMuted).lineLimit(2)
            }
            Spacer(minLength: 6)
            Text(ModerationText.age(since)).font(.subheadline.monospacedDigit()).foregroundStyle(overdue ? Color.red : Color.friendsMuted)
                .accessibilityLabel(overdue ? Strings.Moderation.overdue(ModerationText.age(since)) : ModerationText.age(since))
        }
    }
}

enum ModerationText {
    static func reason(_ id: String) -> String {
        AppReport.reasons.first { $0.id == id }?.title.lowercased() ?? id
    }

    /// «12 мин», «5 ч», «3 дн» since a moment.
    static func age(_ since: Double) -> String {
        let seconds = max(0, Date().timeIntervalSince1970 - since)
        if seconds < 3600 { return Strings.Moderation.ageMinutes(Int(seconds / 60)) }
        if seconds < 72 * 3600 { return Strings.Moderation.ageHours(Int(seconds / 3600)) }
        return Strings.Moderation.ageDays(Int(seconds / 86_400))
    }

    static func date(_ at: Double) -> String {
        Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened)
    }

    static func state(_ state: String) -> String {
        switch state {
        case "checked": return Strings.Moderation.stateChecked
        case "review": return Strings.Moderation.stateReview
        case "rejected": return Strings.Moderation.stateRejected
        case "blocked": return Strings.Moderation.stateBlocked
        default: return state
        }
    }

    static func action(_ action: String) -> String {
        switch action {
        case "approve_catalog": return Strings.Moderation.approvedCatalog
        case "reject_catalog": return Strings.Moderation.rejectedCatalog
        case "approve_signs": return Strings.Moderation.signsChecked
        case "reject_signs": return Strings.Moderation.rejectedSigns
        case "block": return Strings.Moderation.appBlocked
        case "unblock": return Strings.Moderation.appUnblocked
        case "unlist": return Strings.Moderation.unlisted
        case "age_adult": return Strings.Moderation.ageAdult
        case "age_clear": return Strings.Moderation.ageClear
        case "block_code": return Strings.Moderation.stateBlocked
        case "block_owner": return Strings.Moderation.authorBlocked
        case "unblock_owner": return Strings.Moderation.authorUnblocked
        case "resolve_reports": return Strings.Moderation.reportsClosed
        case "block_servers": return Strings.Moderation.serversBlocked
        case "unblock_servers": return Strings.Moderation.serversUnblocked
        case "author_leave": return Strings.Moderation.authorLeft
        default: return action
        }
    }
}

/// One app for an operator: what waits, findings, reports, versions and the log, and every action on it.
struct ModerationAppView: View {
    let backend: any AppsBackend
    let appID: String
    @Environment(\.colorScheme) private var scheme
    @State private var app: ModerationApp?
    @State private var problem: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var prompt: Prompt?
    @State private var reason = ""
    @State private var code: CodeSheet?

    /// A decision that needs words: a refusal (the author reads it) or an action with a reason (the log keeps it).
    private struct Prompt: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirm: String
        let kind: Kind
        enum Kind { case reject(Int64), act(ModerationAction, Int?) }
    }
    private struct CodeSheet: Identifiable {
        let version: AppVersionInfo
        var id: String { version.hash }
    }

    var body: some View {
        List {
            if let notice { Section { Text(notice).foregroundStyle(Color.friendsMuted) } }
            if let problem { Section { Text(problem).foregroundStyle(.red) } }
            if let app {
                header(app)
                if let review = app.pending { pending(app, review) }
                if let servers = app.servers, !servers.servers.isEmpty { authorServers(servers) }
                reports(app)
                versions(app)
                if !app.history.isEmpty {
                    Section(Strings.Moderation.log) {
                        ForEach(Array(app.history.enumerated()), id: \.offset) { _, event in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ModerationText.action(event.action) + (event.version.map { Strings.Moderation.versionSuffix($0) } ?? ""))
                                Text([ModerationText.date(event.at), event.operator, event.note].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(Color.friendsMuted)
                            }
                        }
                    }
                }
            } else if problem == nil {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
        }
        .navigationTitle(app?.name ?? Strings.Moderation.app).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if busy { ProgressView() } else if let app { actions(app) }
            }
        }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField(Strings.Moderation.reason, text: $reason)
            Button(Strings.Common.cancel, role: .cancel) { prompt = nil }
            Button(prompt?.confirm ?? Strings.Common.done, role: .destructive) { confirm() }
                .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text(prompt?.message ?? "") }
        .sheet(item: $code) { sheet in
            if let cache = AppsRuntime.shared.cache { AppCodeView(version: sheet.version, cache: cache, backend: backend) }
        }
        .task { await load() }
        .refreshable { await load() }
        .pairxTint()
    }

    @ViewBuilder private func header(_ app: ModerationApp) -> some View {
        Section {
            HStack(spacing: 12) {
                AppIconView(name: app.name, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.headline)
                    Text(app.listed ? Strings.Moderation.inCatalog + (app.slug.map { " · \($0)" } ?? "") : Strings.Moderation.byLink).font(.subheadline).foregroundStyle(Color.friendsMuted)
                }
            }
            if app.official == true { OfficialBadge(prefix: Strings.Moderation.officialPrefix) }
            if app.blocked { Text(Strings.Moderation.blocked + (app.blocked_reason.map { ": \($0)" } ?? "")).foregroundStyle(.red) }
            // A mark 18+ from before Pairx stopped having such apps: the app opens for nobody until it is lifted.
            if app.age_override != nil { LabeledContent(Strings.Moderation.ageMark, value: Strings.Moderation.doesntOpen) }
            if let summary = app.summary { Text(summary).font(.subheadline) }
            LabeledContent(Strings.Moderation.author, value: app.publisher ?? (app.origin == "quick" ? Strings.Moderation.userCode : Strings.Moderation.developer))
            LabeledContent(Strings.Moderation.account, value: app.owner.account + (app.owner.blocked ? Strings.Moderation.blockedSuffix : ""))
                .textSelection(.enabled)
            LabeledContent(Strings.Moderation.authorApps, value: "\(app.owner.apps)")
        }
    }

    @ViewBuilder private func pending(_ app: ModerationApp, _ review: ModerationApp.Review) -> some View {
        let version = app.versions.first { $0.number == review.version }
        Section {
            LabeledContent(Strings.Moderation.versionLabel, value: "\(review.version)" + (version.map { " · \($0.name)" } ?? ""))
            LabeledContent(Strings.Moderation.waiting, value: ModerationText.age(review.submitted_at))
            if review.kind == "catalog", let listing = review.listing {
                if let slug = listing.slug { LabeledContent(Strings.Story.areaLink, value: "\(Brand.links)/app/\(slug)") }
                if let category = listing.category { LabeledContent(Strings.Moderation.category, value: category) }
                if let summary = listing.summary { Text(summary).font(.subheadline) }
            }
            if let version, !version.findings.isEmpty {
                ForEach(Array(version.findings.enumerated()), id: \.offset) { _, finding in
                    AppFindingRow(finding: finding)
                }
            }
            if let version, !version.permissions.isEmpty {
                LabeledContent(Strings.Moderation.permissions, value: version.permissions.map(AppPermissionText.short).joined(separator: ", "))
            }
            Button { showCode(review.version) } label: { Label(Strings.Moderation.viewCode, systemImage: "chevron.left.forwardslash.chevron.right") }
            Button { openVersion(review.version) } label: { Label(Strings.Moderation.openVersion, systemImage: "play.rectangle") }
            Button { decide(review.id, approve: true, note: nil) } label: { Label(Strings.Moderation.approve, systemImage: "checkmark.seal") }
            Button(role: .destructive) {
                ask(title: Strings.Moderation.reject, message: Strings.Moderation.reasonSeen, confirm: Strings.Moderation.reject, kind: .reject(review.id))
            } label: { Label(Strings.Moderation.rejectEllipsis, systemImage: "xmark.seal") }
        } header: {
            Text(review.kind == "catalog" ? (app.listed ? Strings.Moderation.newVersionListed : Strings.Moderation.catalogRequest) : Strings.Moderation.sandboxSignsTitle)
        } footer: {
            Text(Strings.Moderation.codeFirst)
        }
    }

    @ViewBuilder private func authorServers(_ servers: AuthorServers) -> some View {
        Section {
            ForEach(servers.servers) { LabeledContent($0.host, value: AuthorServersText.state($0)) }
            if let policy = servers.policyURL { Link(Strings.Apps.serversPolicy, destination: policy) }
            if servers.blocked {
                Button { act(.unblockServers, reason: nil, version: nil) } label: { Label(Strings.Moderation.unblockServers, systemImage: "network") }
            } else {
                Button(role: .destructive) {
                    ask(title: Strings.Moderation.blockServers, message: Strings.Moderation.blockServersNote, confirm: Strings.Study.disconnect, kind: .act(.blockServers, nil))
                } label: { Label(Strings.Moderation.blockServersEllipsis, systemImage: "network.slash") }
            }
        } header: { Text(Strings.Apps.serversOfAuthor) } footer: { if servers.blocked { Text(Strings.Apps.serversBlocked) } }
    }

    @ViewBuilder private func reports(_ app: ModerationApp) -> some View {
        let open = app.openReports
        if !app.reports.isEmpty {
            Section {
                ForEach(open) { report in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ModerationText.reason(report.reason).capitalized(with: AppLanguage.locale))
                        if let comment = report.comment { Text(comment).font(.subheadline) }
                        Text(ModerationText.date(report.created_at) + (report.version.map { Strings.Moderation.versionDot($0) } ?? ""))
                            .font(.caption).foregroundStyle(Color.friendsMuted)
                    }
                }
                if open.isEmpty { Text(Strings.Moderation.noReports).foregroundStyle(Color.friendsMuted) }
                if !open.isEmpty {
                    Button { act(.resolveReports, reason: nil, version: nil) } label: { Label(Strings.Moderation.closeNoAction, systemImage: "checkmark.circle") }
                }
            } header: { Text(Strings.Moderation.reports) } footer: {
                let closed = app.reports.count - open.count
                Text(closed > 0 ? Strings.Moderation.closedBefore(closed) : Strings.Moderation.closingNote)
            }
        }
    }

    @ViewBuilder private func versions(_ app: ModerationApp) -> some View {
        Section(Strings.Moderation.versions) {
            ForEach(app.versions) { version in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Strings.Moderation.version(version.number) + (version.current ? Strings.Moderation.currentSuffix : "") + (version.approved ? Strings.Moderation.approvedSuffix : ""))
                    Text([ModerationText.state(version.state), version.findings.isEmpty ? nil : Strings.Moderation.findings(version.findings.count), ModerationText.date(version.created_at)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color.friendsMuted)
                }
                .contextMenu {
                    Button { showCode(version.number) } label: { Label(Strings.Moderation.viewCode, systemImage: "chevron.left.forwardslash.chevron.right") }
                    if version.state != "blocked" {
                        Button { openVersion(version.number) } label: { Label(Strings.Common.open, systemImage: "play.rectangle") }
                        Button(role: .destructive) {
                            ask(title: Strings.Moderation.blockCodeQuestion(version.number), message: Strings.Moderation.blockCodeNote,
                                confirm: Strings.Chat.block, kind: .act(.blockCode, version.number))
                        } label: { Label(Strings.Moderation.blockCode, systemImage: "nosign") }
                    }
                }
            }
        }
    }

    private func actions(_ app: ModerationApp) -> some View {
        Menu {
            // No marking 18+ any more (every app is for everyone): an old mark can only be lifted.
            if app.age_override != nil {
                Button { act(.ageClear, reason: nil, version: nil) } label: { Label(Strings.Moderation.clearAge, systemImage: "18.circle") }
            }
            if app.listed {
                Button(role: .destructive) {
                    ask(title: Strings.Moderation.unlist, message: Strings.Moderation.unlistNote, confirm: Strings.Study.remove, kind: .act(.unlist, nil))
                } label: { Label(Strings.Moderation.unlistEllipsis, systemImage: "rectangle.stack.badge.minus") }
            }
            Divider()
            if app.blocked {
                Button { act(.unblock, reason: nil, version: nil) } label: { Label(Strings.Moderation.unblockApp, systemImage: "lock.open") }
            } else {
                Button(role: .destructive) {
                    ask(title: Strings.Moderation.blockApp, message: Strings.Moderation.blockAppNote, confirm: Strings.Chat.block, kind: .act(.block, nil))
                } label: { Label(Strings.Moderation.blockAppEllipsis, systemImage: "lock") }
            }
            if app.owner.blocked {
                Button { act(.unblockOwner, reason: nil, version: nil) } label: { Label(Strings.Moderation.unblockAuthor, systemImage: "person.crop.circle.badge.checkmark") }
            } else {
                Button(role: .destructive) {
                    ask(title: Strings.Moderation.blockAuthor, message: Strings.Moderation.blockAuthorNote, confirm: Strings.Chat.block, kind: .act(.blockOwner, nil))
                } label: { Label(Strings.Moderation.blockAuthorEllipsis, systemImage: "person.crop.circle.badge.xmark") }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel(Strings.Moderation.actions)
    }

    private func ask(title: String, message: String, confirm: String, kind: Prompt.Kind) {
        reason = ""
        prompt = Prompt(title: title, message: message, confirm: confirm, kind: kind)
    }

    private func confirm() {
        guard let prompt else { return }
        self.prompt = nil
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        switch prompt.kind {
        case .reject(let review): decide(review, approve: false, note: text)
        case .act(let action, let version): act(action, reason: text, version: version)
        }
    }

    private func load() async {
        do { app = try await backend.moderationApp(appID); problem = nil }
        catch { problem = (error as? AppsError)?.message ?? Strings.Moderation.appFailed }
    }

    private func decide(_ review: Int64, approve: Bool, note: String?) {
        run(approve ? Strings.Moderation.approved : Strings.Moderation.rejected) { try await backend.decide(review: review, approve: approve, note: note) }
    }

    private func act(_ action: ModerationAction, reason: String?, version: Int?) {
        run(Strings.Moderation.doneAction(ModerationText.action(action.rawValue))) { try await backend.moderate(app: appID, action: action, reason: reason, version: version) }
    }

    private func run(_ done: String, _ work: @escaping () async throws -> Void) {
        busy = true
        problem = nil
        Task {
            do {
                try await work()
                notice = done
                await load()
            } catch {
                problem = (error as? AppsError)?.message ?? Strings.Moderation.actionFailed
            }
            busy = false
        }
    }

    /// The files of a version through an operator's preview: nothing runs until «Открыть версию».
    private func showCode(_ number: Int) {
        Task {
            do { code = CodeSheet(version: try await backend.open(app: appID, preview: number).app.version) }
            catch { problem = (error as? AppsError)?.message ?? Strings.Moderation.codeFailed }
        }
    }

    private func openVersion(_ number: Int) {
        guard let presenter = AppsRuntime.topController() else { return }
        AppsRuntime.shared.openPreview(appID: appID, version: number, dark: scheme == .dark, from: presenter)
    }
}
