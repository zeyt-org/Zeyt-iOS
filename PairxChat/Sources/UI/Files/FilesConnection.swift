import FileProvider
import Foundation
import os

/// The app's line to the «Файлы» extension (Files/Shared/FilesService.swift): the engine's state and answers come
/// from the process that keeps its database; the app never opens it. The same questions
/// as the Mac's FilesModel asks.
@MainActor final class FilesConnection {
    static let shared = FilesConnection()
    private var connection: NSXPCConnection?
    /// The gate's connection (FilesGateProtocol): kept while the service's is open, which lives on its listener.
    private var gate: NSXPCConnection?
    /// The account named at the gate for `connection`.
    private var connectedAccount: String?
    /// The connection being made through the gate, per account: every question asked meanwhile waits for it, instead
    /// of opening a gate of its own (the screen's refresh, the shared folders and `admitWaiting` ask at once).
    private let connecting = FilesOpening<NSXPCConnection>()

    /// Where the storage is in the Files app; nil until «Файлы» are on and the system has made the place.
    /// On an iPhone the place lies outside the app's sandbox, and the system lets the app in only while it holds the
    /// place's security scope: it is taken here, once, and held while «Файлы» are on (`release`). Without it every file
    /// the app put, renamed, moved, deleted, opened or showed a thumbnail of there failed on a device — the Simulator
    /// does not ask for the scope.
    /// The system may leave the question unanswered (a place the Files app does not serve): given up in time.
    func root() async -> URL? {
        guard let found = NSFileProviderManager(for: FilesShared.domain) else { return nil }
        let manager = FilesSendable(found)
        guard let url = await FilesDeadline.within(20, async: { try? await manager.value.getUserVisibleURL(for: .rootContainer) }) ?? nil
        else { return nil }
        hold(url)
        return url
    }

    /// The place whose scope was asked for, and the scope the system gave for it (none in the Simulator).
    private var heldPath: String?
    private var heldScope: URL?
    /// Taken again at every `root()` until the system gives it: a scope refused once (the place not ready yet, right
    /// after turning on) would otherwise never be asked for again, and every file the app touched there failed.
    private func hold(_ url: URL) {
        let path = url.standardizedFileURL.path
        if heldPath == path, heldScope != nil { return }
        heldScope?.stopAccessingSecurityScopedResource()
        heldScope = nil; heldPath = nil
        if url.startAccessingSecurityScopedResource() { heldScope = url; heldPath = path }
    }
    /// «Повторить» under a long «Подключаем этот iPhone»: the next question opens the gate anew — not over a connection
    /// the extension may have stopped answering on, nor waiting for an opening already under way, which is given up.
    func reconnect() {
        connecting.reset()
        drop()
    }

    /// «Файлы» off here, removed, or another account: the place's scope goes with the connection.
    func release() {
        heldScope?.stopAccessingSecurityScopedResource()
        heldScope = nil; heldPath = nil
        reconnect()
    }

    /// Whether the person has allowed the place in the Files app: until then the system keeps the domain off and the
    /// extension out of reach (File Provider error -2011). Unknown counts as allowed, not to send anyone to look for it.
    func allowed() async -> Bool {
        guard let domains = try? await NSFileProviderManager.domains(),
              let ours = domains.first(where: { $0.identifier == FilesShared.domain.identifier }) else { return true }
        return ours.userEnabled
    }

    func status() async -> FilesStatus? {
        let data: Data? = await ask(nil, within: Self.reading) { proxy, done in proxy.status(reply: done) }
        return data.flatMap { try? JSONDecoder().decode(FilesStatus.self, from: $0) }
    }

    func marks() async -> FilesMarks? {
        let data: Data? = await ask(nil, within: Self.reading) { proxy, done in proxy.marks(reply: done) }
        return data.flatMap { try? JSONDecoder().decode(FilesMarks.self, from: $0) }
    }

    func join() async -> FilesJoin? {
        let data: Data? = await ask(nil, within: Self.reading) { proxy, done in proxy.join(reply: done) }
        return data.flatMap { try? JSONDecoder().decode(FilesJoin.self, from: $0) }
    }

