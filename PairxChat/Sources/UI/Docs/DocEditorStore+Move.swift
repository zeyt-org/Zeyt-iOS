import Combine
import FileProvider
import Foundation

/// the document changes place (a move between folders, or its folder made shared): the old place reads only
/// while it goes, a move standing longer than a day says so and may be finished here, the old address opens the new
/// place, and edits a move left out go into a copy. The same as the Mac's DocNetWindow, in the iPhone's screen.
extension DocEditorStore {
    /// The name of a shared folder by its volume (hex) as «Файлы» know it; nil — the person's own files, or not known.
    nonisolated(unsafe) static var placeName: (@MainActor (String) -> String?)?
    /// The folder a moved document's shortcut lies in at its new place (`itemOf`), for the copy of p. 4 beside it.
    nonisolated(unsafe) static var parentAtNewPlace: (@MainActor (_ volume: String, _ docId: Data) async -> String?)?

    /// «Часть старых версий не перемещена: в папке «X» не хватило места»: the folder's name when this
    /// iPhone moved the document and some versions stayed behind — the core keeps it in the outbox at the move's commit
    /// (`movedNote`, by the new volume; it outlives a restart); nil otherwise. DEBUG `-docVersionsLeftOut`: the demo's.
    var versionsLeftOutFolder: String? {
        #if DEBUG
        if preview, ProcessInfo.processInfo.arguments.contains("-docVersionsLeftOut") { return "Команда" }
        #endif
        guard let net, let store = Self.localStore?() as? DocFileStore,
              let left = try? store.outbox.movedNote(volume: net.volume, docId: net.docId), left > 0 else { return nil }
        return Self.placeName?(net.volume.map { String(format: "%02x", $0) }.joined()) ?? Strings.Files.sharedFolder
    }

