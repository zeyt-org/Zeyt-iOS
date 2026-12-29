import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// «Поделиться» into Pairx from another app, as Android's ShareActivity and «Отправить в…»: text, links, photos, videos and
/// files go to a chat picked here. What is shared is prepared in the App Group (photos made small as the chat's picker makes
/// them, videos and files up to 10 МБ, at most five) and the app sends it through the chat's queue once it is opened
/// (Core/Share/ShareInbox.swift). The chats are the ones the app left as it was put away; nothing leaves the phone here.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] sent in
            guard let context = self?.extensionContext else { return }
            if sent { context.completeRequest(returningItems: nil) }
            else { context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)) }
        }
        let host = UIHostingController(rootView: ShareSheet(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        model.load(extensionContext?.inputItems as? [NSExtensionItem] ?? [])
    }
}

@MainActor final class ShareModel: ObservableObject {
    enum Stage: Equatable { case loading, ready, signedOut, empty }
    @Published private(set) var stage: Stage = .loading
    @Published var text = ""
    @Published var query = ""
    @Published private(set) var kinds: [ShareEntry.Kind] = []
    @Published private(set) var refused = 0
    @Published private(set) var error = ""
    private var account = ""
    private var chats: [SharedChat] = []
    private var share: (id: String, folder: URL)?
    private var items: [ShareEntry.Item] = []
    private var done = false
    var finish: (Bool) -> Void = { _ in }

    /// Where it may go: files only where files may go, narrowed by the search; «Избранное» first.
    var visible: [SharedChat] {
        let term = query.trimmingCharacters(in: .whitespaces)
        let open = chats.filter { kinds.isEmpty || $0.media }
            .filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || ($0.subtitle ?? "").localizedCaseInsensitiveContains(term.hasPrefix("@") ? String(term.dropFirst()) : term) }
        return open.filter(\.saved) + open.filter { !$0.saved }
    }
    var summary: String { ShareInbox.summary(text: text.trimmingCharacters(in: .whitespacesAndNewlines), kinds: kinds) }

    func load(_ inputs: [NSExtensionItem]) {
        guard let saved = ShareInbox.chats() else { stage = .signedOut; return }
        account = saved.account; chats = saved.chats
        guard let share = ShareInbox.begin() else { error = Strings.Share.prepareFailed; stage = .empty; return }
        self.share = share
        Task {
            var words: [String] = []
            var subject: String?
            var providers: [NSItemProvider] = []
            for input in inputs {
                if let body = input.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty { words.append(body) }
                if subject == nil { subject = input.attributedTitle?.string }
                providers += input.attachments ?? []
            }
            var made: [ShareEntry.Item] = []
            var refused = 0
            for provider in providers {
                switch await ShareReader.read(provider, into: share.folder, index: made.count, takesFiles: made.count < ShareInbox.items) {
                case .text(let value): if !words.contains(value) { words.append(value) }
                case .item(let item): made.append(item)
                case .refused: refused += 1
                case .nothing: break
                }
            }
            items = made; kinds = made.map(\.kind); self.refused = refused
            text = ShareInbox.words(words.joined(separator: "\n"), subject: subject)
            stage = made.isEmpty && text.isEmpty ? .empty : .ready
        }
    }

    func send(to chat: SharedChat) {
        guard !done, stage == .ready, let share else { return }
        let words = ShareInbox.words(text, subject: nil)
        guard !words.isEmpty || !items.isEmpty else { return }
        let entry = ShareEntry(id: share.id, account: account, conversation: chat.id, text: words, textKey: UUID().uuidString.lowercased(),
                               items: items, created: Date().timeIntervalSince1970)
        do { try ShareInbox.commit(entry) } catch { self.error = Strings.Share.saveFailed; return }
        done = true
        finish(true)
    }
    func cancel() {
        if !done, let share { ShareInbox.remove(share.id) }
        done = true
        finish(false)
    }
}

/// One shared thing read: words, a file prepared beside the share's manifest, or a file that could not be taken.
enum ShareRead { case text(String), item(ShareEntry.Item), refused, nothing }

enum ShareReader {
    static let photoBytes = 2 * 1024 * 1024, photoLongEdge = 1600

