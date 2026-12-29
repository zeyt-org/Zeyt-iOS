import Foundation
import ZeytCrypto

/// What was written before the other person's account key changed, on a device that was not there then (the server's code). The device comes into the earlier group and has its keys, but the key the person had is known
/// only to the device that saw it change (`SealedChatsState.past`). The server's word for it is worth nothing: it could
/// make up a group, and what «the person» wrote there.
///
/// So the account's own devices are asked. Each of them signed the keys of the groups it was in into the account's copy.
/// A record that opens with a version one of them vouches for was written by someone who knew the chat's key, and is
/// shown. That is all it gives: nothing is kept, the person's key of now stays what it was, the mark «Проверено» says
/// nothing of the earlier one, and neither «Поделиться историей» nor «Файлы» goes by it.
extension SealedChats {
    /// The person's key of now, where this device has not met them yet: as the directory names it, not as a group of
    /// an earlier time does.
    func meet(_ peer: String) async throws {
        guard state.pins[peer] == nil else { return }
        guard let now = try await directory.accountKey(peer), state.pins[peer] == nil else { return }
        state.pins[peer] = now.key
        storage.save(state)
    }

    /// How a key an earlier group names as the person's stands to those this device knows them by.
    enum KeyStanding {
        /// As new as their key of now, or newer: it changed, and comparing the code is what helps.
        case newer
        /// Older than every key this device knows: from before it knew them.
        case earlier
        /// Older than their key of now, and this device was there for some of it, or cannot tell. Comparing does not help.
        case passed
        /// As old as a key this device knows, and not it: not the person's.
        case another
    }

    func standing(of key: Data, version: UInt32, _ peer: String, _ place: SealedPlace) async -> KeyStanding {
        guard let pin = state.pins[peer] else { return .newer }
        let known = [pin] + (state.past?[peer] ?? [])
        var versions: [Data: UInt32] = [:]
        func look() {
            for generation in place.generations where here(generation.group) {
                guard let roster = try? loaded(generation.group).roster(), roster.purpose == .conversation else { continue }
                for entry in roster.accounts where entry.accountId == peer { versions[entry.accountKey] = entry.accountKeyVersion }
                for entry in roster.previousKeys where entry.accountId == peer { versions[entry.accountKey] = entry.accountKeyVersion }
            }
        }
        look()
        // A generation in between, which nothing was read of yet.
        if known.dropFirst().contains(where: { versions[$0] == nil }) {
            for generation in place.generations where !here(generation.group) { _ = try? await joined(generation.group, reading: true) }
            look()
        }
        if versions[pin] == nil, let now = try? await directory.accountKey(peer), now.key == pin { versions[pin] = now.version }
        guard let current = versions[pin], version < current else { return .newer }
        if known.contains(where: { versions[$0] == version }) { return .another }
        return known.allSatisfy { versions[$0].map { version < $0 } ?? false } ? .earlier : .passed
    }

    /// Whether another device of this account vouches for this version of the group's keys. The copies are read once a
    /// connection: an old device that comes back puts what the server lacks of them. Throws when they could not be read.
    func isVouched(_ version: UInt32, in id: Data) async throws -> Bool {
        guard let account else { return false }
        // Not asked yet since the app started: nothing can be said of it.
        guard keeps else { throw SealedFailure.unavailable }
        return try await alone(Data("vouch ".utf8) + id) {
            let group = try loaded(id), ring = try group.ringVersion()
            if let known = vouched[id], known.versions.contains(version) || (known.pass == pass && known.ring == ring) { return known.versions.contains(version) }
            let pass = pass
            let copies = try await allCopies(id).copies
            let versions = Set(try group.vouchedVersions(account: account, copies: copies))
            vouched[id] = (pass, ring, versions)
            return versions.contains(version)
        }
    }

    /// Whether this device knows the other person of a personal chat's group by the key it has there, now or before.
    /// Only in such a group does it commit, or sign the keys into the copies: its signature is what `isVouched` goes
    /// by on the account's next device, and a group the server made up must not get it.
    func knowsPeople(of id: Data) async -> Bool {
        guard let roster = try? loaded(id).roster() else { return false }
        guard roster.purpose == .conversation, let theirs = roster.accounts.first(where: { $0.accountId != me.account }) else { return true }
        try? await meet(theirs.accountId)
        return state.pins[theirs.accountId] == theirs.accountKey || state.past?[theirs.accountId]?.contains(theirs.accountKey) == true
    }
}
