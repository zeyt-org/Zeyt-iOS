import Foundation

/// What an editor says when a check refused something or the network failed: eight phrases, each
/// says what happened, whether the text is safe and what can be done. The code goes to the device's log, not to the
/// screen. Shared by the iPhone and the Mac; the place and the look are theirs.
public struct DocProblem: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        /// A quiet line under the header; the document moves down by its height.
        case line
        /// Instead of the document: the bird, a title, the detail, one main button.
        case screen
    }

    public enum Action: Equatable, Sendable {
        case retry, saveCopy, signIn, updateApp, reopen, openCopy, finishMoving, finishSharing
        /// : «Вернуть папку» — the earlier folder back from the bin (`restoreFolder`), or the
        /// shared folder back into «Файлы» (`addFolderBack`).
        case restoreFolder, addFolderBack
        public var title: String {
            switch self {
            case .restoreFolder: return Strings.DocsTrashed.restoreFolder
            case .addFolderBack: return Strings.DocsMove.addFolderBackAction
            case .openCopy: return Strings.DocsMove.openCopy
            case .finishMoving: return Strings.DocsMove.finishMoving
            case .finishSharing: return Strings.DocsMove.finishSharing
            case .retry: return Strings.Common.retry
            case .saveCopy: return Strings.DocsProblem.saveCopy
            case .signIn: return Strings.DocsProblem.signIn
            case .updateApp: return Strings.DocsProblem.updateAction
            case .reopen: return Strings.DocsProblem.reopen
            }
        }
    }

    /// 1–8 of the design notes (for logs and tests).
    public var phrase: Int
    public var title: String
    /// The sheet «Подробнее».
    public var detail: String
    public var place: Place
    public var action: Action?
    /// The lock of: only where signatures are the matter (phrases 1 and 2).
    public var lock: Bool
    /// Under the document's name: «Не сохраняется» (phrase 6).
    public var header: String?
    /// «Нужно решение»: only when the person must decide (save a copy, sign in).
    public var needsDecision: Bool { action == .saveCopy || action == .signIn }
    /// Seconds after the event before the line shows (nothing flashes): 2, and 10 for phrase 3.
    public var delay: TimeInterval
    /// Phrase 5 goes away by itself.
    public var fades: Bool
    /// The line's ✕: false for a state that lasts while the document is open.
    public var closes: Bool = true

    /// The device's words of the design notes, always after «на» («этом Mac»): texts never put it in another case.
    public struct Device: Sendable {
        public var on: String
        public init(on: String) { self.on = on }
        public static var mac: Device { Device(on: Strings.DocsProblem.onMac) }
        public static var iPhone: Device { Device(on: Strings.DocsProblem.onIphone) }
    }

    /// The header's words without a network: not a refusal.
    public static func offline(_ device: Device) -> String { Strings.DocsProblem.offline(device.on) }

    // MARK: From the core's notices (DocNotice)

    /// Whose edit a notice is about: the account's name when the signature checked; nil for `Malformed`,
    /// `UnknownDevice`, `BadSignature`, `DeviceConflict` — then nobody is named.
    public static func from(_ notice: DocNotice, author: String?, serverTime: Date?, snapshotDate: Date?, comment: Bool = false,
                            device: Device) -> DocProblem? {
        let time = serverTime.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "—"
        switch notice {
        case .editsFailedCheck, .commentFailedCheck:
            let isComment = comment || notice == .commentFailedCheck
            let detail: String
            switch (isComment, author) {
            case (false, let name?): detail = Strings.DocsProblem.editNamed(name, time)
            case (false, nil): detail = Strings.DocsProblem.editUnknown
            case (true, let name?): detail = Strings.DocsProblem.commentNamed(name, time)
            case (true, nil): detail = Strings.DocsProblem.commentUnknown
            }
            return DocProblem(phrase: 1, title: Strings.DocsProblem.editsHidden, detail: detail, place: .line, action: nil, lock: true,
                              header: nil, delay: 2, fades: false)
        case .twoEditsHidden:
            let name = author ?? "—"
            return DocProblem(phrase: 2, title: Strings.DocsProblem.someHidden(name), detail: Strings.DocsProblem.someHiddenDetail(name),
                              place: .line, action: nil, lock: true, header: nil, delay: 2, fades: false)
        case .waiting:
            // Silent; only when it lasts 10 s (the editor's clock).
            return DocProblem(phrase: 3, title: Strings.DocsProblem.maybeMissing, detail: Strings.DocsProblem.maybeMissingDetail,
                              place: .line, action: .retry, lock: false, header: nil, delay: 10, fades: false)
        case .serverOldVersion:
            return DocProblem(phrase: 4, title: Strings.DocsProblem.olderVersion, detail: Strings.DocsProblem.olderVersionDetail(device.on),
                              place: .line, action: nil, lock: false, header: nil, delay: 2, fades: false)
        case .snapshotNotUsed:
            let date = snapshotDate.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "—"
            return DocProblem(phrase: 5, title: Strings.DocsProblem.checkedVersion, detail: Strings.DocsProblem.checkedVersionDetail(date),
                              place: .line, action: nil, lock: false, header: nil, delay: 2, fades: true)
        case .documentNotFile:
            return notFile(device)
        case .updateApp:
            // A record of a newer format (DocRefusalCode.newerFormat): phrase 8, the document read only.
            return updateApp
        case .nothing:
            return nil
        }
    }

    public static func notFile(_ device: Device) -> DocProblem {
        DocProblem(phrase: 7, title: Strings.DocsProblem.notFile, detail: Strings.DocsProblem.notFileDetail(device.on),
                   place: .screen, action: .saveCopy, lock: false, header: nil, delay: 0, fades: false)
    }

    /// past the model's limit the document opens read only; the line has no action and no ✕.
    public static var tooLargeToEdit: DocProblem {
        DocProblem(phrase: 9, title: Strings.Docs.tooLargeToEdit, detail: Strings.Docs.tooLargeToEdit, place: .line, action: nil,
                   lock: false, header: nil, delay: 0, fades: false, closes: false)
    }

    /// edits that did not get into the moved document are in a copy beside it.
    /// `between`: a move between folders (and an unknown kind), not a folder made shared.
    public static func offlineCopy(copy: String, between: Bool) -> DocProblem {
        let text = between ? Strings.DocsMove.editsCopyMoved(copy) : Strings.DocsMove.editsCopyShared(copy)
        return DocProblem(phrase: 10, title: text, detail: text, place: .line, action: .openCopy, lock: false, header: nil,
                          delay: 0, fades: false)
    }

    /// the move stands longer than a day — «Кто начал: {имя}» when known; for one with «Правка» at the
    /// old place, «Закончить перемещение» / «Закончить подготовку»: this device finishes it (`docMoveTakeOver`), after
    /// a confirmation. Without the right: the line alone.
    public static func moveStuck(between: Bool, by name: String?, canFinish: Bool) -> DocProblem {
        let text: String
        switch (between, name) {
        case (true, let name?): text = Strings.DocsMove.stuckMovingBy(name)
        case (true, nil): text = Strings.DocsMove.stuckMoving
        case (false, let name?): text = Strings.DocsMove.stuckSharingBy(name)
        case (false, nil): text = Strings.DocsMove.stuckSharing
        }
        return DocProblem(phrase: 11, title: text, detail: text, place: .line,
                          action: canFinish ? (between ? .finishMoving : .finishSharing) : nil, lock: false, header: nil,
                          delay: 0, fades: false, closes: false)
    }

    /// a move that cannot be finished from here — the earlier shared folder in the bin, taken
    /// out of «Файлы» or gone. The line stays while it is so (no ✕); «Вернуть папку» where there is a way back.
    public static func moveBlocked(_ text: String, action: Action? = nil) -> DocProblem {
        DocProblem(phrase: 12, title: text, detail: text, place: .line, action: action, lock: false, header: nil,
                   delay: 0, fades: false, closes: false)
    }

    /// removed from the document while some edits were not sent — the text stays, read only, and the line
    /// offers «Сохранить копию»; after the copy or ✕ the screen is «Нет доступа».
    public static var accessRemovedUnsaved: DocProblem {
        DocProblem(phrase: 6, title: Strings.Docs.accessRemovedUnsaved, detail: Strings.Docs.accessRemovedUnsaved, place: .line,
                   action: .saveCopy, lock: false, header: nil, delay: 0, fades: false)
    }

    public static var updateApp: DocProblem {
        DocProblem(phrase: 8, title: Strings.DocsProblem.updateApp, detail: Strings.DocsProblem.updateAppDetail,
                   place: .screen, action: .updateApp, lock: false, header: nil, delay: 0, fades: false)
    }

    // MARK: From the network client

    public enum Network: Equatable, Sendable {
        case offline, auth, forbidden, epochChanged, tooLarge, rateLimited, server
        /// `staleKeyOrRotate`: the device encrypts the change for the new epoch and sends it again, silently.
        case refusedRecord(staleKeyOrRotate: Bool)
        case unsupportedVersion
    }

    /// nil: silent (offline is the header's, not a problem; rate limits and new keys are handled by the client;
    /// `server` is silent for its first minute — the client calls again with `lasting`).
    public static func from(_ network: Network, lasting: TimeInterval = 0, device: Device) -> DocProblem? {
        func notSaved(_ reason: String, _ action: Action?) -> DocProblem {
            DocProblem(phrase: 6, title: Strings.DocsProblem.notSaved, detail: reason, place: .line, action: action, lock: false,
                       header: Strings.DocsProblem.notSaving, delay: 2, fades: false)
        }
        switch network {
        case .offline, .epochChanged, .rateLimited: return nil
        case .refusedRecord(true): return nil
        case .auth: return notSaved(Strings.DocsProblem.reasonAuth(device.on), .signIn)
        case .forbidden:
            // the role lowered with an edit unsent — the header says the role («Только просмотр»), the line
            // why nothing is saved: «Изменения не сохраняются: вам оставили только просмотр» beside «Сохранить копию».
            return DocProblem(phrase: 6, title: Strings.DocsProblem.notSaved, detail: Strings.Docs.viewOnlyNow, place: .line,
                              action: .saveCopy, lock: false, header: nil, delay: 2, fades: false)
        case .tooLarge: return notSaved(Strings.DocsProblem.reasonTooLarge, nil)
        case .server: return lasting >= 60 ? notSaved(Strings.DocsProblem.reasonServer(device.on), .retry) : nil
        case .refusedRecord(false): return notSaved(Strings.DocsProblem.reasonRefused(device.on), .saveCopy)
        case .unsupportedVersion: return updateApp
        }
    }
}