    static func read(_ provider: NSItemProvider, into folder: URL, index: Int, takesFiles: Bool) async -> ShareRead {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        let file = types.contains { $0.conforms(to: .fileURL) }
        if !file, types.contains(where: { $0.conforms(to: .url) }), let url = await url(provider) { return .text(url.absoluteString) }
        if types.contains(where: { $0.conforms(to: .plainText) }), !types.contains(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }),
           !file, let text = await plainText(provider) { return text.isEmpty ? .nothing : .text(text) }
        guard takesFiles else { return .refused }
        let key = UUID().uuidString.lowercased()
        // A GIF goes as a file: as a photo it would lose its motion.
        if types.contains(where: { $0.conforms(to: .image) && !$0.conforms(to: .gif) }) {
            guard let (jpeg, size) = await photo(provider) else { return .refused }
            let name = "\(index).jpg"
            guard (try? jpeg.write(to: folder.appendingPathComponent(name))) != nil else { return .refused }
            return .item(ShareEntry.Item(key: key, kind: .photo, name: Strings.Photo.fileName, file: name, width: Int(size.width), height: Int(size.height)))
        }
        let movie = types.contains { $0.conforms(to: .movie) }
        let type: UTType = movie ? .movie : types.first(where: { $0.conforms(to: .data) }) ?? .data
        guard let (url, original) = await copied(provider, type: type, into: folder, index: index) else { return .refused }
        let name = sanitized(provider.suggestedName.map { name in (name as NSString).pathExtension.isEmpty ? name + "." + original.pathExtension : name } ?? original.lastPathComponent)
        guard movie else { return .item(ShareEntry.Item(key: key, kind: .file, name: name, file: url.lastPathComponent)) }
        let (size, duration) = await video(url)
        return .item(ShareEntry.Item(key: key, kind: .video, name: name, file: url.lastPathComponent, width: size.map { Int($0.width) }, height: size.map { Int($0.height) }, duration: duration))
    }

    private static func url(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                done.resume(returning: url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil })
            }
        }
    }
    private static func plainText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                done.resume(returning: text?.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    /// A JPEG with the long edge at most 1600 px at quality 0.8, upright, as the chat's picker makes it (PhotoPreparer).
    private static func photo(_ provider: NSItemProvider) async -> (Data, CGSize)? {
        await withCheckedContinuation { done in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data, let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { done.resume(returning: nil); return }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: photoLongEdge]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { done.resume(returning: nil); return }
                let size = CGSize(width: image.width, height: image.height)
                let format = UIGraphicsImageRendererFormat.default()
                format.scale = 1; format.opaque = true
                let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size)) }
                guard let jpeg = rendered.jpegData(compressionQuality: 0.8), jpeg.count <= photoBytes else { done.resume(returning: nil); return }
                done.resume(returning: (jpeg, size))
            }
        }
    }

    /// The provider removes its file once the callback returns: it is copied beside the manifest first, if it fits.
    private static func copied(_ provider: NSItemProvider, type: UTType, into folder: URL, index: Int) async -> (URL, URL)? {
        await withCheckedContinuation { done in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { done.resume(returning: nil); return }
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? Int.max
                guard size > 0, size <= ShareInbox.fileBytes else { done.resume(returning: nil); return }
                let ext = url.pathExtension.filter { $0.isLetter || $0.isNumber }
                let copy = folder.appendingPathComponent(ext.isEmpty ? "\(index).bin" : "\(index).\(ext)")
                do { try FileManager.default.copyItem(at: url, to: copy); done.resume(returning: (copy, url)) } catch { done.resume(returning: nil) }
            }
        }
    }

    private static func video(_ url: URL) async -> (CGSize?, Double?) {
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return (nil, seconds) }
        let size = natural.applying(transform)
        return (CGSize(width: abs(size.width).rounded(), height: abs(size.height).rounded()), seconds)
    }

    /// The name the message shows: no folders, no hidden file, at most 120 characters (the app checks it again).
    static func sanitized(_ name: String) -> String {
        var clean = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { clean = Strings.Share.file }
        return String(clean.prefix(120))
    }
}

/// «Отправить в…» as the app's own sheet: search, «Избранное», the chats; the words or the caption above them.
struct ShareSheet: View {
    @ObservedObject var model: ShareModel
    private let accent = Color(red: 0x22 / 255, green: 0x6C / 255, blue: 0xF0 / 255)

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Strings.Schedule.sendTo).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { model.cancel() } } }
        }.tint(accent)
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .signedOut: notice(Strings.Share.signIn, Strings.Share.signInNote)
        case .empty: notice(Strings.Share.nothing, model.error.isEmpty ? Strings.Share.whatGoes : model.error)
        case .ready: list
        }
    }

    private var list: some View {
        List {
            Section {
                TextField(model.kinds.isEmpty ? Strings.Chat.messagePlaceholderShort : Strings.Story.caption, text: $model.text, axis: .vertical).lineLimit(1...6)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.kinds.isEmpty || model.text.isEmpty ? Strings.Share.willSend(model.summary.prefix(1).lowercased() + model.summary.dropFirst()) : Strings.Share.willSendCaptioned(model.summary.prefix(1).lowercased() + model.summary.dropFirst()))
                    if model.refused > 0 { Text(Strings.Share.notAll(ShareInbox.items)) }
                    if !model.error.isEmpty { Text(model.error).foregroundStyle(.red) }
                }
            }
            Section(model.visible.contains { !$0.saved } ? Strings.ChatList.chatsSection : "") {
                ForEach(model.visible, id: \.id) { chat in
                    Button { model.send(to: chat) } label: { row(chat) }.buttonStyle(.plain)
                }
                if model.visible.isEmpty {
                    Text(model.query.isEmpty ? Strings.Share.chatsEmpty : Strings.Apps.nothingFound).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
        }
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.ChatList.search)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func row(_ chat: SharedChat) -> some View {
        HStack(spacing: 14) {
            Group {
                if chat.saved { Image(uiImage: NotesGlyph.image(side: 40)).renderingMode(.template) }
                else { Text(initials(chat.name)).font(.system(size: 15, weight: .semibold)) }
            }
            .foregroundStyle(.white).frame(width: 40, height: 40).background(chat.saved ? accent : tint(chat.id), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.name).lineLimit(1)
                if let subtitle = chat.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
    }
    private func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
    /// A colour per chat, as the app's avatars without a photo.
    private func tint(_ id: String) -> Color {
        let colors: [Color] = [.red, .orange, .purple, .green, .teal, .blue, .pink]
        return colors[Int((UInt64(id.suffix(9)) ?? 0) % UInt64(colors.count))]
    }
    private func notice(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
