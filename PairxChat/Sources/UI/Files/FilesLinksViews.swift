import SwiftUI
import UIKit

/// «Ссылка для людей без Zeyt» in a share's «Доступ» (the Mac's links block, Proton
/// Drive's public links): only managers see it, as only they read the addresses. Each link says its risk plainly
/// («без пароля · без срока»), copies whole (the secret after # never shows), is revoked after a question; an exposed
/// one — a former manager could read it — is reissued. «Получить ссылку…» opens a short form: the term and a password.
struct FilesLinksSection: View {
    @ObservedObject var model: FilesPresentation
    let share: String
    /// Kept by the people's sheet: a sheet or an alert presented from a row of a list is lost with the row.
    @ObservedObject var ui: FilesLinksUI

    private var shares: FilesShareStore { model.shares }
    private var list: [FilesPublicLink] { shares.publicLinks[share] ?? [] }

    var body: some View {
        Section {
            if let words = exposedWords { exposedRow(words) }
            ForEach(list) { link in row(link) }
            Button { ui.form = .create } label: {
                Label(Strings.Files.createLink, systemImage: "link.badge.plus").foregroundStyle(FilesLook.text)
            }
            if let notice = ui.notice { Text(notice).font(.footnote).foregroundStyle(FilesLook.muted) }
        } header: {
            FilesHeader(Strings.Files.linksTitle)
        } footer: {
            FilesText(Strings.Files.linksNote).accessibilityLabel(Strings.Files.linksNote)
        }
        .listRowBackground(FilesLook.surface)
        .task(id: share) { await shares.loadLinks(share) }
    }

    /// Someone who no longer manages could read an address: said once above the list; each such row offers a reissue.
    private var exposedWords: (String, String)? {
        guard list.contains(where: \.isExposed) else { return nil }
        let gone = shares.exposedBy(share)
        switch gone.count {
        case 0: return (Strings.Files.linkExposedSomeone, Strings.Files.linkExposedNote)
        case 1: return (Strings.Files.linkExposedOne(FilesShareText.name(shares, gone[0])), Strings.Files.linkExposedOneNote(FilesShareText.name(shares, gone[0])))
        default: return (Strings.Files.linkExposedMany(FilesShareText.name(shares, gone[0]), gone.count - 1), Strings.Files.linkExposedManyNote)
        }
    }

    /// A text cut after each sentence's full stop, the stop kept.
    static func sentences(_ text: String) -> [String] {
        text.components(separatedBy: ". ").enumerated().map { index, part in
            index < text.components(separatedBy: ". ").count - 1 ? part + "." : part
        }
    }