/// The document's palette (approved 03.12): each `DocColor` for text and for highlight, light and
/// dark. The light values go to `.docx` and PDF. Screens never write these: they take the platform's token built from
/// them (Mac `DocStyler.color`, iPhone the same). Text ≥ 4.5:1 on the background, text on a highlight ≥ 7:1.
public enum DocPalette {
    public struct Pair: Equatable, Sendable { public let light: UInt32; public let dark: UInt32 }

    public static func text(_ color: DocColor) -> Pair {
        switch color {
        case .gray: return Pair(light: 0x686868, dark: 0xA3A3A3)
        case .brown: return Pair(light: 0x8A5A3C, dark: 0xC9A086)
        case .orange: return Pair(light: 0xA74E00, dark: 0xF39B6A)
        case .yellow: return Pair(light: 0x8B6800, dark: 0xF0C063)
        case .green: return Pair(light: 0x2C7830, dark: 0x9FD27F)
        case .blue: return Pair(light: 0x1D69A9, dark: 0x8DB2FF)
        case .purple: return Pair(light: 0x7B4BA8, dark: 0xBFA2EC)
        case .pink: return Pair(light: 0xAB3875, dark: 0xE19BD6)
        case .red: return Pair(light: 0xBA2626, dark: 0xFF8A80)
        }
    }

