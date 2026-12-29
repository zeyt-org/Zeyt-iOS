import SwiftUI
import UIKit

enum AuthorServersText {
    static func state(_ server: AuthorServers.Server) -> String {
        if !server.confirmed { return Strings.Apps.serversWaitingFile }
        return server.approved ? Strings.Apps.serversReady : Strings.Apps.serversWaitingReview
    }
    /// The least ready one speaks for all.
    static func summary(_ servers: AuthorServers) -> String {
        if servers.blocked { return Strings.Moderation.serversBlocked }
        return (servers.servers.first { !$0.confirmed } ?? servers.servers.first { !$0.approved } ?? servers.servers.first).map(state) ?? ""
    }
}

/// The author's own servers an app talks to: where each stands, and the file
/// that shows the server is theirs.
struct AuthorServersView: View {
    let backend: any AppsBackend
    let app: String
    @State var servers: AuthorServers
    let changed: (AuthorServers) -> Void
    @State private var busy = false
    @State private var problem: String?
    @State private var copied: String?

    var body: some View {
        List {
            if servers.blocked { Section { Label(Strings.Apps.serversBlocked, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
            ForEach(servers.servers) { server in
                Section {
                    LabeledContent(Strings.Apps.sourceState, value: AuthorServersText.state(server))
                    if !server.confirmed {
                        if let problem = server.problem { Text(problem).font(.subheadline).foregroundStyle(.red) }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(server.file_url).font(.footnote.monospaced()).textSelection(.enabled)
                            Text(server.file_content).font(.footnote.monospaced()).foregroundStyle(Color.friendsMuted).textSelection(.enabled)
                        }
                        copy(Strings.Apps.serversAddress, server.file_url, "link")
                        copy(Strings.Apps.serversContent, server.file_content, "doc.on.doc")
                    }
                } header: { Text(server.host).textCase(nil) } footer: { if !server.confirmed { Text(Strings.Apps.serversFileNote) } }
            }
            if !servers.allConfirmed {
                Section { Button { check() } label: { HStack { Label(Strings.Apps.serversCheck, systemImage: "arrow.clockwise"); if busy { Spacer(); ProgressView() } } }.disabled(busy) }
            }
            if let problem { Section { Text(problem).foregroundStyle(.red) } }
            if let policy = servers.policyURL { Section { Link(Strings.Apps.serversPolicy, destination: policy) } }
        }
        .navigationTitle(Strings.Apps.serversTitle).navigationBarTitleDisplayMode(.inline)
        .pairxTint()
    }

    private func copy(_ title: String, _ text: String, _ symbol: String) -> some View {
        Button { UIPasteboard.general.string = text; copied = text } label: {
            Label(copied == text ? Strings.Files.copied : title, systemImage: copied == text ? "checkmark" : symbol)
        }
    }

    private func check() {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { servers = try await backend.checkServers(app: app); changed(servers) }
            catch { problem = GitHubAppsModel.words(error, Strings.Apps.serversCheckFailed) }
        }
    }
}