    /// A waiting iPhone lets itself in with the recovery code as typed (way 2).
    func enterCode(_ code: String) async -> FilesCodeAnswer {
        FilesCodeAnswer(rawValue: await change(-1) { proxy, done in proxy.enterCode(code, reply: done) }) ?? .failed
    }

    /// Right after «Файлы» are turned on with a checked code: a device in the storage seals the person's key for it
    /// (once); one that waits uses it to come in. Waits for the extension to join first. The Mac's `finishSetup`.
    func finishSetup(code: String) async -> FilesSetupResult {
        for _ in 0..<60 {
            if let state = await join() {
                if state.joined {
                    let sealed = await change(-1) { proxy, done in proxy.sealCode(code, reply: done) }
                    return sealed >= 0 ? .ready : .failed
                }
                if state.waiting {
                    guard state.code else { return .waiting }
                    switch await enterCode(code) {
                    case .joined: return .ready
                    case .wrong: return .wrongCode
                    case .tooMany: return .tooMany
                    case .noCopy: return .waiting
                    case .failed: return .failed
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return .failed
    }

    // MARK: Versions, the bin and the devices

    func versions(item: String) async -> [FilesVersion]? {
        let data: Data? = await ask(nil, within: Self.reading) { proxy, done in proxy.versions(item: item, reply: done) }
        return data.flatMap { try? JSONDecoder().decode([FilesVersion].self, from: $0) }
    }
    func restoreVersion(item: String, seq: UInt64) async -> Bool {
        await change(false) { proxy, done in proxy.restoreVersion(item: item, seq: seq, reply: done) }
    }
    /// The extension writes only into the group's «Versions» folder (FilesServiceSource).
    func saveVersion(item: String, seq: UInt64, to path: String) async -> Bool {
        await ask(false) { proxy, done in proxy.saveVersion(item: item, seq: seq, to: path, reply: done) }
    }
    func bin() async -> [FilesRemoval]? {
        let data: Data? = await ask(nil, within: Self.reading) { proxy, done in proxy.bin(reply: done) }
        return data.flatMap { try? JSONDecoder().decode([FilesRemoval].self, from: $0) }
    }
    func restore(seq: UInt64) async -> Int { await change(-1) { proxy, done in proxy.restore(seq: seq, reply: done) } }
    func devices() async -> [FilesMac]? {
        let data: Data? = await ask(nil, within: Self.reading) { proxy, done in proxy.devices(reply: done) }
        return data.flatMap { try? JSONDecoder().decode([FilesMac].self, from: $0) }
    }
    /// Lets the person's waiting devices in (FilesServiceProtocol.admitWaiting): how many, or -1. Asked again and again by
    /// itself (FilesSync), its answer never shown: an answer that does not come in time stops nothing after it — the
    /// extension goes on, and the next turn asks again.
    func admitWaiting() async -> Int { await ask(-1, within: 60) { proxy, done in proxy.admitWaiting(reply: done) } }
    /// The removed device's session, for the app to end; nil when the storage did not remove it.
    func removeDevice(_ author: String) async -> String? {
        let data: Data? = await change(nil) { proxy, done in proxy.removeDevice(author, reply: done) }
        return data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }.map { $0["session"] as? String ?? "" }
    }

    /// How long a question that only reads waits for its answer: the screens read again every few seconds, and one
    /// answer that never came held every later read of the list, the shared folders and «Две версии» for good.
    nonisolated static let reading: TimeInterval = 30
    /// How long a change waits: then the person hears the result is not known (FilesLate), the
    /// state is read again, and a late answer only updates what is read next. Nothing is asked again by itself.
    nonisolated static let changing: TimeInterval = 60

    /// A change of the storage: `ask` with its time, which marks the action's watcher (FilesLate) when it runs out.
    func change<T: Sendable>(_ failed: T, _ question: (FilesServiceProtocol, @escaping @Sendable (T) -> Void) -> Void) async -> T {
        await ask(failed, within: Self.changing, changes: true, question)
    }

    /// One question to the extension. A broken connection answers `failed` instead of leaving the screen waiting; with
    /// `within`, so does no answer in that time — only for a question that reads, or whose answer nobody waits for: a
    /// change answered «failed» while the extension still makes it would be a lie.
    /// The time counts from the question, the connection's making included: a gate slow to open is not time added on.
    /// A change that never got its connection was never sent — a plain failure, not «not known».
    func ask<T: Sendable>(_ failed: T, within seconds: TimeInterval? = nil, changes: Bool = false,
                          _ question: (FilesServiceProtocol, @escaping @Sendable (T) -> Void) -> Void) async -> T {
        let asked = Date()
        let made: NSXPCConnection?
        if let seconds {
            made = (await FilesDeadline.within(seconds, async: { await FilesConnection.shared.connect().map(FilesSendable.init) }) ?? nil)?.value
        } else {
            made = await connect()
        }
        guard let connection = made else { return failed }
        let left = seconds.map { max(0, $0 - Date().timeIntervalSince(asked)) }
        let watcher = changes ? FilesLate.watching : nil
        return await withCheckedContinuation { continuation in
            let once = FilesOnce(continuation)
            if let left {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + left) { if once.resume(failed) { watcher?.mark() } }
            }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in once.resume(failed) }) as? FilesServiceProtocol else {
                once.resume(failed); return
            }
            question(proxy) { once.resume($0) }
        }
    }

