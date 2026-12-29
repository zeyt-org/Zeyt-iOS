import Foundation
import ZeytCrypto

/// The call's MLS group of `zeyt-calls::mls` (libzeyt, through ZeytCrypto) as `CallMlsGroup`.
@MainActor final class ZeytCallGroup: CallMlsGroup {
    private let group: ZeytCrypto.CallGroup
    /// The library's object, for the stand-in's signatures in tests.
    var rawGroup: ZeytCrypto.CallGroup? { group }

    init(callID: String, generation: UInt32, identity: String, externalSender: Data) throws {
        do { group = try ZeytCrypto.CallGroup(callId: callID, generation: generation, identity: identity, externalSender: externalSender) }
        catch { throw Self.failure(error) }
    }

    func keyPackage() throws -> Data { try run { try group.keyPackage() } }
    func create() throws -> Data { try run { try group.create() } }
    func join(welcome: Data, ratchetTree: Data) throws -> UInt64 { try run { try group.join(welcome: welcome, ratchetTree: ratchetTree) } }
    func commit(epoch: UInt64, proposals: [Data], admission: CallAdmission) throws -> CallMlsCommit? {
        try run { try group.commit(epoch: epoch, proposals: proposals, admission: Self.ffi(admission)) }.map { CallMlsCommit(commit: $0.commit, welcome: $0.welcome) }
    }
    func update(epoch: UInt64, proposals: [Data], admission: CallAdmission) throws -> CallMlsCommit {
        let made = try run { try group.update(epoch: epoch, proposals: proposals, admission: Self.ffi(admission)) }
        return CallMlsCommit(commit: made.commit, welcome: made.welcome)
    }
    func discard() { try? group.discard() }
    func apply(epoch: UInt64, commit: Data, admission: CallAdmission) throws -> CallMlsApplied {
        let applied = try run { try group.apply(epoch: epoch, commit: commit, admission: Self.ffi(admission)) }
        return CallMlsApplied(epoch: applied.epoch, added: applied.added, removed: applied.removed)
    }
    var epoch: UInt64 { (try? group.epoch()) ?? 0 }
    /// Empty once this device is out of the group.
    var members: [String] { (try? group.members()) ?? [] }
    func frameKey(identity: String) throws -> Data { try run { try group.frameKey(identity: identity) } }
    var keyIndex: UInt32 { (try? group.keyIndex()) ?? UInt32(CallCrypto.pairwiseSlots) }
    var emoji: [String] { (try? group.emoji()) ?? [] }
    func sealRoster(version: UInt32, users: [String]) throws -> Data { try run { try group.sealRoster(version: version, users: users) } }
    func openRoster(_ message: Data) throws -> (sender: String, version: UInt32, users: [String]) {
        let roster = try run { try group.openRoster(message: message) }
        return (roster.sender, roster.version, roster.users)
    }

    private func run<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch { throw Self.failure(error) }
    }

    private static func ffi(_ admission: CallAdmission) -> ZeytCrypto.CallAdmission {
        switch admission {
        case .room: return .room
        case .people(let users): return .people(users: users)
        }
    }

    /// The library's refusals as the store reads them: someone not let in, a stale epoch, anything else by its words.
    private static func failure(_ error: Error) -> CallMlsError {
        guard let error = error as? ZeytCrypto.CallMlsError else { return .failed("\(error)") }
        switch error {
        case .NotAdmitted: return .notAdmitted
        case .StaleEpoch: return .staleEpoch
        case .Malformed(let reason), .Refused(let reason), .NotNow(let reason), .Invalid(let reason), .Protocol(let reason): return .failed(reason)
        }
    }
}

/// MLS calls in the apps: the group of ZeytCrypto, offered where the server says `call_mls`. The demo has no
/// server and keeps the pairwise keys.
public enum CallMlsSupport {
    /// What the apps say to the server beside the rest (`ChatClient.extraCapabilities`).
    public static let capability = "call_mls"

    /// The chat's binary frames carry `call_mls_*` in this build: until they do, the app neither
    /// says `call_mls` nor publishes `call.mls`, and calls stay pairwise, whatever the server has.
    public static let wireReady: Bool = {
        let probe = #"{"op":"call_mls_ready","id":1,"call_id":"c","generation":0,"epoch":"0"}"#
        return (try? ChatWire.clientFrame(fromJSON: Data(probe.utf8))) != nil
    }()

    /// Adds `call_mls` to what the app says, where this build's frames carry it.
    @MainActor public static func announce() {
        guard wireReady, !ChatClient.extraCapabilities.contains(capability) else { return }
        ChatClient.extraCapabilities.append(capability)
    }

    @MainActor public static let maker: CallMlsGroupMaker = { callID, generation, identity, externalSender in
        try ZeytCallGroup(callID: callID, generation: generation, identity: identity, externalSender: externalSender)
    }

    /// Sets a call's store up for MLS where the server takes it.
    @MainActor public static func configure(_ store: CallStore, serverTakesIt: Bool) {
        store.mlsGroupMaker = maker
        store.canMls = serverTakesIt && wireReady
    }
}