    public static func highlight(_ color: DocColor) -> Pair {
        switch color {
        case .gray: return Pair(light: 0xE8E8E8, dark: 0x3A3A3A)
        case .brown: return Pair(light: 0xEFE3DA, dark: 0x4A3426)
        case .orange: return Pair(light: 0xFDE2C8, dark: 0x5A3218)
        case .yellow: return Pair(light: 0xFFF2A8, dark: 0x5A4A10)
        case .green: return Pair(light: 0xD7F0D2, dark: 0x25442A)
        case .blue: return Pair(light: 0xD3E8F8, dark: 0x1E3A5C)
        case .purple: return Pair(light: 0xE6DAF3, dark: 0x3D2C57)
        case .pink: return Pair(light: 0xF8D9E9, dark: 0x4F2440)
        case .red: return Pair(light: 0xFAD4D4, dark: 0x5C2222)
        }
    }
}

/// the design notes (rule 2dc113323): once access to an open document is gone, the window keeps its text and the comments
/// already here, but shows no one live — no faces, no carets or selections of the others — and offers no «Поделиться».
public enum DocRemoved {
    /// The co-authors the window may show.
    public static func people(_ coauthors: [DocCoauthor], removed: Bool) -> [DocCoauthor] { removed ? [] : coauthors }
    /// Whether «Поделиться» is in the menu.
    public static func offersShare(removed: Bool) -> Bool { !removed }
}
