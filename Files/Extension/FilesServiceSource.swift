import CryptoKit
import FileProvider
import Foundation

/// The File Provider service Zeyt reaches for the screens of «Файлы» (FilesService.swift): an anonymous XPC listener
/// whose endpoint the system hands to the app.
final class FilesServiceSource: NSObject, NSFileProviderServiceSource, NSXPCListenerDelegate, FilesServiceProtocol {
    let serviceName = FilesService.name
    private let drive: () -> Drive?
    /// Where joining the storage stands, and the recovery code tried on a waiting Mac: the extension's.
    var join: () -> FilesJoin = { FilesJoin(joined: false, waiting: false, code: false) }
    var enter: (String) -> FilesCodeAnswer = { _ in .failed }
    /// The screen asked where joining stands: a device waiting to be let in asks the server at once (FileProviderExtension).
    var joinAsked: () -> Void = {}
    /// Finder hears of what came back at once.
    var changed: () -> Void = {}
    /// «Доступно без сети» of these items changed (the Mac): the system is told their policy (FileProviderExtension).
    var kept: ([String]) -> Void = { _ in }
    /// One anonymous listener for every endpoint the system asks for, and the connections it served (FilesListener).
    private let listening = FilesListener()
    private let lock = NSLock()
    /// Connections the system binds to Zeyt's app (FilesCallers): only they get documents' keys and snapshots.
    private var bound: Set<ObjectIdentifier> = []
    private let app = FilesCallers.app(ofExtension: Bundle.main.bundleIdentifier ?? "")

    init(drive: @escaping () -> Drive?) {
        // A screen can ask right after the system started this extension, before it is in the storage: the answer waits
        // a little for that instead of failing. Not when no storage is coming soon — this device waits to be let in, its
        // state is set aside or it was removed: each question then waited its 10 s in vain, and a waiting Mac's screen
        // learned it waited only after them.
        let opening = Opening()
        self.drive = {
            for _ in 0..<50 {
                if let ready = drive() { return ready }
                if opening.settled() { return nil }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return drive()
        }
        super.init()
        listening.delegate = self
        opening.join = { [weak self] in self?.join() }
    }

    /// Whether the extension is settled out of the storage for now (FilesJoin), read by the wait for its engine.
    private final class Opening: @unchecked Sendable {
        var join: () -> FilesJoin? = { nil }
        func settled() -> Bool {
            guard let state = join() else { return false }
            return state.waiting || state.stale == true || state.removed == true
        }
    }

    func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
        listening.endpoint()
    }

    /// The storage here was let go or erased: every connection served it is closed (FilesListener.close).
    func close() {
        listening.close()
    }