    /// The attention row of «Файлы»: the orange mark, a short title, the sentences under it.
    private func exposedRow(_ words: (String, String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FilesStateMark(state: "attention", side: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            VStack(alignment: .leading, spacing: 2) {
                Text(words.0).font(.subheadline.weight(.semibold))
                // Sentence by sentence: one long text of four lines was laid out narrower than drawn here and lost
                // its last line.
                ForEach(Array(Self.sentences(words.1).enumerated()), id: \.offset) { _, sentence in
                    FilesWholeWords(text: sentence)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// The address and its risk on full width; the row's one action under them, as an access request's (the phone is
    /// too narrow for both side by side); revoking behind «…».
    private func row(_ link: FilesPublicLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "link").font(.subheadline.weight(.medium))
                    .foregroundStyle(link.expired ? FilesLook.muted : FilesLook.text)
                    .frame(width: 32, height: 32).background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.shortAddress(link.url)).foregroundStyle(link.expired ? FilesLook.muted : FilesLook.text)
                        .lineLimit(1).truncationMode(.middle)
                    Text(Self.line(link)).font(.footnote).foregroundStyle(FilesLook.muted).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    // An expired link only goes away; a live one is revoked, which asks first.
                    if link.expired {
                        Button(Strings.Files.deleteLink, role: .destructive) { Task { await ui.revoke(shares, share, link) } }
                    } else {
                        Button(Strings.Files.revokeLink, role: .destructive) { ui.revoking = link }
                    }
                } label: {
                    // 44 pt to touch, drawn in the address's 32 pt: the row keeps its height.
                    Image(systemName: "ellipsis").foregroundStyle(FilesLook.muted).frame(width: 44, height: 44).contentShape(Rectangle())
                        .padding(.vertical, -6)
                }
                .accessibilityLabel(Strings.Files.more)
            }
            if link.isExposed {
                Button(Strings.Files.reissueLink) { ui.form = .reissue(link) }
                    .filesButton().font(.subheadline.weight(.medium)).padding(.leading, 44)
            } else if !link.expired {
                Button { ui.copy(link) } label: {
                    if ui.copied == link.id { Label(Strings.Files.copied, systemImage: "checkmark") } else { FilesText(Strings.Files.copyLink) }
                }
                .filesButton().font(.subheadline.weight(.medium)).padding(.leading, 44)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    /// «drive.zeyt.org/s/…»: the secret after # never shows (it is copied whole).
    static func shortAddress(_ url: String) -> String {
        guard let parts = URLComponents(string: url) else { return url }
        return (parts.host ?? "") + parts.path
    }

    /// The risk in words: «без пароля · без срока» as plainly as «с паролем · до 10 дек.»; downloads once there are any.
    static func line(_ link: FilesPublicLink) -> String {
        let date = link.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)).formatted(.dateTime.day().month(.abbreviated).locale(AppLanguage.locale)) }
        if link.expired { return date.map { Strings.Files.linkExpiredOn($0) } ?? Strings.Files.linkExpired }
        return [link.password ? Strings.Files.linkWithPassword : Strings.Files.linkNoPassword,
                date.map { Strings.Files.linkUntil($0) } ?? Strings.Files.linkNoTerm,
                // A number never wraps away from its word.
                link.downloads > 0 ? Strings.Files.linkDownloads(Int(link.downloads)).replacingOccurrences(of: " ", with: "\u{00A0}") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// What the links block shows over itself, kept by the people's sheet: the form, the revoke question, «Скопировано».
@MainActor final class FilesLinksUI: ObservableObject {
    @Published var form: FilesLinkForm.Purpose?
    @Published var revoking: FilesPublicLink?
    @Published var copied: String?
    @Published var notice: String?

    func copy(_ link: FilesPublicLink) {
        UIPasteboard.general.string = link.url
        copied = link.id
        UIAccessibility.post(notification: .announcement, argument: Strings.Files.copied)
        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); if copied == link.id { copied = nil } }
    }

    func revoke(_ shares: FilesShareStore, _ share: String, _ link: FilesPublicLink) async {
        shares.clearNotice()
        let done = await shares.revokeLink(share, link)
        // No answer in time: the capsule says the result is not known, never «не получилось» beside it.
        notice = done || shares.notice == .unanswered ? nil : Strings.Files.actionFailed
    }
}

extension View {
    /// The links block's form and question, on the people's sheet itself.
    func filesLinkSheets(_ ui: FilesLinksUI, shares: FilesShareStore, share: String?) -> some View {
        sheet(item: Binding(get: { ui.form }, set: { ui.form = $0 })) { purpose in
            FilesLinkForm(purpose: purpose) { password, days in
                guard let share else { return nil }
                shares.clearNotice()
                let made: FilesPublicLink?
                switch purpose {
                case .create: made = await shares.createLink(share, password: password, days: days)
                case .reissue(let link): made = await shares.reissueLink(share, link, password: password)
                }
                // No answer in time: the link may be made, and a second «Создать» would make another — the form goes,
                // the capsule says the result is not known, and the list read again shows it.
                if made == nil, shares.notice == .unanswered { ui.form = nil }
                return made
            } done: { made in
                ui.form = nil
                ui.copy(made)
            }
        }
        .alert(Strings.Files.revokeLinkQuestion, isPresented: Binding(get: { ui.revoking != nil }, set: { if !$0 { ui.revoking = nil } }),
               presenting: ui.revoking) { link in
            Button(Strings.Files.revokeLink, role: .destructive) { if let share { Task { await ui.revoke(shares, share, link) } } }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { _ in FilesText(Strings.Files.revokeLinkNote) }
    }
}

/// «Получить ссылку…» and «Перевыпустить…»: the term (a reissue keeps it) and an optional password, «Создать» the one
/// main action. A typed password is not lost to a swipe.
struct FilesLinkForm: View {
    enum Purpose: Identifiable {
        case create
        case reissue(FilesPublicLink)
        var id: String { if case .reissue(let link) = self { return link.id }; return "" }
    }

