import Foundation

/// A document whose node the storage moved to another volume (a folder made shared with it inside, a move between
/// volumes): its stream follows (net/README §4б). The same on the Mac and the iPhone; the
/// platform reads the storage's list «документы перенесены» (XPC `docsMoved`) at launch and when it changes, runs each
/// here off the main thread, and confirms each to the storage only after the commit (`confirm`).
public enum DocNetMove {
    /// How far one move is, for «Документ перемещается…»: steps done of all.
    public typealias Progress = @Sendable (_ done: UInt32, _ total: UInt32) -> Void

    /// Moves one document's stream: everything is sealed for the new volume and signed with its signer; the old stream
    /// turns read only first and answers `moved` after. Blocking — not on the main thread. Any error can be retried: the
    /// move goes on from what the new place has. Codes: `moving` (another device is at it), `moved` (done already —
    /// confirmed, nothing more), `forbidden` from the old volume's blob (the old shared folder is not in «Файлы» here).
    /// `confirm(docId)`: after the commit only — the storage takes the document off its list.
    public static func run(_ event: DocMoveEvent, drive: DocDrive, store: DocFileStore,
                           progress: @escaping Progress = { _, _ in }, confirm: @escaping @Sendable (Data) -> Void) throws -> DocMoved {
        try docMove(base: drive.driveBase(), token: drive.token(), event: event, author: drive.author(), outbox: store.outbox,
                    signer: drive.signer(volume: event.toVolume), keys: drive,
                    host: Host(drive: drive, progress: progress, confirm: confirm))
    }

    /// «Закончить перемещение»: this device finishes a move another one left standing — the stopped
    /// move is put aside, begun again here and carried to the end (`docMoveTakeOver`), with the new volume's signer.
    /// Repeatable; `forbidden` for «Правка» before the day is over.
    public static func takeOver(_ event: DocMoveEvent, drive: DocDrive, outbox: DocOutbox,
                                progress: @escaping Progress = { _, _ in }, confirm: @escaping @Sendable (Data) -> Void) throws -> DocMoved {
        try docMoveTakeOver(base: drive.driveBase(), token: drive.token(), event: event, author: drive.author(), outbox: outbox,
                            signer: drive.signer(volume: event.toVolume), keys: drive,
                            host: Host(drive: drive, progress: progress, confirm: confirm))
    }

    /// Opening a document whose place answers `movePending` (net/README §4б, 605b403d7): no device began the move — the
    /// storage's event may never have reached one — so this one moves it now by `docMove`'s rules, from what the server
    /// says. nil — the place is not pending (open it as usual); `moving` / `movingIn` — another device moves it (wait);
    /// `forbidden` — no «Правка» in both volumes (wait). Safe on every opening. Blocking — not on the main thread.
    public static func openPending(volume: Data, docId: Data, drive: DocDrive, outbox: DocOutbox,
                                   confirm: @escaping @Sendable (Data) -> Void) throws -> DocMoved? {
        try docOpenMovePending(base: drive.driveBase(), token: drive.token(), volume: volume, docId: docId, author: drive.author(),
                               outbox: outbox, signer: drive.signer(volume: volume), keys: drive,
                               host: Host(drive: drive, progress: { _, _ in }, confirm: confirm))
    }

    private final class Host: DocMoveHost, @unchecked Sendable {
        let drive: DocDrive
        let progressTo: Progress
        let confirmTo: @Sendable (Data) -> Void
        init(drive: DocDrive, progress: @escaping Progress, confirm: @escaping @Sendable (Data) -> Void) {
            self.drive = drive
            progressTo = progress
            confirmTo = confirm
        }

        func devices(volume: Data, docId: Data) throws -> [DocDevice] { try drive.devices(volume: volume, docId: docId) }
        func putBlob(volume: Data, container: Data) throws -> Data { try drive.putDocBlob(volume: volume, contents: container) }
        func getBlob(volume: Data, blob: Data) throws -> Data { try drive.getDocBlob(volume: volume, blob: blob) }
        func progress(done: UInt32, total: UInt32) { progressTo(done, total) }
        func confirm(docId: Data) { confirmTo(docId) }
    }
}