    /// The one place that decides who may call (FilesGateProtocol): a new
    /// connection only reaches the gate, on the Mac (bound to Zeyt's code signature) as on the iPhone (the secret).
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: FilesGateProtocol.self)
        #if os(iOS)
        let signed = false
        #else
        // Zeyt's app only: the system checks the caller's signature on every message (macOS 13).
        let signed = FilesCallers.bind(connection, app: app)
        #endif
        connection.exportedObject = FilesGate(service: self, connection: connection, signed: signed)
        connection.resume()
        return true
    }

    /// The account this extension's storage is of (its config, FilesShared), nil before «Файлы» are set up here.
    var account: () -> String? = { FilesShared.config()?.account }
    /// The app named another account than the storage's: everything of the storage here is let go, as at signing out
    /// (FileProviderExtension sets it).
    var foreign: () -> Void = {}

    /// A connection through the gate, served the whole service: trusted for documents' keys when the caller is Zeyt's
    /// app as the system checks it (iPhone: the secret; Mac: also bound on this connection).
    func serve(_ connection: NSXPCConnection) {
        connection.exportedInterface = NSXPCInterface(with: FilesServiceProtocol.self)
        connection.exportedObject = self
        listening.serving(connection)
        #if os(iOS)
        trust(connection)
        #else
        if FilesCallers.bind(connection, app: app) { trust(connection) }
        #endif
    }

    /// Whether the message being answered came over a connection bound to Zeyt's app: documents' keys and snapshots
    /// only then. Read on the message's own thread, before going async.
    private func fromZeyt() -> Bool {
        guard let connection = NSXPCConnection.current() else { return false }
        lock.lock(); defer { lock.unlock() }
        return bound.contains(ObjectIdentifier(connection))
    }

    /// A connection Zeyt's app is known to be on: bound to its signature (Mac) or opened through the gate (iPhone).
    func trust(_ connection: NSXPCConnection) {
        let id = ObjectIdentifier(connection)
        lock.lock(); bound.insert(id); lock.unlock()
        let before = connection.invalidationHandler
        connection.invalidationHandler = { [weak self] in
            before?()
            guard let self else { return }
            self.lock.lock(); self.bound.remove(id); self.lock.unlock()
        }
    }

    #if DEBUG
    func probe(_ items: [Data], reply: @escaping ([Data]) -> Void) {
        reply(items.map { Data(SHA256.hash(data: $0)) })
    }
    #endif

    func versions(item: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.versions(of: item) else { reply(nil); return }
            let out = list.map { FilesVersion(seq: $0.seq, at: $0.at, size: $0.size, current: $0.current, mine: $0.mine, available: $0.available, account: $0.account) }
            reply(try? JSONEncoder().encode(out))
        }
    }

    func restoreVersion(item: String, seq: UInt64, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            let done = (try? drive()?.restoreVersion(of: item, seq: seq)) ?? false
            if done { changed() }
            reply(done)
        }
    }

    func saveVersion(item: String, seq: UInt64, to: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            // Only into the folder made for it: the app never names another place for this extension to write.
            guard let versions = FilesShared.versions(), URL(fileURLWithPath: to).standardizedFileURL.path.hasPrefix(versions.standardizedFileURL.path + "/") else {
                reply(false); return
            }
            reply((try? drive()?.saveVersion(of: item, seq: seq, to: to)) != nil)
        }
    }

    func join(reply: @escaping (Data?) -> Void) {
        joinAsked()
        DispatchQueue.global(qos: .userInitiated).async { [join] in reply(try? JSONEncoder().encode(join())) }
    }

    func enterCode(_ code: String, reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [enter] in reply(enter(code).rawValue) }
    }

    func sealCode(_ code: String, reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let sealed = try? drive.sealForCode(code: code) else { reply(-1); return }
            reply(sealed ? 1 : 0)
        }
    }

    func devices(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.devices() else { reply(nil); return }
            reply(try? JSONEncoder().encode(list.map { FilesMac(author: $0.author, at: $0.at, me: $0.me, removed: $0.removed, session: $0.session) }))
        }
    }

    func admitWaiting(reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let admitted = try? drive.admitWaiting() else { reply(-1); return }
            reply(Int(admitted))
        }
    }

    func removeDevice(_ author: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let session = try? drive.removeDevice(author: author) else { reply(nil); return }
            reply(try? JSONSerialization.data(withJSONObject: ["session": session]))
        }
    }

    func leave(reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive() else { reply(false); return }
            // Before the server hears it: from then on it says `device_removed` to every call of the engine, and the
            // extension must take that for this leaving, not for a removal by another device (FilesShared.leftByChoice).
            if let device = FilesShared.config()?.deviceID { FilesShared.setLeft(device) }
            reply((try? drive.leave()) != nil)
        }
    }

    func codeReplacement(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let going = try? drive.codeReplacement() else { reply(nil); return }
            reply(try? JSONEncoder().encode(FilesCodeReplacement(mine: going.mine, readyAt: going.readyAt)))
        }
    }

    func beginCodeReplacement(reply: @escaping (Int64) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.beginCodeReplacement()) ?? -1) }
    }

    func cancelCodeReplacement(reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.cancelCodeReplacement()) == true) }
    }

    func finishCodeReplacement(_ code: String, reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let done = try? drive.finishCodeReplacement(code: code) else { reply(-1); return }
            reply(done ? 1 : 0)
        }
    }

    func bin(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.bin() else { reply(nil); return }
            let out = list.map { FilesRemoval(seq: $0.seq, at: $0.at, until: $0.until, name: $0.name, folder: $0.folder, count: $0.count, size: $0.size, account: $0.account) }
            reply(try? JSONEncoder().encode(out))
        }
    }

    func restore(seq: UInt64, reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            guard let brought = try? drive()?.restore(seq: seq) else { reply(-1); return }
            changed()
            reply(Int(brought))
        }
    }

    func shareBin(_ share: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.shareBin(share: share) else { reply(nil); return }
            let out = list.map { FilesRemoval(seq: $0.seq, at: $0.at, until: $0.until, name: $0.name, folder: $0.folder, count: $0.count, size: $0.size, account: $0.account) }
            reply(try? JSONEncoder().encode(out))
        }
    }

    func shareRestore(share: String, seq: UInt64, reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            guard let brought = try? drive()?.shareRestore(share: share, seq: seq) else { reply(-1); return }
            changed()
            reply(Int(brought))
        }
    }

    // Shared folders.

    /// The account keys the app's KeysStore pinned (an empty one revokes): kept sealed on this Mac by the bridge, so a
    /// share goes on with the app closed.
    func pinAccountKeys(_ keys: [String: String], reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            let pinned = (try? drive()?.pinAccountKeys(keys: keys)) != nil
            if pinned { changed() }
            reply(pinned)
        }
    }

    func shares(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let shares = try? drive.shares(), let invitations = try? drive.invitations() else { reply(nil); return }
            let out = FilesShares(
                shares: shares.map { FilesShare(id: $0.id, kind: $0.kind, owner: $0.owner, role: $0.role, mounted: $0.mounted, name: $0.name) },
                invitations: invitations.map { FilesInvitation(id: $0.id, share: $0.share, role: $0.role, inviter: $0.inviter, sealed: $0.sealed, name: $0.name) })
            reply(try? JSONEncoder().encode(out))
        }
    }

    func shareInfo(_ share: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let info = try? drive()?.shareInfo(share: share) else { reply(nil); return }
            let out = FilesShareInfo(
                owner: info.owner, role: info.role,
                members: info.members.map { .init(account: $0.account, role: $0.role, source: $0.source) },
                invitations: info.invitations.map { .init(id: $0.id, invitee: $0.invitee, role: $0.role, sealed: $0.sealed, waitsUntil: $0.waitsUntil) },
                requests: info.requests)
            reply(try? JSONEncoder().encode(out))
        }
    }

    func acceptInvitation(_ id: String, reply: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            let item = try? drive()?.accept(invitation: id)
            if item != nil { changed() }
            reply(item)
        }
    }

    func declineInvitation(_ id: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.decline(invitation: id)) != nil) }
    }

    func createShare(_ name: String, reply: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            let item = try? drive()?.createShare(name: name)
            if item != nil { changed() }
            reply(item)
        }
    }

    func invite(share: String, account: String, role: String, source: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            reply((try? drive()?.invite(share: share, account: account, role: role, source: source.isEmpty ? nil : source)) != nil)
        }
    }

    func inviteWhy(share: String, account: String, role: String, source: String, reply: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            do {
                guard let drive = drive() else { reply("failed"); return }
                try drive.invite(share: share, account: account, role: role, source: source.isEmpty ? nil : source)
                reply(nil)
            } catch DriveError.Again(let why) {
                reply(why == "Net" ? "offline" : why)
            } catch DriveError.Rejected {
                reply("forbidden")
            } catch {
                reply("failed")
            }
        }
    }

    func setRole(share: String, account: String, role: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.setRole(share: share, account: account, role: role)) != nil) }
    }

    func removeMember(share: String, account: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.removeMember(share: share, account: account)) != nil) }
    }

    func leaveShare(_ share: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            let left = (try? drive()?.leaveShare(share: share)) != nil
            if left { changed() }
            reply(left)
        }
    }

    func shareItem(_ item: String, reply: @escaping (String?, Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            do {
                guard let mount = try drive()?.shareItem(of: item) else { reply(nil, FilesDocAnswer.failed); return }
                changed()
                reply(mount, FilesDocAnswer.done)
            } catch {
                reply(nil, Self.code(of: error))
            }
        }
    }

    func revokeInvitation(share: String, invitation: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            reply((try? drive()?.revokeInvitation(share: share, invitation: invitation)) != nil)
        }
    }

    func accessRequests(_ share: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.accessRequests(share: share) else { reply(nil); return }
            reply(try? JSONEncoder().encode(list.map { FilesAccessRequest(account: $0.account, role: $0.role) }))
        }
    }

    func requestAccess(share: String, role: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.requestAccess(share: share, role: role)) != nil) }
    }

    func dismissRequest(share: String, account: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.dismissRequest(share: share, account: account)) != nil) }
    }

    func links(_ share: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.links(share: share) else { reply(nil); return }
            reply(try? JSONEncoder().encode(list.map {
                FilesLink(id: $0.id, url: $0.url, password: $0.password, expiresAt: $0.expiresAt, expired: $0.expired,
                          downloads: $0.downloads, createdBy: $0.createdBy, createdAt: $0.createdAt, exposed: $0.exposed)
            }))
        }
    }

    func createLink(share: String, password: String, expiresAt: Int64, reply: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            reply(try? drive()?.createLink(share: share, password: password.isEmpty ? nil : password, expiresAt: expiresAt > 0 ? expiresAt : nil))
        }
    }

    func currentGeneration(volume: String, reply: @escaping (Int64) -> Void) {
        guard fromZeyt() else { reply(-1); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            reply((try? drive()?.currentGeneration(volume: volume)).flatMap { $0 }.map { Int64($0) } ?? -1)
        }
    }

    func sealDocEpoch(volume: String, docId: Data, epoch: UInt32, reply: @escaping (Data?, Data?, Data?, Int) -> Void) {
        sealDocEpoch(volume: volume, docId: docId, epoch: epoch, offline: false, reply: reply)
    }

    func sealDocEpoch(volume: String, docId: Data, epoch: UInt32, offline: Bool, reply: @escaping (Data?, Data?, Data?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, nil, nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.sealDocEpochIn(volume: volume, docId: docId, epoch: epoch, offline: offline) }) {
            case .success(let sealed): reply(sealed.record, sealed.signature, sealed.epochKey, FilesDocAnswer.done)
            case .failure(let code): reply(nil, nil, nil, code.value)
            }
        }
    }

    func openDocEpoch(volume: String, record: Data, signature: Data, reply: @escaping (Data?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.openDocEpoch(volume: volume, record: record, signature: signature) }) {
            case .success(let key): reply(key, FilesDocAnswer.done)
            case .failure(let code): reply(nil, code.value)
            }
        }
    }

    func signDoc(volume: String, records: Data, reply: @escaping (Data?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        guard let list = try? JSONDecoder().decode([FilesDocSign].self, from: records) else { reply(nil, FilesDocAnswer.failed); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            let asked = list.map { DriveDocSign(label: $0.label, header: $0.header, body: $0.body) }
            switch Self.docCall({ try drive()?.signDoc(volume: volume, records: asked) }) {
            case .success(let signatures): reply(try? JSONEncoder().encode(signatures), FilesDocAnswer.done)
            case .failure(let code): reply(nil, code.value)
            }
        }
    }

    func docMembers(volume: String, reply: @escaping (Data?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            Self.members(Self.docCall({ try drive()?.docMembers(volume: volume) }), reply)
        }
    }

    func docDevices(volume: String, docId: Data, reply: @escaping (Data?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            Self.members(Self.docCall({ try drive()?.docDevices(volume: volume, docId: docId) }), reply)
        }
    }

    /// JSON `[FilesDocMember]` with `done`, or nil with the reason: a person who left the share (or whose share is no
    /// longer in «Файлы») is `refused` or `notYours`, never `offline`.
    private static func members(_ got: Result<[DriveDocMember], DocCode>, _ reply: (Data?, Int) -> Void) {
        switch got {
        case .success(let members):
            guard let data = try? JSONEncoder().encode(members.map(member)) else { reply(nil, FilesDocAnswer.failed); return }
            reply(data, FilesDocAnswer.done)
        case .failure(let code): reply(nil, code.value)
        }
    }

    private static func member(_ m: DriveDocMember) -> FilesDocMember {
        FilesDocMember(account: m.account, accountKey: m.accountKey,
                       devices: m.devices.map { .init(author: $0.author, record: $0.record, removed: $0.removed, removedAt: $0.removedAt) })
    }

    func driveAccess(reply: @escaping (String?, String?, String?, Data?) -> Void) {
        guard fromZeyt() else { reply(nil, nil, nil, nil); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let access = try? drive()?.driveAccess() else { reply(nil, nil, nil, nil); return }
            reply(access.base, access.token, access.account, access.device)
        }
    }

    func openDocId(volume: String, node: Data, reply: @escaping (Data?, Bool) -> Void) {
        guard fromZeyt() else { reply(nil, false); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let doc = try? drive.openDocId(volume: volume, node: node) else { reply(nil, false); return }
            reply(doc, true)
        }
    }

    func createDocNode(parent: String, name: String, kind: String, reply: @escaping (String?, Data?, String?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, nil, nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            // The system's identifier, as createItem takes it: its root is the engine's «0-0».
            let parent = driveId(NSFileProviderItemIdentifier(parent))
            switch Self.docCall({ try drive()?.createDocNode(parent: parent, name: name, kind: kind) }) {
            case .success(let made):
                changed()
                reply(made.volume, made.node, made.item, FilesDocAnswer.done)
            case .failure(let code): reply(nil, nil, nil, code.value)
            }
        }
    }

    func bindDocNode(volume: String, node: Data, docId: Data, reply: @escaping (Int) -> Void) {
        guard fromZeyt() else { reply(FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            switch Self.docCall({ try drive()?.bindDocNode(volume: volume, node: node, docId: docId) }) {
            case .success:
                changed()
                reply(FilesDocAnswer.done)
            case .failure(let code): reply(code.value)
            }
        }
    }

    func docNodeBin(volume: String, node: Data, reply: @escaping (Int64, String?, UInt64, Int) -> Void) {
        guard fromZeyt() else { reply(0, nil, 0, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.docNodeBin(volume: volume, node: node) }) {
            case .success(let bin) where bin.inFolder:
                reply(bin.until, bin.folderName, bin.folderSeq ?? 0, FilesDocAnswer.inRemovedFolder)
            case .success(let bin): reply(bin.until, nil, 0, FilesDocAnswer.done)
            case .failure(let code): reply(0, nil, 0, code.value)
            }
        }
    }

    func restoreDocNode(volume: String, node: Data, reply: @escaping (Int) -> Void) {
        guard fromZeyt() else { reply(FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            switch Self.docCall({ try drive()?.restoreDocNode(volume: volume, node: node) }) {
            case .success(false): reply(FilesDocAnswer.inRemovedFolder)
            case .success:
                changed()
                reply(FilesDocAnswer.done)
            case .failure(let code): reply(code.value)
            }
        }
    }

    func grantNode(volume: String, node: Data, account: String, role: String, reply: @escaping (String?, String?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.grantNode(volume: volume, node: node, account: account, role: role) }) {
            case .success(let grant) where grant.refused != nil: reply(nil, grant.refused, FilesDocAnswer.refused)
            // Given; `not_set_up` when it waits until the person uses «Файлы».
            case .success(let grant): reply(grant.folder, grant.waits, FilesDocAnswer.done)
            case .failure(let code): reply(nil, nil, code.value)
            }
        }
    }

    func putDocBlob(volume: String, path: String, reply: @escaping (String?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.putDocBlob(volume: volume, path: path) }) {
            case .success(let blob): reply(blob, FilesDocAnswer.done)
            case .failure(let code): reply(nil, code.value)
            }
        }
    }

    /// The code of a failed call of Docs (FilesDocAnswer), so the app tells «только просмотр» from «нет сети» and «не ваш
    /// том».
    struct DocCode: Error { let value: Int }

    /// A call of Docs into the engine, its failure as a code. No engine (the extension not set up): «прочее».
    static func docCall<T>(_ call: () throws -> T?) -> Result<T, DocCode> {
        // Removed from the storage: said so to Docs, not «прочее» for want of an engine.
        if FilesShared.wasRemoved() { return .failure(DocCode(value: FilesDocAnswer.deviceRemoved)) }
        do {
            guard let value = try call() else { return .failure(DocCode(value: FilesDocAnswer.failed)) }
            return .success(value)
        } catch {
            return .failure(DocCode(value: code(of: error)))
        }
    }

    /// FilesDocAnswer of an engine's error.
    static func code(of error: Error) -> Int {
        switch error as? DriveError {
        case .Rejected?: FilesDocAnswer.refused
        case .Again(let why)? where why == "Net": FilesDocAnswer.offline
        case .Again(let why)? where why == "doc_moving": FilesDocAnswer.docMoving
        case .NoSuchItem?: FilesDocAnswer.notYours
        case .DeviceRemoved?: FilesDocAnswer.deviceRemoved
        default: FilesDocAnswer.failed
        }
    }

    func getDocBlob(volume: String, blob: String, to: String, reply: @escaping (Bool) -> Void) {
        guard fromZeyt() else { reply(false); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.getDocBlob(volume: volume, blob: blob, to: to)) != nil) }
    }

    func shareUsage(_ share: String, reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.shareUsage(share: share) else { reply(nil); return }
            reply(try? JSONEncoder().encode(list.map { FilesUsage(account: $0.account, bytes: $0.bytes) }))
        }
    }

    func reissueLink(share: String, link: String, password: String, reply: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            reply(try? drive()?.reissueLink(share: share, link: link, password: password.isEmpty ? nil : password))
        }
    }

    func revokeLink(share: String, link: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.revokeLink(share: share, link: link)) != nil) }
    }

    func docSize(volume: String, node: Data, reply: @escaping (Int64, Int64, Int) -> Void) {
        guard fromZeyt() else { reply(0, 0, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.docSize(volume: volume, node: node) }) {
            case .success(let size): reply(Int64(clamping: size.bytesCurrent), Int64(clamping: size.bytesWithVersions), FilesDocAnswer.done)
            case .failure(let code): reply(0, 0, code.value)
            }
        }
    }

    func removedFolder(volume: String, node: Data, reply: @escaping (String, String?, UInt64, String?, Int) -> Void) {
        guard fromZeyt() else { reply("none", nil, 0, nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            switch Self.docCall({ try drive()?.removedFolder(volume: volume, node: node) }) {
            case .success(let found): reply(found.state, found.name, found.seq ?? 0, found.share, FilesDocAnswer.done)
            case .failure(let code): reply("none", nil, 0, nil, code.value)
            }
        }
    }

    func rejoinShare(_ share: String, reply: @escaping (String?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            switch Self.docCall({ try drive()?.rejoinShare(share: share) }) {
            case .success(let mount):
                changed()
                reply(mount, FilesDocAnswer.done)
            case .failure(let code): reply(nil, code.value)
            }
        }
    }

    func itemOf(volume: String, docId: Data, reply: @escaping (String?, Int) -> Void) {
        guard fromZeyt() else { reply(nil, FilesDocAnswer.refused); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            // No extension's drive is a failure; a document with no node here is a nil item.
            switch Self.docCall({ try drive().map { try $0.itemOf(volume: volume, docId: docId) } }) {
            case .success(let item): reply(item, FilesDocAnswer.done)
            case .failure(let code): reply(nil, code.value)
            }
        }
    }

    func docsMoved(reply: @escaping (Data?) -> Void) {
        guard fromZeyt() else { reply(nil); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive() else { reply(nil); return }
            let list = drive.docsMoved().map {
                FilesDocMoved(docId: $0.docId, fromVolume: $0.fromVolume, toVolume: $0.toVolume, node: $0.node, item: $0.item, kind: $0.kind, fromNode: $0.fromNode)
            }
            reply(try? JSONEncoder().encode(list))
        }
    }

    func docMoveDone(docId: Data, reply: @escaping (Bool) -> Void) {
        guard fromZeyt() else { reply(false); return }
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.docMoveDone(docId: docId)) != nil) }
    }

    func twoVersions(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let list = try? drive()?.twoVersions() else { reply(nil); return }
            let side = { (s: DriveVersionSide) in
                FilesVersionSide(item: s.item, name: s.name, size: s.size, at: s.at, account: s.account, mine: s.mine)
            }
            reply(try? JSONEncoder().encode(list.map { FilesTwoVersions(original: side($0.original), copy: side($0.copy), since: $0.since) }))
        }
    }

    func keepVersion(copy: String, keep: String, reply: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive, changed] in
            switch Self.docCall({ try drive()?.keepVersion(copy: copy, keep: keep) }) {
            case .success:
                changed()
                reply(FilesDocAnswer.done)
            case .failure(let code): reply(code.value)
            }
        }
    }

    func setCopyLabel(_ label: String, reply: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in reply((try? drive()?.setCopyLabel(label: label)) != nil) }
    }

    func keptChanged(_ items: [String], reply: @escaping (Bool) -> Void) {
        #if os(macOS)
        kept(items)
        reply(true)
        #else
        reply(false)
        #endif
    }

    func marks(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let m = try? drive.marks() else { reply(nil); return }
            reply(try? JSONEncoder().encode(FilesMarks(sending: m.sending, asked: m.asked, checking: m.checking)))
        }
    }

    func status(reply: @escaping (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [drive] in
            guard let drive = drive(), let s = try? drive.status() else { reply(nil); return }
            let status = FilesStatus(sending: s.sending, asked: s.asked, lost: s.lost, checking: s.checking, damaged: s.damaged,
                                     aside: s.aside, reachedAt: s.reachedAt, unreachableSince: s.unreachableSince, keyChanged: s.keyChanged,
                                     moving: s.moving)
            reply(try? JSONEncoder().encode(status))
        }
    }
}