    /// The service through the gate: the shared secret first, then the
    /// listener the gate opened for this app. Found through the top of «Файлы»: no file needs to be open.
    private func connect() async -> NSXPCConnection? {
        // The account the app is signed in to: the extension serves only its own storage's (FilesGateProtocol).
        // No account yet (still starting): an extension with a storage turns it away, one without serves it.
        let account = AppKeys.shared.account ?? ""
        // Signed in to another account since this connection was made: never on with the earlier one's.
        if let connection, connectedAccount == account { return connection }
        if connection != nil { drop() }
        // One gate at a time: a second one opened beside it left the first's connections open and unused.
        return await connecting.value(for: account) { current in await self.open(account: account, current: current) }
    }

    /// The gate's step of `connect`. Every step that waits on the system or the extension gives up in time: a place the
    /// Files app does not serve (a reinstall's, one not allowed yet) can leave it unanswered for ever, and every question
    /// asked meanwhile would wait with it.
    private func open(account: String, current: @escaping @MainActor () -> Bool) async -> NSXPCConnection? {
        guard let root = await root() else { return said("the system gave no place for the storage") }
        guard let services = await FilesDeadline.within(20, async: { await Self.services(at: root).map(FilesSendable.init) }) ?? nil
        else { return said("the place offers no services") }
        guard let found = services.value[FilesService.name] else { return said("the extension offers no service of Files") }
        let service = FilesSendable(found)
        guard let door = await FilesDeadline.within(20, async: { (try? await service.value.fileProviderConnection()).map(FilesSendable.init) }) ?? nil
        else { return said("the extension's service did not open") }
        let gate = door.value
        guard let secret = FilesShared.gateSecret(create: true) else { gate.invalidate(); return said("the gate's secret is not in the keychain") }
        gate.remoteObjectInterface = NSXPCInterface(with: FilesGateProtocol.self)
        gate.resume()
        let (endpoint, answer): (NSXPCListenerEndpoint?, Int) = await withCheckedContinuation { continuation in
            let once = FilesOnce(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20) { once.resume((nil, FilesDocAnswer.failed)) }
            guard let proxy = gate.remoteObjectProxyWithErrorHandler({ _ in once.resume((nil, FilesDocAnswer.failed)) }) as? FilesGateProtocol else {
                once.resume((nil, FilesDocAnswer.failed)); return
            }
            proxy.open(secret, account: account) { once.resume(($0, $1)) }
        }
        // The storage here is another account's (a sign-out that did not finish): its session at the server ends, and it
        // goes, as at signing out. A session written down earlier and not ended yet goes at each connection.
        if answer == FilesDocAnswer.notYours { await FilesShared.endSession(); FilesSetup.forget() } else { await FilesShared.finishEnding() }
        guard let endpoint else { gate.invalidate(); return said("the gate turned the app away (\(answer))") }
        let made = NSXPCConnection(listenerEndpoint: endpoint)
        made.remoteObjectInterface = NSXPCInterface(with: FilesServiceProtocol.self)
        // Only this connection's end drops it: an earlier one's, ending late, never takes a newer one with it. The
        // extension gone (iOS ended it) ends its listener too: the next question opens the gate again.
        made.invalidationHandler = { [weak made] in Task { @MainActor in FilesConnection.shared.ended(made) } }
        made.interruptionHandler = { [weak made] in Task { @MainActor in FilesConnection.shared.ended(made) } }
        made.resume()
        // Another account since this one was asked for (a sign-out meanwhile), or given up by «Повторить»: its connection
        // is never handed on.
        guard (AppKeys.shared.account ?? "") == account, current() else { made.invalidate(); gate.invalidate(); return nil }
        if connection != nil { drop() }
        connection = made; self.gate = gate; connectedAccount = account
        lastSaid = nil
        return made
    }

