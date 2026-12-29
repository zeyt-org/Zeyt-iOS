import SwiftUI
import UIKit

/// «Совместная работа» on the iPhone, as the Mac's FilesChat: a
/// chat is picked (the app's own picker), «Дать доступ участникам чата» shows whom the key goes to before it goes, then
/// the link goes into that chat — never the key.
@MainActor enum FilesCollaborate {
    /// From «Файлы» or a document: first the chat, then the access.
    /// `place` is what was chosen in «Файлы» (its path): inside a share the link points at it, not at the share's root.
    static func start(_ target: FilesShareTarget, place: String? = nil, preview: Bool) {
        guard let session = ChatRuntime.shared.session else { return }
        let picker = UIHostingController(rootView: AnyView(EmptyView()))
        picker.rootView = AnyView(ForwardPicker(session: session, title: Strings.Files.collaborate, allows: { session.store.canSendFilesLink(to: $0) },
                                                offersSaved: false) { [weak picker] chat in
            picker?.dismiss(animated: true) {
                guard let chat else { return }
                grant(target, place: place, in: chat, preview: preview)
            }
        } cancel: { [weak picker] in picker?.dismiss(animated: true) }
            .pairxTint())
        present(picker, detents: true)
    }

    /// From a chat (its paperclip, or a document opened there): the access step for that chat.
    static func grant(_ target: FilesShareTarget, place: String? = nil, in chat: Conversation, preview: Bool) {
        guard let session = ChatRuntime.shared.session else { return }
        let model = FilesPresentation.shared(preview: preview)
        let host = UIHostingController(rootView: AnyView(FilesGrantSheet(model: model, store: session.store, target: target, place: place, chat: chat).pairxTint()))
        present(host, detents: false)
    }

    private static func present(_ controller: UIViewController, detents: Bool) {
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = detents ? [.medium(), .large()] : [.large()]
            sheet.prefersGrabberVisible = detents
        }
        ScreenFront.present(controller)
    }
}

/// «Дать доступ участникам чата»: the file or folder, the people without access (three faces and names, «и ещё N»), the
/// role («Просмотр» by default, «Правка» possible — only for one who manages), who has access already and who is only
/// invited. One who cannot manage sends the link only: «Доступ даёт Аня», the others ask on the card.
struct FilesGrantSheet: View {
    @ObservedObject var model: FilesPresentation
    let store: ChatStore
    let target: FilesShareTarget
    var place: String?
    let chat: Conversation
    /// Set where it is a page of the chat's «+» sheet, whose bar has the way back: called once the link is sent.
    var onSent: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var people: [FilesChatPerson]?
    @State private var role = "view"
    @State private var busy = false
    @State private var note: String?
    @ScaledMetric(relativeTo: .body) private var face: CGFloat = 32

    private var shares: FilesShareStore { model.shares }
    private var manages: Bool { target.share.map(shares.canManage) ?? true }
    private var plan: FilesGrantPlan { FilesGrantPlan(people: people ?? [], detail: target.share.flatMap { shares.details[$0] }) }

    private var surface: Color { onSent == nil ? FilesLook.surface : Color(uiColor: .attachTile) }
    private var background: Color { onSent == nil ? FilesLook.background : Color(uiColor: .attachSheet) }

    var body: some View {
        Group {
            if onSent == nil { NavigationStack { page } } else { page.navigationBarBackButtonHidden(busy) }
        }
        // Nothing goes until the button: a swipe closes it like «Отмена».
        .interactiveDismissDisabled(busy)
        .task { await load() }
    }

    private var page: some View {
        List {
            // The window's whole name, as a heading of its own: the bar is too narrow for it.
            FilesText(Strings.Files.grantTitle).font(.title3.weight(.semibold)).foregroundStyle(FilesLook.text)
                .accessibilityAddTraits(.isHeader)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
            Section {
                HStack(spacing: 12) {
                    FilesLook.image(target.isFolder ? "type-folder-shared" : "type-" + FilesEntryKind(name: target.name).rawValue)
                        .resizable().scaledToFit().frame(width: face, height: face).foregroundStyle(FilesLook.text)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        Text(target.isFolder ? Strings.Files.collaborateFolderNote : Strings.Files.collaborateFileNote)
                            .font(.footnote).foregroundStyle(FilesLook.muted)
                    }
                }
            }
            .listRowBackground(surface)
            if let people {
                Section {
                    if people.isEmpty {
                        FilesText(Strings.Files.nobodyInChat).foregroundStyle(FilesLook.muted)
                    } else if !plan.without.isEmpty {
                        HStack(spacing: 10) {
                            HStack(spacing: -8) {
                                ForEach(plan.without.prefix(3), id: \.account) { person in
                                    ChatAvatar(url: nil, name: person.name, seed: UIAvatarView.colorSeed(id: nil, name: person.name), size: face)
                                        .frame(width: face, height: face)
                                        .overlay(Circle().stroke(surface, lineWidth: 2))
                                }
                            }
                            // Faces alone do not say who: their names beside them, the rest counted.
                            Text(FilesGrantPlan.list(plan.without)).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(plan.without.map(\.name).joined(separator: ", "))
                    }
                    if manages, !plan.without.isEmpty {
                        Picker(Strings.Files.role, selection: $role) {
                            FilesText(Strings.Files.roleView).tag("view")
                            FilesText(Strings.Files.roleEdit).tag("edit")
                        }
                        .pickerStyle(.segmented)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if !plan.members.isEmpty { let t = Strings.Files.alreadyHave(FilesGrantPlan.list(plan.members)); FilesText(t).accessibilityLabel(t) }
                        if !plan.invited.isEmpty { let t = Strings.Files.invitedList(FilesGrantPlan.list(plan.invited)); FilesText(t).accessibilityLabel(t) }
                        if !manages, let share = target.share {
                            let t = Strings.Files.grantByOwner(firstName(shares.details[share]?.owner ?? shares.row(share)?.owner ?? ""))
                            FilesText(t).accessibilityLabel(t)
                        }
                        if let note { Text(note).foregroundStyle(FilesLook.text) }
                    }
                }
                .listRowBackground(surface)
            } else {
                Section { FilesRing(side: 22).frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if onSent == nil { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } } }
            // The window's one main action, the app's prominent commit button (the designer, 05.12); «Отмена» stays plain.
            ToolbarItem(placement: .confirmationAction) {
                if busy { FilesRing(side: 20) } else {
                    CommitButton(manages && !plan.without.isEmpty ? Strings.Files.grantAccess : Strings.Files.sendLink) { Task { await grant() } }
                        .disabled(people == nil)
                }
            }
        }
    }

    private func firstName(_ account: String) -> String {
        let name = FilesShareText.name(shares, account)
        return name.split(separator: " ").first.map(String.init) ?? name
    }

    private func load() async {
        if let share = target.share { await shares.loadDetail(share) }
        people = await store.filesPeople(chat, me: shares.me)
    }

    private func grant() async {
        guard !busy else { return }
        busy = true; note = nil
        defer { busy = false }
        switch await shares.collaborate(target, place: place, people: people ?? [], role: role, chat: chat.id) {
        case .send(let link):
            if store.sendFilesLink(link, to: chat) { if let onSent { onSent() } else { dismiss() } } else { note = Strings.Files.actionFailed }
        case .keyChanged(let name): note = Strings.Files.keyChangedInvite(name)
        case .notInvited(let names): note = Strings.Files.notInvited(names.joined(separator: ", "))
        case .docMoving: note = Strings.Files.docMoving
        case .unanswered: note = Strings.Files.unanswered
        case .failed: note = Strings.Files.actionFailed
        }
    }
}
