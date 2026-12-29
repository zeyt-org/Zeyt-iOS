import SwiftUI
import UIKit

/// What a permission lets an app do, in the person's words.
enum AppPermissionText {
    static func describe(_ permission: String) -> String {
        switch permission {
        case "storage": return Strings.Apps.permStorageNote
        case "profile.basic": return Strings.Apps.permProfileNote
        case "chat.members": return Strings.Apps.permMembersNote
        case "network": return Strings.Apps.permNetworkNote
        default: return "«\(permission)»"
        }
    }

    static func icon(_ permission: String) -> String {
        switch permission {
        case "storage": return "tray.full"
        case "profile.basic": return "person"
        case "chat.members": return "pairx.groups"
        case "network": return "network"
        default: return "questionmark.square"
        }
    }
}

struct AppNoticeRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PairxGlyph.image(icon, size: 18).foregroundStyle(Color.friendsAccent).frame(width: 26)
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// An app's square: its first letter on the accent until apps have icons in the list.
struct AppIconView: View {
    let name: String
    var size: CGFloat = 40
    /// The hash of the app's icon file: it takes the letter's place once loaded (AppsRuntime.icon).
    var icon: String? = nil
    @State private var image: UIImage?

    /// Each app its own colour from its name, by the palette people and groups wear (UIAvatarView), the same in the
    /// catalog, the sheets and the chat's card; they were all the same blue square.
    private var colors: [Color] {
        let pair = UIAvatarView.paletteGradient(forSeed: UIAvatarView.colorSeed(id: nil, name: name))
        return [Color(uiColor: pair.top), Color(uiColor: pair.bottom)]
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else {
                    Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                        .font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
            .task(id: icon) { image = nil; if let icon { image = await AppsRuntime.shared.icon(icon) } }
    }
}

/// «Pairx» with the blue check for an official app of Pairx: native, outside the page, so no app can draw it.
struct OfficialBadge: View {
    var prefix = ""
    var body: some View {
        HStack(spacing: 4) {
            Text(prefix + Brand.app).font(.subheadline.weight(.semibold)).foregroundStyle(Color.friendsMuted)
            Image(systemName: "checkmark.seal.fill").font(.subheadline).foregroundStyle(.blue)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(prefix + Strings.Apps.officialShort)
    }
}

/// «О приложении»: who made it, its version, link and permissions.
struct AppAboutSheet: View {
    let app: AppInfo
    let author: String?
    let previewing: Bool
    let showCode: () -> Void
    @State private var copied = false

    private var manifest: AppManifest { app.version.manifest }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AppIconView(name: manifest.name, size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(manifest.name).font(.headline)
                            if app.isOfficial { OfficialBadge(prefix: Strings.Apps.developerPrefix) }
                            else { Text(author.map { Strings.Apps.userCodeNamed($0) } ?? Strings.AppCard.userCode).font(.subheadline).foregroundStyle(Color.friendsMuted) }
                        }
                    }
                    if !manifest.description.isEmpty { Text(manifest.description) }
                }
                Section {
                    LabeledContent(Strings.Moderation.versionLabel, value: "\(app.version.number)")
                    LabeledContent(Strings.Apps.size, value: ByteCountFormatter.string(fromByteCount: Int64(app.version.files.reduce(0) { $0 + $1.size }), countStyle: .file))
                }
                if !manifest.permissions.isEmpty {
                    Section(Strings.Moderation.permissions) {
                        ForEach(manifest.permissions, id: \.self) { Text(AppPermissionText.describe($0)) }
                    }
                }
                if let network = app.network, !network.servers.isEmpty {
                    Section {
                        ForEach(network.hosts, id: \.self) { Text($0) }
                        if let policy = network.policyURL { Link(Strings.Apps.serversPolicy, destination: policy) }
                    } header: { Text(Strings.Apps.serversOfAuthor) } footer: { Text(network.blocked ? Strings.Apps.serversBlocked : app.sharesName ? Strings.Apps.serversPeopleNoteName : Strings.Apps.serversPeopleNote) }
                }
                Section {
                    Button { showCode() } label: { Label(Strings.Moderation.viewCode, systemImage: "chevron.left.forwardslash.chevron.right") }
                    if !previewing {
                        Button {
                            UIPasteboard.general.string = app.link
                            copied = true
                        } label: { Label(copied ? Strings.Common.linkCopied : Strings.Common.copyLink, systemImage: copied ? "checkmark" : "link") }
                    }
                } footer: {
                    Text(previewing ? Strings.Apps.previewAbout : Strings.Apps.codeOpenAt(app.link))
                }
            }
            .navigationTitle(Strings.Apps.about).navigationBarTitleDisplayMode(.inline)
        }
        .pairxTint()
    }
}

/// «Посмотреть код»: every file of the version, text shown as it is.
struct AppCodeView: View {
    let version: AppVersionInfo
    let cache: AppFileCache
    let backend: any AppsBackend
    @Environment(\.dismiss) private var dismiss
    @State private var files: [String: Data]?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let files {
                    List(version.files, id: \.path) { file in
                        NavigationLink {
                            AppFileText(file: file, data: files[file.path])
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.path).font(.body.monospaced())
                                Text("\(file.mime) · \(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))")
                                    .font(.caption).foregroundStyle(Color.friendsMuted)
                            }
                        }
                    }
                } else if let problem {
                    Text(problem).foregroundStyle(Color.friendsMuted).padding()
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(Strings.Apps.code).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
        }
        .pairxTint()
        .task {
            do { files = try await cache.files(for: version) { [backend] hash in try await backend.file(hash) } }
            catch { problem = (error as? AppsError)?.message ?? Strings.Moderation.codeFailed }
        }
    }
}

private struct AppFileText: View {
    let file: AppFile
    let data: Data?

    var body: some View {
        Group {
            if let data, let text = String(data: data, encoding: .utf8), file.mime.hasPrefix("text/") || file.mime.contains("json") || file.mime.contains("javascript") || file.mime.contains("svg") {
                ScrollView([.vertical, .horizontal]) {
                    Text(text.count > 200_000 ? String(text.prefix(200_000)) + "\n…" : text)
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(12)
                }
            } else {
                Text(Strings.Apps.binaryFile(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))).foregroundStyle(Color.friendsMuted)
            }
        }
        .navigationTitle(file.path).navigationBarTitleDisplayMode(.inline)
    }
}

/// How to make an app with any AI chat: a prompt that knows the sandbox's rules and the bridge.
struct AppHowToView: View {
    @State private var copied = false

    static var prompt: String { Strings.Apps.aiPrompt }

    var body: some View {
        List {
            Section {
                Text(Strings.Apps.howToIntro)
            }
            Section {
                Text(Self.prompt).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = Self.prompt
                    copied = true
                } label: { Label(copied ? Strings.Apps.promptCopied : Strings.Apps.copyPrompt, systemImage: copied ? "checkmark" : "doc.on.doc") }
            } header: { Text(Strings.Apps.promptTitle) }
            Section {
                AppNoticeRow(icon: "eye", text: Strings.Apps.tipPreview)
                AppNoticeRow(icon: "arrow.triangle.2.circlepath", text: Strings.Apps.tipUpdate)
                AppNoticeRow(icon: "checkmark.shield", text: Strings.Apps.tipReview)
            } header: { Text(Strings.Apps.tips) }
        }
        .navigationTitle(Strings.Apps.howTo).navigationBarTitleDisplayMode(.inline)
        .pairxTint()
    }
}