    let purpose: Purpose
    let make: (_ password: String, _ days: Int?) async -> FilesPublicLink?
    let done: (FilesPublicLink) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var days: Int? = 7
    @State private var password = ""
    @State private var busy = false
    @State private var failed = false
    @State private var height: CGFloat = 280

    private var reissuing: Bool { if case .reissue = purpose { return true }; return false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !reissuing {
                        VStack(alignment: .leading, spacing: 8) {
                            FilesHeader(Strings.Files.linkTerm).padding(.horizontal, 16)
                            Picker(Strings.Files.linkTerm, selection: $days) {
                                FilesText(Strings.Files.linkTerm1).tag(Int?.some(1))
                                FilesText(Strings.Files.linkTerm7).tag(Int?.some(7))
                                FilesText(Strings.Files.linkTerm30).tag(Int?.some(30))
                                FilesText(Strings.Files.linkTermNone).tag(Int?.none)
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField(Strings.Files.linkPassword, text: $password).textContentType(.newPassword)
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .background(FilesLook.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Group {
                            Text(reissuing ? Strings.Files.reissueNote : Strings.Files.linksNote).foregroundColor(FilesLook.muted)
                            if failed { FilesText(Strings.Files.actionFailed).foregroundColor(FilesLook.text) }
                        }
                        .font(.footnote).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
                // The sheet is as tall as what it holds: no empty half screen under the note.
                .background(GeometryReader { proxy in Color.clear.preference(key: FilesFormHeight.self, value: proxy.size.height) })
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(FilesLook.background.ignoresSafeArea())
            .navigationTitle(reissuing ? Strings.Files.reissueTitle : Strings.Files.linkNew)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The system sheets' glass ✕, and a short title beside the action's button.
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.primary)
                        .accessibilityLabel(Strings.Common.cancel).disabled(busy)
                }
                ToolbarItem(placement: .principal) {
                    Text(reissuing ? Strings.Files.reissueTitle : Strings.Files.linkNew).font(.headline)
                        .lineLimit(2).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { FilesRing(side: 20) } else {
                        // The button names the action, which cannot be undone (the old address stops opening).
                        CommitButton(reissuing ? Strings.Files.reissueMake : Strings.Files.linkMake) { Task { await submit() } }
                    }
                }
            }
        }
        .onPreferenceChange(FilesFormHeight.self) { height = $0 }
        // The bar above the content; a height past the screen is cut by the system, and the content scrolls.
        .presentationDetents([.height(height + 64)])
        .interactiveDismissDisabled(busy || !password.isEmpty)
    }

    private func submit() async {
        // A second tap before the ring takes the button's place would make a second link.
        guard !busy else { return }
        busy = true; failed = false
        let made = await make(password, days)
        busy = false
        guard let made else { failed = true; return }
        done(made)
    }
}

private struct FilesFormHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A footnote whose words are never cut with a hyphen («переста-нет»): iOS 26 hyphenates Russian in Text and in a label
/// whatever the paragraph style says, so a word joiner (U+2060, unseen and unread) sits between the letters of each word.
/// A button of «Файлы»: the row's capsule; on the accessibility sizes a rounded rectangle at the card's width — a capsule
/// of two lines looks broken.
extension View {
    func filesButton(prominent: Bool = false) -> some View { modifier(FilesButtonShape(prominent: prominent)) }
}
struct FilesButtonShape: ViewModifier {
    let prominent: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            if #available(iOS 26.0, *) {
                content.rowButton(prominent: prominent, shape: .roundedRectangle(radius: 14)).buttonSizing(.flexible).frame(maxWidth: .infinity)
            } else {
                content.rowButton(prominent: prominent, shape: .roundedRectangle(radius: 14))
            }
        } else {
            content.rowButton(prominent: prominent)
        }
    }
}

