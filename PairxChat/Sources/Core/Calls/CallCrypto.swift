import Foundation
import CryptoKit

public enum CallCryptoError: Error, Equatable { case badKey, badBox, commitmentMismatch }

/// End-to-end keys of one call on this device.
///
/// Each device makes an ephemeral X25519 pair for the call and a random frame key it encrypts its media with.
/// It first publishes a commitment (SHA-256 of its public key) and reveals the key only after it has seen the
/// peer's commitment, so a server in the middle cannot try keys until the emoji match. Frame keys travel to each
/// participant separately: X25519 → HKDF-SHA256 → AES-GCM, bound to the call, both identities and the key index.
/// Nothing is stored: the keys live as long as the call screen.
public struct CallCrypto {
    public let callID: String
    public let identity: String
    private let agreement: Curve25519.KeyAgreement.PrivateKey
    public private(set) var frameKey: Data
    /// Index in LiveKit's key ring; a rotated key goes to the next slot so frames in flight still decrypt.
    public private(set) var keyIndex: Int
    public static let ringSize = 16
    /// The slots a rotated pairwise key goes through in this build: 0–7. Slots 8–15 are the call's MLS keys, so a change of
    /// mode never overwrites a slot the sender still encrypts with. Earlier builds
    /// go through all 16, and their boxes are still taken (`CallKeyAttributes.decodeBox`).
    public static let pairwiseSlots = 8

    public init(callID: String, identity: String) {
        self.callID = callID; self.identity = identity
        agreement = Curve25519.KeyAgreement.PrivateKey()
        frameKey = Self.randomKey(); keyIndex = 0
    }

    /// Fixed keys, for the vectors shared with Android and zeyt-calls.
    init(callID: String, identity: String, privateKey: Data, frameKey: Data) throws {
        self.callID = callID; self.identity = identity
        agreement = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        self.frameKey = frameKey; keyIndex = 0
    }

    public var publicKey: Data { agreement.publicKey.rawRepresentation }
    public var commitment: String { Self.commitment(of: publicKey) }
    public static func commitment(of key: Data) -> String { Data(SHA256.hash(data: key)).base64EncodedString() }

    /// A new frame key after the room changes: whoever left cannot follow the call, whoever joined cannot read back.
    public mutating func rotate() {
        frameKey = Self.randomKey()
        keyIndex = (keyIndex + 1) % Self.pairwiseSlots
    }

    /// My frame key sealed for one participant.
    public func seal(for recipient: String, publicKey peer: Data) throws -> Data {
        let key = try channel(sender: identity, recipient: recipient, peer: peer)
        guard let box = try AES.GCM.seal(frameKey, using: key, authenticating: aad(sender: identity, recipient: recipient, index: keyIndex)).combined else { throw CallCryptoError.badBox }
        return box
    }