    private func ended(_ made: NSXPCConnection?) {
        guard let made, made === connection else { return }
        drop()
    }

    /// The extension's services for the top of «Файлы». On an iPhone the place lies outside the app's sandbox and the
    /// system lets the app reach it only while it holds the place's security scope, as the list's read does
    /// (FilesSystemBackend.scan); without it every question failed and the screen stayed on «Подключаем этот iPhone» —
    /// the Simulator does not ask for the scope.
    private static func services(at root: URL) async -> [NSFileProviderServiceName: NSFileProviderService]? {
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        return try? await FileManager.default.fileProviderServicesForItem(at: root)
    }

    /// Why the app could not reach the extension, in the system's journal (Console, `subsystem:org.example.zeyt.files`)
    /// once while it stays the same: the screen only says «Подключаем этот iPhone». No secret and no account in it.
    private static let log = Logger(subsystem: "org.example.zeyt.files", category: "connection")
    private var lastSaid: String?
    private func said(_ why: String) -> NSXPCConnection? {
        if why != lastSaid { Self.log.error("not connected: \(why, privacy: .public)"); lastSaid = why }
        return nil
    }

    #if DEBUG
    /// A check of the gate: a caller with another secret gets no endpoint, and its connection is closed.
    func gateRefuses(_ secret: Data) async -> Bool {
        guard let root = await root(), let services = await Self.services(at: root),
              let service = services[FilesService.name], let door = try? await service.fileProviderConnection() else { return false }
        door.remoteObjectInterface = NSXPCInterface(with: FilesGateProtocol.self)
        door.resume()
        defer { door.invalidate() }
        let endpoint: NSXPCListenerEndpoint? = await withCheckedContinuation { continuation in
            let once = FilesOnce(continuation)
            guard let proxy = door.remoteObjectProxyWithErrorHandler({ _ in once.resume(nil) }) as? FilesGateProtocol else {
                once.resume(nil); return
            }
            proxy.open(secret, account: AppKeys.shared.account ?? "") { endpoint, _ in once.resume(endpoint) }
        }
        return endpoint == nil
    }
    #endif

    private func drop() {
        let going = connection
        connection = nil; connectedAccount = nil
        going?.invalidate()
        gate?.invalidate(); gate = nil
    }
}

/// What the system hands over from a question that may never be answered (FilesDeadline): moved to the app's actor once.
private struct FilesSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// A reply and a connection error can both arrive: the first one answers.
private final class FilesOnce<T: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Never>?
    private let lock = NSLock()
    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }
    /// True for the one that answered.
    @discardableResult func resume(_ value: T) -> Bool {
        lock.lock(); let waiting = continuation; continuation = nil; lock.unlock()
        waiting?.resume(returning: value)
        return waiting != nil
    }
}

/// What turning «Файлы» on with the recovery code came to (the Mac's FilesSetupResult).
enum FilesSetupResult: Equatable {
    case ready
    /// Another device in the storage must let this one in (its person key has no copy for a code yet).
    case waiting
    /// Not the code the person's key was sealed for (another code was set on another device).
    case wrongCode
    case tooMany
    case failed
}

/// The gate answers with an endpoint, which XPC carries across: handed from the reply to the app's actor once.
extension NSXPCListenerEndpoint: @retroactive @unchecked Sendable {}
