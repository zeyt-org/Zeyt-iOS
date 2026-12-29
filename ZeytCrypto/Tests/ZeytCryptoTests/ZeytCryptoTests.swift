import XCTest
@testable import ZeytCrypto

/// The boundary itself, against the Mac's build of the same library: a file goes through the media storage's encryption
/// and back, and two people of one call agree on its key.
final class ZeytCryptoTests: XCTestCase {
    func testAFileComesBackAsItWasAndAnotherObjectIsRefused() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-crypto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("plain"), sealed = dir.appendingPathComponent("sealed"), opened = dir.appendingPathComponent("opened")
        let content = Data((0..<200_000).map { UInt8($0 % 251) })
        try content.write(to: plain)

        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        XCTAssertEqual(file.size, 200_000)
        XCTAssertEqual(file.ciphertextSize, UInt64(try Data(contentsOf: sealed).count))
        try mediaDecryptFile(key: file.key, sha256: file.sha256, size: file.size, source: sealed.path, destination: opened.path)
        XCTAssertEqual(try Data(contentsOf: opened), content)

        try FileManager.default.removeItem(at: opened)
        var other = file.sha256; other[0] &+= 1
        XCTAssertThrowsError(try mediaDecryptFile(key: file.key, sha256: other, size: file.size, source: sealed.path, destination: opened.path)) { error in
            guard case MediaError.Digest = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.path), "nothing is left of a refused file")
    }

    func testTwoPeopleOfACallAgreeOnItsKey() throws {
        let anna = try CallKeys(callId: "call", identity: "1:a")
        let boris = try CallKeys(callId: "call", identity: "2:b")
        let sealed = try anna.sealFor(recipient: "2:b", peer: try boris.publicKey())
        XCTAssertEqual(try boris.openFrom(sealed: sealed, sender: "1:a", peer: try anna.publicKey(), index: try anna.keyIndex()), try anna.frameKey())
        let keys = [try anna.publicKey(), try boris.publicKey()]
        XCTAssertEqual(callEmoji(callId: "call", keys: keys), callEmoji(callId: "call", keys: keys))
        XCTAssertEqual(callEmoji(callId: "call", keys: keys).count, 4)
    }
}