import os

/// The gate of one connection (FilesGateProtocol): a caller that shows it is Zeyt's app and names the storage's own
/// account gets a listener of its own, which serves the whole service to the first connection made to it and to no other.
/// A wrong or missing secret (iPhone) or signature (Mac) closes the connection; another account closes it and lets the
/// storage here go (`FilesServiceSource.foreign`) — an app signed in to someone else never reaches the person's files,
/// keys or token. Written to the log without the secret or the accounts.
final class FilesGate: NSObject, FilesGateProtocol, NSXPCListenerDelegate {
    private static let log = Logger(subsystem: "org.zeyt.mac.files", category: "gate")
    private weak var service: FilesServiceSource?
    private weak var connection: NSXPCConnection?
    /// The Mac: the connection is bound to Zeyt's code signature (FilesCallers).
    private let signed: Bool
    private var inner: NSXPCListener?
    private var served = false
    private let lock = NSLock()

    init(service: FilesServiceSource, connection: NSXPCConnection, signed: Bool) {
        self.service = service; self.connection = connection; self.signed = signed
    }

    func open(_ secret: Data, account: String, reply: @escaping (NSXPCListenerEndpoint?, Int) -> Void) {
        #if os(iOS)
        let zeyt = FilesShared.gateSecret(create: false).map { FilesShared.sameSecret(secret, $0) } ?? false
        #else
        let zeyt = signed
        #endif
        guard zeyt, let service else {
            Self.log.debug("a caller that is not Zeyt's app: closed")
            reply(nil, FilesDocAnswer.refused)
            connection?.invalidate()
            return
        }
        // Set up here: only the storage's own account. Not set up yet: nothing of anyone's to keep apart.
        if let mine = service.account(), !mine.isEmpty, account != mine {
            // An app that names no account yet (still starting, or signed out) is only turned away: the storage stays.
            guard !account.isEmpty else {
                reply(nil, FilesDocAnswer.failed)
                connection?.invalidate()
                return
            }
            Self.log.error("the app is signed in to another account than the storage's: the storage goes")
            reply(nil, FilesDocAnswer.notYours)
            connection?.invalidate()
            service.foreign()
            return
        }
        let listener = NSXPCListener.anonymous()
        listener.delegate = self
        lock.lock(); inner = listener; lock.unlock()
        listener.resume()
        reply(listener.endpoint, FilesDocAnswer.done)
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !served, let service else { return false }
        served = true
        // Before `serve`: trusting a connection wraps this handler.
        connection.invalidationHandler = { [weak self] in self?.inner?.invalidate() }
        service.serve(connection)
        connection.resume()
        return true
    }
}