    /// Follows the document's move: the old place's state, the move's kind, the line after a day, and the move this
    /// iPhone committed in the background (DocMoves) — the screen then opens the new place at once.
    func watchMove(_ net: DocNetDocument) {
        // The old place reads only while the document goes (its words are under the name, no capsule).
        net.$moving.sink { [weak self] moving in
            guard let self else { return }
            self.moving = moving
            if moving { self.roleChanged(.view) } else if !net.readOnly, !self.role.edits, self.request.role.edits { self.roleChanged(self.request.role) }
        }.store(in: &netWatch)
        net.$moveKind.sink { [weak self] kind in self?.moveBetween = kind != .convert }.store(in: &netWatch)
        Publishers.CombineLatest(net.$moving, net.$movingSince).sink { [weak self] moving, _ in
            // After the values are set (the publisher fires before).
            Task { @MainActor [weak self] in self?.followMoveStands(moving) }
        }.store(in: &netWatch)
        if let blockedWatch { NotificationCenter.default.removeObserver(blockedWatch) }
        blockedWatch = NotificationCenter.default.addObserver(forName: DocMoves.blockedHere, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let docId = note.object as? Data, docId == self.net?.docId else { return }
                self.followBlocked()
            }
        }
        followBlocked()
        if let movedWatch { NotificationCenter.default.removeObserver(movedWatch) }
        movedWatch = NotificationCenter.default.addObserver(forName: DocMoves.movedHere, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let net = self.net, let (docId, from, to) = note.object as? (Data, Data, Data),
                      docId == net.docId, from == net.volume else { return }
                self.openMoved(to: to)
            }
        }
    }

    /// the move cannot go on until the earlier folder is back — the line says why, with
    /// «Вернуть папку» where there is a way back; «Он откроется сам…» goes while it is so.
    func followBlocked() {
        guard let docId = net?.docId else { return }
        folderBlocked = DocMoves.blocked[docId]
        if let blocked = folderBlocked { report(blocked.problem) } else if problem?.phrase == 12 { dismissProblem() }
    }

    /// «Вернуть папку»: the folder back, the line goes, the move goes on; from the bin the capsule says so.
    func bringFolderBack() {
        guard let blocked = folderBlocked else { return }
        Task { @MainActor [weak self] in
            var done = false
            #if DEBUG
            if self?.preview == true { done = true }
            #endif
            if !done, let docId = self?.net?.docId { done = await DocMoves.bringFolderBack(docId) }
            guard let self else { return }
            guard done else { self.report(blocked.problem); return }
            self.folderBlocked = nil
            if self.problem?.phrase == 12 { self.dismissProblem() }
            if blocked.gone == .bin, let name = blocked.name { self.say(.folderRestored(name), seconds: 3) }
        }
    }

    /// a move that stands longer than a day says so at the old place; one with «Правка» there may finish
    /// it. The line goes when the move does.
    func followMoveStands(_ moving: Bool) {
        guard let net else { return }
        moveStandsTimer?.invalidate()
        if moving, net.moveStands {
            moveTarget = net.moveTo.flatMap { to in Self.placeName?(to.map { String(format: "%02x", $0) }.joined()) }
            let canFinish = DocNetDocument.canFinishMoves && request.role.edits
            report(DocProblem.moveStuck(between: moveBetween, by: net.movingByName, canFinish: canFinish))
        } else if problem?.phrase == 11 {
            dismissProblem()
        }
        // Not standing yet: looked at again when it will be.
        if moving, !net.moveStands, let since = net.movingSince {
            let left = since.addingTimeInterval(DocNetDocument.moveStandsAfter).timeIntervalSinceNow + 1
            moveStandsTimer = Timer.scheduledTimer(withTimeInterval: max(left, 1), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { if let self { self.followMoveStands(self.net?.moving ?? false) } }
            }
        }
    }

    /// «Закончить» in the confirmation: «Документ перемещается…» while this iPhone finishes it; done — the document
    /// opens at its new place (the core's phase `moved`); refused — the line comes back with its button.
    func finishMove() {
        guard let net else { return }
        dismissProblem()
        loaded(.moving)
        Task { @MainActor [weak self] in
            let done = await net.finishMove(confirm: { DocMoves.confirmed($0) })
            guard let self, !done else { return }
            self.loaded(.ready)
            self.followMoveStands(net.moving)
        }
    }

    /// what this iPhone showed with its unsent edits becomes a copy beside the document at its new place,
    /// «{имя} (ваши правки)»; once the copy holds them the old queue goes, and the line with «Открыть копию» shows.
    func makeEditsCopy(_ seed: DocCopySeed, of old: DocNetDocument, at hex: String) {
        let name = Strings.DocsMove.editsCopyName(self.name)
        let between = moveBetween, docId = old.docId
        Task { @MainActor [weak self] in
            var parent = Self.placeName?(hex) != nil ? "s\(hex)/0-0" : NSFileProviderItemIdentifier.rootContainer.rawValue
            if let beside = await Self.parentAtNewPlace?(hex, docId) { parent = beside }
            let folder = parent
            guard let store = Self.localStore?(),
                  let made = await Task.detached(operation: { try? DocNetDocument.createCopy(drive: DocDriveFiles(), parent: folder, name: name) }).value
            else { NSLog("docs: the copy of the edits a move left out was not made"); return }
            let written = await DocNetDocument.writeCopy(drive: DocDriveFiles(), store: store, volume: made.volume, docId: made.docId,
                                                         seed: seed, device: .iPhone, picturesFrom: DocEditorStore.bytes(hex))
            guard written != .failed else { NSLog("docs: the copy of the edits a move left out was not written"); return }
            old.dropQueue()
            func uuid(_ id: Data) -> String { UUID(uuid: id.withUnsafeBytes { $0.load(as: uuid_t.self) }).uuidString.lowercased() }
            guard let self else { return }
            self.editsCopy = DocOpenRequest(volume: uuid(made.volume), node: uuid(made.node), docId: uuid(made.docId), name: name,
                                            role: .edit, preview: false, parent: folder)
            self.report(DocProblem.offlineCopy(copy: name, between: between))
        }
    }
}
