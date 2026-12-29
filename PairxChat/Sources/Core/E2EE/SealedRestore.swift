import Foundation
import ZeytCrypto

/// A server whose database came back from a copy has forgotten the last changes of the groups, and this device is ahead
/// of it. It says so in `mls_sync`, and only after its operator marked it as restored. The
/// device gives back the changes it kept (SealedChanges.swift). A personal chat and «Заметки» whose changes nobody has any
/// more go on in a new group of the same people; a group chat waits for another member's device.
extension SealedChats {
    /// Gives the server what it forgot of the group after its `epoch`. Whether the group is up to now after that: its
    /// copies of keys go anew then. Holds the group's turn.
    func giveBack(_ id: Data, after epoch: UInt64) async -> Bool {
        guard here(id), let group = try? loaded(id), (try? group.isActive()) == true, let now = try? group.epoch(), now > epoch else { return false }
        // Its own way into the group has had no answer yet: that is asked for again as ever.
        if let kind = try? group.unsentKind(), kind != .commit { return await follow(id, copies: false) }
        let kept = (changes?.entries(of: id) ?? []).filter { $0.commit ? $0.epoch > epoch : $0.epoch >= epoch }
        let commits = kept.filter(\.commit)
        guard commits.first?.epoch == epoch + 1, commits.last?.epoch == now else {
            cannotGiveBack(id)
            return false
        }
        // The state goes with the changes: the server compares what they come to with it.
        guard let info = try? group.groupInfo() else { return false }
        let ring: Data
        do { ring = try await ringToGive(id, group) } catch GroupError.NotNow {
            // Not even with the log read to its end: a revoked device could open it, or this one never had it.
            cannotGiveBack(id)
            return false
        } catch { return false }
        let entries = kept.map(\.message)
        connection.asks(more: ChatSealedLink.parts(ChatSealedLink.size(entries) + info.count + ring.count, []))
        // The copies of the versions made since were forgotten too. Before the request: were its answer lost, the server
        // would not be behind any more.
        state.copied?[key(id)] = nil
        storage.save(state)
        do { try await link.giveBack(group: id, entries: entries, groupInfo: info, ring: ring) } catch let failure as SealedFailure {
            switch failure {
            // The group went on without them, or it is no longer this one: a group chat stays here as it is, with all it opens.
            case .refused, .staleRing: cannotGiveBack(id)
            default: break
            }
            return false
        } catch { return false }
        noteRinged(id, now)
        return await follow(id, copies: false)
    }

    /// After a revocation of one of this account's devices libzeyt hands nothing on until the group's log is read to its end
    /// again: the server has nothing new in it, and that is asked for here.
    private func ringToGive(_ id: Data, _ group: MlsGroup) async throws -> Data {
        do { return try group.sealRing() } catch GroupError.NotNow {
            try await readLog(id)
            return try group.sealRing()
        }
    }

    private func cannotGiveBack(_ id: Data) {
        lost.insert(id)
        if own == id { own = nil }
    }

    /// The chat's next group, when the changes of this one are lost to the server; nil: it goes on in this one. Tried
    /// once a connection, for each try takes key packages of both people.
    func goOn(from id: Data, _ conversation: String, _ peer: String?) async -> Data? {
        guard peer != Self.groupChat, lost.contains(id) else { return nil }
        return await alone(Data(("chat " + conversation).utf8)) { () async -> Data? in
            guard lost.remove(id) != nil else {
                // Whoever wrote a moment earlier began it.
                let next = peer == nil ? own : begun[conversation]
                return next == id ? nil : next
            }
            if begun[conversation] == id { begun[conversation] = nil }
            return try? await begin(conversation, peer, packages: nil, inPlaceOf: id)
        }
    }
}
