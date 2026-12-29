import SwiftUI
import UIKit

/// The paperclip's «Файлы» in a chat, as the Mac's «Из «Файлов»…»:
/// something is chosen in «Файлы», then «Отправить «Имя»» — «Совместная работа» (the chat's people get access, the chat
/// its link) or «Отправить копию» (an attachment as before; a folder has no copy). Each row leads on at once.
@MainActor enum FilesChatSend {
    /// `sendCopy` attaches a file of this iPhone to the chat, as the document picker's file is (PickerCoordinator).
    static func start(in chat: Conversation, preview: Bool, sendCopy: @escaping (URL) -> Void) {
        let model = FilesPresentation.shared(preview: preview)
        // The list as it is now: no screen of «Файлы» may have read it for a long while.
        model.store.refresh()
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(FilesChatSendSheet(model: model, chat: chat, preview: preview, sendCopy: sendCopy) { [weak host] next in
            host?.dismiss(animated: true) { next?() }
        }.pairxTint())
        host.modalPresentationStyle = .pageSheet
        host.sheetPresentationController?.detents = [.large()]
        ScreenFront.present(host)
    }

    /// The same inside the «+» sheet: `back` returns to its photos, `close` closes that sheet and then runs what comes next.
    static func page(in chat: Conversation, preview: Bool, back: @escaping () -> Void, close: @escaping ((() -> Void)?) -> Void,
                     sendCopy: @escaping (URL) -> Void) -> UIViewController {
        let model = FilesPresentation.shared(preview: preview)
        model.store.refresh()
        return UIHostingController(rootView: FilesChatSendSheet(model: model, chat: chat, preview: preview, sendCopy: sendCopy, close: close)
            .environment(\.attachBack, back).pairxTint())
    }
}

/// Choose in «Файлы», then how it goes to the chat. `close` dismisses the sheet, then runs what comes after it.
private struct FilesChatSendSheet: View {
    @ObservedObject var model: FilesPresentation
    let chat: Conversation
    let preview: Bool
    let sendCopy: (URL) -> Void
    let close: ((() -> Void)?) -> Void
    @Environment(\.attachBack) private var back
    @State private var path: [String] = []
    @State private var chosen: FilesEntry?
    @State private var making = false
    /// «Совместная работа» was tapped and is leading on: a second tap would open the step after it twice.
    @State private var leading = false
    /// «Совместная работа» as a page of the «+» sheet: what the chat's people get.
    @State private var granting: FilesShareTarget?

    private var surface: Color { back == nil ? FilesLook.surface : Color(uiColor: .attachTile) }
    private var background: Color { back == nil ? FilesLook.background : Color(uiColor: .attachSheet) }

    var body: some View {
        NavigationStack(path: $path) {
            folder("")
                .navigationDestination(for: String.self) { folder($0) }
        }
        // Inside the «+» sheet the ways are one more page of it (`folder`), not a sheet over a sheet.
        .sheet(item: Binding(get: { back == nil ? chosen : nil }, set: { chosen = $0 })) { entry in
            NavigationStack {
                ways(entry).toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { chosen = nil } } }
            }.presentationDetents([.medium])
        }
    }

    /// A folder of «Файлы»: its folders lead on, a file is chosen; a folder below the top can be chosen itself.
    private func folder(_ id: String) -> some View {
        let children = model.store.children(of: id)
        return List {
            if model.store.loading && children.isEmpty {
                FilesLoading()
            } else if model.store.readFailed && children.isEmpty {
                // Not an empty folder: the list could not be read.
                FilesEmpty(scene: .error, title: Strings.Files.loadFailed, note: Strings.Files.listFailedNote, button: Strings.Files.retry) {
                    model.store.refresh()
                }
            } else if children.isEmpty {
                FilesText(Strings.Files.emptyFolder).foregroundStyle(FilesLook.muted)
            } else {
                Section {
                    ForEach(children) { entry in
                        Button {
                            if entry.isFolder { path.push(entry.id) } else { chosen = entry }
                        } label: {
                            // FilesRow draws a folder's chevron itself.
                            FilesRow(model: model, entry: entry, url: model.url(entry))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowBackground(surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(background.ignoresSafeArea())
        // Shown by the page on top only: every folder under it would push the same.
        .navigationDestination(isPresented: Binding(get: { back != nil && chosen != nil && id == path.last ?? "" }, set: { if !$0 { chosen = nil } })) {
            if let chosen { ways(chosen) }
        }
        .navigationTitle(id.isEmpty ? Strings.Files.title : (id as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if id.isEmpty { ToolbarItem(placement: .cancellationAction) { AttachCancelButton { if let back { back() } else { close(nil) } } } }
            if !id.isEmpty, let entry = model.store.entry(id) {
                ToolbarItem(placement: .confirmationAction) { Button(Strings.Files.choose) { chosen = entry }.fontWeight(.semibold) }
            }
        }
    }

    /// «Отправить «Имя»»: two rows, as Apple Messages, each going on at once.
    private func ways(_ entry: FilesEntry) -> some View {
        List {
            Section {
                row(icon: entry.isFolder ? "type-folder-shared" : "type-" + FilesEntryKind(entry).rawValue, title: Strings.Files.collaborate,
                    note: entry.isFolder ? Strings.Files.collaborateFolderNote : Strings.Files.collaborateFileNote) {
                    guard !leading else { return }
                    leading = true
                    Task {
                        let target = await FilesShareTarget.forEntry(entry.id, name: entry.name, isFolder: entry.isFolder, shares: model.shares)
                        guard back == nil else { granting = target; leading = false; return }
                        chosen = nil
                        close { FilesCollaborate.grant(target, place: entry.id, in: chat, preview: preview) }
                    }
                }
                // A folder goes only as access: it has no copy to attach.
                if !entry.isFolder {
                    row(icon: "type-document", title: Strings.Files.sendCopy, note: Strings.Files.sendCopyNote) {
                        guard !making else { return }
                        making = true
                        Task {
                            // Made, the row stays spent: the sheet is closing, and one more tap would send a second copy.
                            guard let url = await model.store.open(entry), let copy = Self.copy(url) else { making = false; return }
                            if back == nil { chosen = nil }
                            close { sendCopy(copy) }
                        }
                    }
                    .disabled(making)
                }
            }
            .listRowBackground(surface)
        }
        .scrollContentBackground(.hidden)
        .background(background.ignoresSafeArea())
        .navigationDestination(isPresented: Binding(get: { granting != nil }, set: { if !$0 { granting = nil } })) {
            if let granting, let session = ChatRuntime.shared.session {
                FilesGrantSheet(model: model, store: session.store, target: granting, place: entry.id, chat: chat) { close(nil) }
            }
        }
        .navigationTitle(Strings.Files.sendTitle(entry.name))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(icon: String, title: String, note: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                FilesLook.image(icon).resizable().scaledToFit().frame(width: 28, height: 28).foregroundStyle(FilesLook.text).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(FilesLook.text)
                    Text(note).font(.footnote).foregroundStyle(FilesLook.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if making, title == Strings.Files.sendCopy { FilesRing(side: 20) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The file of «Файлы» copied for the chat: the attachment's path takes and removes its file (PickerCoordinator).
    private static func copy(_ url: URL) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-files-send-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: target) } catch { return nil }
        return target
    }
}
