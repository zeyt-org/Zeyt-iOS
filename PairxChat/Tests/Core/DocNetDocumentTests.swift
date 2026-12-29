import XCTest
@testable import PairxChatCore

/// The opening of a real document without a server: what the screen is told.
@MainActor final class DocNetDocumentTests: XCTestCase {
    final class Drive: DocDrive, @unchecked Sendable {
        let base: String
        init(base: String) { self.base = base }
        func driveBase() throws -> String { base }
        func token() throws -> String { "test-token" }
        func author() throws -> DocAuthor { DocAuthor(account: "00", device: Data(repeating: 1, count: 32)) }
        func docId(volume: Data, node: Data) throws -> Data? { Data(repeating: 2, count: 16) }
        func currentGeneration(volume: Data) throws -> UInt32 { 1 }
        func devices(volume: Data, docId: Data) throws -> [DocDevice] { [] }
        var signers: ((Data) -> DocSigner)?
        func signer(volume: Data) -> DocSigner { signers?(volume) ?? Signer() }
        func getDocBlob(volume: Data, blob: Data) throws -> Data { Data() }
        func putDocBlob(volume: Data, contents: Data) throws -> Data { Data(count: 16) }
        func sealDocEpoch(volume: Data, docId: Data, epoch: UInt32) throws -> DocSealedEpoch {
            DocSealedEpoch(record: Data(), signature: Data(), epochKey: Data(count: 32))
        }
        func openDocEpoch(volume: Data, record: Data, signature: Data) throws -> Data { Data(count: 32) }
        func bindDocNode(volume: Data, node: Data, docId: Data) throws {}
        func createDocNode(parent: String, name: String, kind: DocKind) throws -> (volume: Data, node: Data, item: String) { throw CocoaError(.featureUnsupported) }
    }

    final class Signer: DocSigner, @unchecked Sendable {
        func sign(batch: [DocToSign]) throws -> [Data] { batch.map { _ in Data(count: 64) } }
    }

    final class Store: DocLocalStore, @unchecked Sendable {
        let outbox: DocOutbox
        init(outbox: DocOutbox) { self.outbox = outbox }
        func localCopy(volume: Data, docId: Data) throws -> DocLocalCopy? { nil }
        func saveLocalCopy(_ copy: DocLocalCopy, volume: Data, docId: Data) throws {}
        func name(account: String) -> String? { nil }
    }

    private func outbox() throws -> DocOutbox {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("doc-outbox-\(UUID().uuidString).db").path
        addTeardownBlock { try? docOutboxWipe(path: path) }
        return try DocOutbox.open(path: path, key: Data(repeating: 3, count: 32))
    }

    /// Records of several volumes in one batch (docFlushAll): each signed by its own volume's signer, in the batch's order.
    func testVolumesSignerKeepsTheOrder() throws {
        final class ByVolume: DocSigner, @unchecked Sendable {
            let volume: Data
            var calls = 0
            init(_ volume: Data) { self.volume = volume }
            func sign(batch: [DocToSign]) throws -> [Data] {
                calls += 1
                return batch.map { XCTAssertEqual($0.volume, volume); return volume + Data($0.label.utf8) }
            }
        }
        let a = Data(repeating: 0xA, count: 16), b = Data(repeating: 0xB, count: 16)
        let signers = [a: ByVolume(a), b: ByVolume(b)]
        let drive = Drive(base: "http://127.0.0.1:9/drive/v1")
        drive.signers = { signers[$0]! }
        let doc = Data(repeating: 2, count: 16)
        let batch = [("1", a), ("2", b), ("3", a), ("4", b), ("5", a)].map { DocToSign(label: $0.0, header: Data(), body: Data(), volume: $0.1, docId: doc) }
        let signed = try DocVolumesSigner(drive: drive).sign(batch: batch)
        XCTAssertEqual(signed, batch.map { $0.volume + Data($0.label.utf8) })
        XCTAssertEqual(signers[a]?.calls, 1)
        XCTAssertEqual(signers[b]?.calls, 1)
    }

    /// Nothing listens on the port and nothing of it is here: the screen says «Нет сети», the document is not downloaded.
    func testOpeningWithoutNetwork() throws {
        let doc = DocNetDocument(drive: Drive(base: "http://127.0.0.1:9/drive/v1"), store: Store(outbox: try outbox()), volume: Data(repeating: 1, count: 16), docId: Data(repeating: 2, count: 16), device: .mac)
        doc.open()
        XCTAssertEqual(doc.phase, .opening)
        let done = expectation(description: "opened")
        let watch = doc.$phase.dropFirst().sink { phase in if phase != .opening { done.fulfill() } }
        wait(for: [done], timeout: 20)
        watch.cancel()
        // No copy on this device yet: «Нет сети» with «Сделать доступным без сети».
        XCTAssertEqual(doc.phase, .notDownloaded)
        doc.close()
        XCTAssertNil(doc.text)
        XCTAssertEqual(doc.unsent, 0)
    }

    /// removed while the app was closed: unsent edits keep this device's copy readable for «Сохранить
    /// копию»; nothing unsent, or no copy here, is «Нет доступа» at once.
    func testTextKeptAfterRemoval() throws {
        let text = try DocText.create(peer: docNewPeer())
        try text.replace(from: 0, to: 0, text: "Kept")
        let local = DocLocalCopy(state: try text.state(), peer: text.peer())
        let kept = DocNetDocument.textKeptAfterRemoval(unsent: 2, local: local)
        XCTAssertEqual(kept?.plainText(), text.plainText())
        XCTAssertNil(DocNetDocument.textKeptAfterRemoval(unsent: 0, local: local))
        XCTAssertNil(DocNetDocument.textKeptAfterRemoval(unsent: 2, local: nil))
    }

    /// the author of a refused record is named only when its signature checked.
    func testNamedOnlyWhenSignatureChecked() {
        for code in [DocRefusalCode.malformed, .unknownDevice, .badSignature, .deviceConflict] {
            XCTAssertFalse(DocNetDocument.signatureChecked(code))
        }
        for code in [DocRefusalCode.deviceRemoved, .staleEpoch, .equivocation, .changesMismatch] {
            XCTAssertTrue(DocNetDocument.signatureChecked(code))
        }
    }

    /// Presence carries the selection as the model's two cursors; any platform reads what another wrote.
    func testSelectionBytes() throws {
        let text = try DocText.create(peer: 3)
        try text.replace(from: 0, to: 0, text: "Hello world")
        let caret = try text.cursor(at: 5, before: false), anchor = try text.cursor(at: 0, before: false)
        let read = DocNetDocument.selection(from: DocNetDocument.selection(caret: caret, anchor: anchor))
        XCTAssertEqual(read.caret.flatMap(text.resolve), 5)
        XCTAssertEqual(read.anchor.flatMap(text.resolve), 0)
        let alone = DocNetDocument.selection(from: DocNetDocument.selection(caret: caret, anchor: nil))
        XCTAssertNotNil(alone.caret); XCTAssertNil(alone.anchor)
        // Garbage is no selection, not a crash.
        XCTAssertNil(DocNetDocument.selection(from: Data([0xff, 0xff, 1])).caret)
        XCTAssertEqual(DocNetDocument.seed("acc-1"), DocNetDocument.seed("acc-1"))
    }
}
