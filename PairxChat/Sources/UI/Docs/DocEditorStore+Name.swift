import CryptoKit
import Foundation

/// A document's name from its first line (as Google Docs and Notes): the header shows the first
/// line at once; the node in «Файлы» is renamed through the storage's own «Переименовать» 2 s after typing stops and when
/// the document closes — only while the node still has the default name («Новый документ», «Новый документ 2») or the
/// last name given so. Renaming by hand stops it for good: the node's name is then neither.
extension DocEditorStore {
    /// The first non-empty line, at most 80 characters (Core's, the same on every platform).
    static func titleCandidate(_ text: String) -> String? { DocNetDocument.titleCandidate(text) }

    /// «Новый документ» or «Новый документ N»: what «＋ → Документ» names a node.
    static func isDefaultName(_ name: String) -> Bool {
        let base = Strings.Docs.newDocument
        guard name.hasPrefix(base) else { return name.isEmpty }
        let rest = name.dropFirst(base.count)
        return rest.isEmpty || (rest.first == " " && !rest.dropFirst().isEmpty && rest.dropFirst().allSatisfy(\.isNumber))
    }

    func startNaming() {
        guard !preview, role.edits else { return }
        let docId = request.docId
        autoNaming = Self.isDefaultName(nodeName) || Self.autoNames?()?.gave(nodeName, doc: docId) == true
        textChanged()
    }

    /// The text changed (the editor tells): the header follows the first line now, the node 2 s after typing stops.
    func textChanged() {
        noteTaskLists()
        guard autoNaming else { return }
        let candidate = Self.titleCandidate(firstLines())
        // The line «Файлы» already named the node by: the name it got there («План (2)»), not the line.
        let shown = candidate.map { $0 == askedName ? nodeName : $0 } ?? (nodeName.isEmpty ? Strings.Docs.newDocument : nodeName)
        if name != shown { name = shown }
        renameTimer?.invalidate()
        renameTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitName() }
        }
    }

    /// The node takes the first line's name (after the pause, or on closing). «Файлы» answer with the name it got — a
    /// number added when the folder has the name («План (2)», as Dropbox) — and the header shows it; nil (the node not
    /// in their list yet, a failure) leaves the name as it was, and the next pause asks again.
    func commitName() {
        renameTimer?.invalidate()
        renameTimer = nil
        guard autoNaming, let onRename, let candidate = Self.titleCandidate(firstLines()), candidate != askedName,
              candidate != nodeName else { return }
        Task { @MainActor in
            guard let got = await onRename(candidate) else { return }
            askedName = candidate
            nodeName = got
            Self.autoNames?()?.save(got, doc: request.docId)
            if Self.titleCandidate(firstLines()) == candidate { name = got }
        }
    }

    /// «Переименовать» in the header: the person's name stays, the first line no longer names the document.
    func renamedByHand(_ newName: String) {
        autoNaming = false
        renameTimer?.invalidate()
        renameTimer = nil
        name = newName
        nodeName = newName
        Self.autoNames?()?.forget(doc: request.docId)
    }

    /// The start of the text, enough for the first non-empty line (a long document is not read whole per keystroke).
    private func firstLines() -> String {
        let end = min(model.lengthUtf16(), 2048)
        return ((try? model.runsIn(from: 0, to: end)) ?? []).map(\.text).joined()
    }
}

/// The last names an account's documents took from their first line, by document: only their SHA-256, in the account's
/// own folder (wiped with it at sign-out) — enough to tell «the node still has the name we gave it» from a person's.
final class DocAutoNames {
    private let file: URL
    private var names: [String: String]

    init(folder: URL) {
        file = folder.appendingPathComponent("autonames.plist")
        names = (try? PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
    }

    private static func digest(_ name: String) -> String { SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined() }
    func gave(_ name: String, doc: String) -> Bool { names[doc.lowercased()] == Self.digest(name) }
    func save(_ name: String, doc: String) { names[doc.lowercased()] = Self.digest(name); write() }
    func forget(doc: String) { if names.removeValue(forKey: doc.lowercased()) != nil { write() } }
    private func write() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(names).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