    /// A participant's frame key sealed for me.
    public func open(_ box: Data, from sender: String, publicKey peer: Data, index: Int) throws -> Data {
        let key = try channel(sender: sender, recipient: identity, peer: peer)
        do {
            let opened = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: aad(sender: sender, recipient: identity, index: index))
            guard opened.count == 32 else { throw CallCryptoError.badBox }
            return opened
        } catch { throw CallCryptoError.badBox }
    }

    /// Whom I admit to the call, sealed for one participant: the same pairwise
    /// secret as a frame key's, under a name of its own, so the media server can neither read nor write it. `version` only
    /// grows: an older list played back is ignored.
    public func sealRoster(_ users: [String], version: Int, for recipient: String, publicKey peer: Data) throws -> Data {
        let key = try channel(sender: identity, recipient: recipient, peer: peer, purpose: "pairx-call-roster")
        let body = try JSONSerialization.data(withJSONObject: ["v": version, "u": users.sorted()])
        guard let box = try AES.GCM.seal(body, using: key, authenticating: rosterAAD(sender: identity, recipient: recipient)).combined else { throw CallCryptoError.badBox }
        return box
    }

    /// A participant's list sealed for me.
    public func openRoster(_ box: Data, from sender: String, publicKey peer: Data) throws -> (version: Int, users: [String]) {
        let key = try channel(sender: sender, recipient: identity, peer: peer, purpose: "pairx-call-roster")
        guard let sealed = try? AES.GCM.SealedBox(combined: box),
              let opened = try? AES.GCM.open(sealed, using: key, authenticating: rosterAAD(sender: sender, recipient: identity)),
              let body = try? JSONSerialization.jsonObject(with: opened) as? [String: Any],
              let version = body["v"] as? Int, let users = body["u"] as? [String], users.count <= 64 else { throw CallCryptoError.badBox }
        return (version, users)
    }

    /// That this device takes MLS calls, sealed for one participant: published while the
    /// call keys pairwise. A recipient that opens it while the sender's open attributes lack `call.mls` sees that the server
    /// hid it, and leaves.
    public func sealMode(for recipient: String, publicKey peer: Data) throws -> Data {
        try sealMode(for: recipient, publicKey: peer, nonce: AES.GCM.Nonce())
    }

    func sealMode(for recipient: String, publicKey peer: Data, nonce: AES.GCM.Nonce) throws -> Data {
        let key = try channel(sender: identity, recipient: recipient, peer: peer, purpose: "pairx-call-mode")
        guard let box = try AES.GCM.seal(Self.modeWord, using: key, nonce: nonce, authenticating: modeAAD(sender: identity, recipient: recipient)).combined else { throw CallCryptoError.badBox }
        return box
    }

    /// Whether a participant's flag sealed for me says `mls`.
    public func openMode(_ box: Data, from sender: String, publicKey peer: Data) -> Bool {
        guard let key = try? channel(sender: sender, recipient: identity, peer: peer, purpose: "pairx-call-mode"),
              let sealed = try? AES.GCM.SealedBox(combined: box),
              let opened = try? AES.GCM.open(sealed, using: key, authenticating: modeAAD(sender: sender, recipient: identity)) else { return false }
        return opened == Self.modeWord
    }

    private static let modeWord = Data("mls".utf8)
    private func modeAAD(sender: String, recipient: String) -> Data { Data("\(callID)|mode|\(sender)|\(recipient)".utf8) }

    /// The four emoji both sides compare: from the call and every revealed public key.
    public static func emoji(callID: String, keys: [Data]) -> [String] {
        var input = Data(callID.utf8)
        for key in keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) { input.append(key) }
        let digest = Array(SHA256.hash(data: input))
        var bits: UInt64 = 0
        for byte in digest.prefix(8) { bits = bits << 8 | UInt64(byte) }
        return (0..<4).map { emojiSet[Int(bits >> UInt64(58 - $0 * 6) & 63)] }
    }

    /// 64 pictures that are easy to tell apart and to name aloud; 4 of them carry 24 bits.
    public static let emojiSet = ["🐶", "🐱", "🦊", "🐻", "🐼", "🐨", "🐯", "🦁", "🐮", "🐷", "🐸", "🐵", "🐔", "🐧", "🐦", "🦉",
                                  "🐴", "🦄", "🐝", "🦋", "🐢", "🐙", "🐬", "🐳", "🌵", "🌲", "🍀", "🌻", "🌙", "⭐️", "🔥", "❄️",
                                  "🌈", "☀️", "🍎", "🍋", "🍉", "🍇", "🍓", "🍒", "🍑", "🥕", "🌽", "🍄", "🎁", "🎈", "⚽️", "🏀",
                                  "🎸", "🎹", "🚀", "✈️", "🚲", "⛵️", "⏰", "💡", "🔑", "🔔", "📚", "✏️", "🎧", "📷", "⚓️", "🧲"]

    private func channel(sender: String, recipient: String, peer: Data, purpose: String = "pairx-call-frame-key") throws -> SymmetricKey {
        guard let peerKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer) else { throw CallCryptoError.badKey }
        let secret = try agreement.sharedSecretFromKeyAgreement(with: peerKey)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(callID.utf8),
                                              sharedInfo: Data("\(purpose)|\(sender)|\(recipient)".utf8), outputByteCount: 32)
    }

    private func rosterAAD(sender: String, recipient: String) -> Data { Data("\(callID)|roster|\(sender)|\(recipient)".utf8) }

    private func aad(sender: String, recipient: String, index: Int) -> Data { Data("\(callID)|\(sender)|\(recipient)|\(index)".utf8) }

    private static func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
}

/// What a participant publishes about its keys in its media-room attributes. Attributes travel on the
/// control channel, which the media encryption does not cover, so key exchange never waits for the keys it sets up.
public enum CallKeyAttributes {
    public static let commitment = "e2ee.c"
    public static let publicKey = "e2ee.k"
    /// `e2ee.b.<recipient identity>` → `<index>:<base64 sealed frame key>`.
    public static let boxPrefix = "e2ee.b."
    /// A stamp that grows each time a participant sends its keys again because someone has not keyed it yet (CallStore).
    public static let resend = "e2ee.r"
    /// "1" while a moderator keeps this participant's microphone off: moderators see whom to give it back to.
    public static let muted = "muted"
    /// "1" while a moderator keeps this participant's sound off («Отключить звук»): moderators see whom to give it back to.
    public static let deafened = "deafened"
    /// "1": this device decodes H.265 in hardware, so others' cameras may send it H.265.
    public static let videoH265 = "video.h265"

    /// `e2ee.m.<recipient identity>` → base64 of whom this participant admits to the call, sealed for the recipient
    /// (`CallCrypto.sealRoster`).
    public static let rosterPrefix = "e2ee.m."
    /// "1": this device takes people being added to its personal call. One that does not lets exactly one other person in.
    public static let party = "call.add"
    /// "1": this device takes MLS calls: the room keys with the call's MLS group once everyone says so.
    public static let mls = "call.mls"
    /// `call.mls.m`: the list of a call people were added to, as a message of the call's MLS group (one for everyone), base64.
    public static let mlsRoster = "call.mls.m"
    /// `e2ee.v.<recipient identity>` → base64 of `CallCrypto.sealMode`: this device takes MLS calls.
    public static let modePrefix = "e2ee.v."
    public static func mode(for recipient: String) -> String { modePrefix + recipient }

    public static func box(for recipient: String) -> String { boxPrefix + recipient }
    public static func roster(for recipient: String) -> String { rosterPrefix + recipient }
    public static func encodeBox(index: Int, _ box: Data) -> String { "\(index):\(box.base64EncodedString())" }
    public static func decodeBox(_ value: String) -> (index: Int, box: Data)? {
        let parts = value.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let index = Int(parts[0]), (0..<CallCrypto.ringSize).contains(index), let box = Data(base64Encoded: String(parts[1])) else { return nil }
        return (index, box)
    }
}