/// A line of «Файлы» in whole words — a section's title or note, an empty state, a row's name: iOS hyphenates Russian
/// on the largest sizes («вер-нуть», «Бюд-жет») and no paragraph style stops it. VoiceOver reads the text as written.
func FilesText(_ text: String) -> Text { Text(FilesWholeWords.joined(text)) }
/// A file's name for a row: whole words, a break allowed before the extension.
func FilesName(_ name: String) -> Text { Text(FilesWholeWords.name(name)) }

struct FilesWholeWords: View {
    let text: String

    var body: some View {
        Text(Self.joined(text)).font(.footnote).foregroundStyle(FilesLook.muted).fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }

    /// A file's name in whole words, with a break allowed before its extension and nowhere else in a word: on the
    /// largest sizes «ноябрь.docx» is wider than the line, and without it iOS cuts the word with a hyphen.
    static func name(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, ext.count < name.count - 1 else { return joined(name) }
        return joined(String(name.dropLast(ext.count + 1))) + "\u{200B}." + joined(ext)
    }

    static func joined(_ text: String) -> String {
        var out = ""
        var previous: Character?
        for character in text {
            // Within a word: letters, and a letter or digit with its punctuation — «ноябрь.docx» never breaks at the dot.
            if let previous, !previous.isWhitespace, !character.isWhitespace,
               previous.isLetter || previous.isNumber || character.isLetter || character.isNumber { out.append("\u{2060}") }
            out.append(character)
            previous = character
        }
        return out
    }
}

/// The warning before a link for people without Zeyt goes to a chat without end-to-end encryption (files-parity D4) on
/// the accessibility sizes: the system alert breaks its buttons there and lets them run past its edge, so the same choice — the same words, the same order — on a sheet that scrolls. Whole words only, as
/// the links' notes; full-width rounded buttons, since a capsule of two lines looks broken.
struct FilesLinkWarningSheet: View {
    /// nil when «Совместная работа» to this folder is not mine to give (not «Управление»): no button, as on the Mac.
    let collaborate: (() -> Void)?
    let sendAnyway: () -> Void
    let cancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(FilesWholeWords.joined(Strings.Files.linkInChatTitle)).font(.title2.weight(.bold)).foregroundStyle(FilesLook.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Strings.Files.linkInChatTitle).accessibilityAddTraits(.isHeader)
                Text(FilesWholeWords.joined(Strings.Files.linkInChatNote)).font(.body).foregroundStyle(FilesLook.muted)
                    .fixedSize(horizontal: false, vertical: true).accessibilityLabel(Strings.Files.linkInChatNote)
                VStack(spacing: 12) {
                    if let collaborate {
                        Button(action: collaborate) { label(Strings.Files.collaborateInstead) }
                            .rowButton(prominent: true, shape: .roundedRectangle(radius: 14))
                    }
                    Button(action: sendAnyway) { label(Strings.Files.sendAnyway) }
                        .rowButton(shape: .roundedRectangle(radius: 14)).foregroundStyle(FilesLook.text)
                    Button(action: cancel) { label(Strings.Common.cancel) }
                        .buttonStyle(.borderless).foregroundStyle(FilesLook.text)
                }
                .padding(.top, 8)
            }
            .padding(20)
        }
        .background(FilesLook.background)
    }

    private func label(_ title: String) -> some View {
        Text(FilesWholeWords.joined(title)).font(.body.weight(.semibold)).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityLabel(title)
    }
}
