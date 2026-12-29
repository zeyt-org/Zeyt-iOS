import Foundation
import os

/// Who «@» offers in an account's document besides those here and those who wrote in it (as the Mac's
/// DocNetWindow.mentionable and Android): the people of its shared folder — the volume's members from the extension
/// (`docMembers`) — with access, then the person's contacts from the chats without it. Giving access is an invitation
/// to the whole shared folder (temporary); a personal document is never made shared from here.
@MainActor enum DocPeople {
    private static let log = Logger(subsystem: "org.zeyt.docs", category: "people")

    /// The folder's people (with access) and the contacts (without); never me.
    static func candidates(volume: Data, me: String?, names: (String) -> String?) async -> [DocMentionCandidate] {
        var out: [DocMentionCandidate] = []
        var seen: Set<String> = me.map { [$0] } ?? []
        let members = await Task.detached { (try? DocDriveFiles().members(volume: volume)) ?? [] }.value
        let shares = FilesPresentation.shared(preview: false).shares
        for account in members where seen.insert(account).inserted {
            let name = names(account) ?? shares.name(account) ?? Strings.Files.someone
            out.append(DocMentionCandidate(id: account, name: name, seed: DocNetDocument.seed(account), hasAccess: true))
        }
        for person in await shares.people("") where seen.insert(person.account).inserted {
            out.append(DocMentionCandidate(id: person.account, name: person.name, seed: DocNetDocument.seed(person.account), hasAccess: false))
        }
        return out
    }

    /// Where the document lies, for the sheet's words (temporary): a shared folder — access is given to all of
    /// it — or the person's own «Файлы», where one document cannot be given yet. Nil when «Файлы» could not say.
    static func place(volume: String, node: String) async -> DocAccessPlace? {
        guard let entry = await FilesForDocs.place(volume: volume, node: node, preview: false) else { return nil }
        let shares = FilesPresentation.shared(preview: false).shares
        await shares.reloadNow()
        switch await shares.place(ofEntry: entry) {
        case .share(let share)?: return .folder(share: share, name: shares.row(share).map(shares.title) ?? "")
        case .own?: return .personal
        case nil: return nil
        }
    }

    /// «Дать доступ к папке «X»»: each person is given access to the shared folder the document is in (the extension's
    /// `grantNode`, the contract of Docs). One who does not use «Файлы» yet is given it too, and it reaches them later.
    static func grant(volume: Data, node: Data, accounts: Set<String>, role: DocRole) async -> DocGrantOutcome {
        let role = role.edits ? "edit" : "view"
        var worst = DocGrantOutcome.done
        for account in accounts {
            let answer = await Task.detached { try? DocDriveFiles().grant(volume: volume, node: node, account: account, role: role) }.value
            switch answer {
            case let (_, why, code)? where code == FilesDocAnswer.done:
                if why == "not_set_up", worst == .done { worst = .waits }
            default:
                worst = .failed
                log.error("give access: \(answer.map { "\($0.answer) \($0.why ?? "-")" } ?? "no answer", privacy: .public)")
            }
        }
        await FilesPresentation.shared(preview: false).shares.reloadNow()
        return worst
    }
}

/// Where a document lies, as «Дать доступ» says it.
enum DocAccessPlace: Equatable, Sendable {
    case folder(share: String, name: String)
    case personal
}

/// What giving access came to: the mention goes either way. `waits`: given, and it reaches one who does not
/// use «Файлы» yet once they do — not a failure.
enum DocGrantOutcome: Equatable, Sendable { case done, waits, failed }
