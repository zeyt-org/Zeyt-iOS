import Foundation

/// The documents whose nodes «Файлы» on this iPhone moved to another volume (a folder made shared with them inside, a
/// move between volumes): their streams follow (net/README §4б), as the Mac's DocMovesMac.
/// The extension keeps the list «документы перенесены» (XPC `docsMoved`) until Docs confirms each after the commit
/// (`docMoveDone`); this reads it with DocFlush's triggers — sign-in, the app back, the network back, the storage's
/// background refresh — and moves them one at a time. A move that fails is tried at the next pass.
@MainActor enum DocMoves {
    /// Posted after a move is committed here: `object` is `(docId, from, to)`; a screen of that document at its old
    /// place opens it at the new one.
    static let movedHere = Notification.Name("org.zeyt.docs.movedHere")

    private static var running = false

    /// A move this iPhone cannot finish because the earlier folder is not in «Файлы»: why
    /// (the storage's `removedFolder`) — in the bin, taken out of «Файлы», or gone — by document. Posted as
    /// `blockedHere` (`object` the docId) when it changes.
    struct Blocked: Equatable {
        enum Gone: String { case bin, left, removed }
        let gone: Gone
        /// The folder's name: the storage's, or «Файлы»'s for a shared one; nil — not known here (no stand-in name).
        let name: String?
        let seq: UInt64
        let share: String?
        let fromVolume: String
        let fromNode: Data
        /// The line's words and its action: none for one gone (only a new invitation brings it back).
        var problem: DocProblem {
            // UX 191b9e1eb: with no name known, the «прежней папки» words (the storage names the bin's and left's).
            guard let name else { return .moveBlocked(Strings.DocsMove.folderGoneRemovedUnnamed) }
            switch gone {
            case .bin: return .moveBlocked(Strings.DocsMove.folderGoneBin(name), action: .restoreFolder)
            case .left: return .moveBlocked(Strings.DocsMove.folderGoneLeft(name), action: share == nil ? nil : .addFolderBack)
            case .removed: return .moveBlocked(Strings.DocsMove.folderGoneRemoved(name))
            }
        }
    }
    private(set) static var blocked: [Data: Blocked] = [:]
    static let blockedHere = Notification.Name("org.zeyt.docs.moveBlockedHere")

    /// One pass over the list; `done` when it is over (the background refresh's step).
    static func run(done: (@MainActor () -> Void)? = nil) {
        guard !running, let store = DocAccount.current() as? DocFileStore else { done?(); return }
        running = true
        Task { @MainActor in
            defer { running = false; done?() }
            let data: Data? = await FilesConnection.shared.ask(nil) { proxy, reply in proxy.docsMoved(reply: reply) }
            guard let moved = data.flatMap({ try? JSONDecoder().decode([FilesDocMoved].self, from: $0) }), !moved.isEmpty else { return }
            let carried = Carried(store: store)
            for one in moved {
                guard let from = DocEditorStore.bytes(one.fromVolume), let to = DocEditorStore.bytes(one.toVolume) else { continue }
                let event = DocMoveEvent(docId: one.docId, fromVolume: from, toVolume: to, node: one.node)
                let result = await Task.detached(priority: .utility) { () -> Result<DocMoved, Error> in
                    Result {
                        try DocNetMove.run(event, drive: DocDriveFiles(), store: carried.store) { docId in
                            // After the commit only: the storage takes it off the list.
                            Task { @MainActor in _ = await FilesConnection.shared.ask(false) { proxy, reply in proxy.docMoveDone(docId: docId, reply: reply) } }
                        }
                    }
                }.value
                if case .success = result, blocked.removeValue(forKey: one.docId) != nil {
                    NotificationCenter.default.post(name: blockedHere, object: one.docId)
                }
                switch result {
                case .success(let done):
                    // What it left out the core keeps itself in the app's outbox (`movedNote`).
                    NotificationCenter.default.post(name: movedHere, object: (one.docId, from, to))
                    NSLog("docs: moved: head %llu, comments %u, versions %u, left out %u", done.head, done.comments, done.versions, done.versionsLeftOut)
                case .failure(let error):
                    // `moving` (another device at it) waits; anything else is tried again at the next pass — and the
                    // storage says whether the earlier folder is missing here (then the person is asked for it).
                    NSLog("docs: moving: %@", String(describing: error))
                    await lookForFolder(one)
                }
            }
        }
    }

    /// Why the earlier folder of a move that failed is not here (the storage's `removedFolder` on the move's earlier node).
    private static func lookForFolder(_ one: FilesDocMoved) async {
        let volume = one.fromVolume.lowercased(), node = one.fromNode.isEmpty ? one.node : one.fromNode
        typealias Found = (state: String, name: String?, seq: UInt64, share: String?)
        let found: Found? = await FilesConnection.shared.ask(nil) { proxy, reply in
            proxy.removedFolder(volume: volume, node: node) { state, name, seq, share, answer in
                reply(answer == FilesDocAnswer.done ? (state, name, seq, share) : nil)
            }
        }
        let next = found.flatMap { found -> Blocked? in
            guard let gone = Blocked.Gone(rawValue: found.state) else { return nil }
            let name = found.name ?? DocEditorStore.placeName?(volume.replacingOccurrences(of: "-", with: ""))
            return Blocked(gone: gone, name: name, seq: found.seq, share: found.share, fromVolume: volume, fromNode: node)
        }
        guard found != nil, blocked[one.docId] != next else { return }
        blocked[one.docId] = next
        NotificationCenter.default.post(name: blockedHere, object: one.docId)
    }

    /// «Вернуть папку»: from the bin by its removal, as the bin of «Файлы» brings it back (a shared folder's own bin for
    /// a shared one), or the shared folder back into «Файлы» (`rejoinShare`); then the move goes on. False when it did not.
    static func bringFolderBack(_ docId: Data) async -> Bool {
        guard let one = blocked[docId] else { return false }
        let done: Bool
        switch one.gone {
        case .bin:
            let shared = DocEditorStore.placeName?(one.fromVolume.replacingOccurrences(of: "-", with: "")) != nil
            let back: Int = await FilesConnection.shared.ask(-1) { proxy, reply in
                if shared { proxy.shareRestore(share: one.fromVolume, seq: one.seq, reply: reply) } else { proxy.restore(seq: one.seq, reply: reply) }
            }
            done = back > 0
        case .left:
            guard let share = one.share else { return false }
            let mount: String? = await FilesConnection.shared.ask(nil) { proxy, reply in proxy.rejoinShare(share) { mount, _ in reply(mount) } }
            done = mount != nil
        case .removed:
            done = false
        }
        guard done else { return false }
        blocked[docId] = nil
        NotificationCenter.default.post(name: blockedHere, object: docId)
        run()
        return true
    }

    /// «Закончить перемещение»: the storage confirms the move this iPhone finished (DocNetDocument.finishMove's `confirm`).
    nonisolated static func confirmed(_ docId: Data) {
        Task { @MainActor in _ = await FilesConnection.shared.ask(false) { proxy, reply in proxy.docMoveDone(docId: docId, reply: reply) } }
    }

    private struct Carried: @unchecked Sendable { let store: DocFileStore }
}
