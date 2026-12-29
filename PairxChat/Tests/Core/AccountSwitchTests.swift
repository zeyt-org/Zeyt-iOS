import XCTest
@testable import PairxChatCore

/// The account opened last and the one opening now: whose keys, «Файлы» and documents go.
final class AccountSwitchTests: XCTestCase {
    func testFirstAccountOnThePhoneErasesNothingAndIsRemembered() {
        XCTAssertEqual(AccountSwitch.opening("a", previous: nil, preview: false), .init(forget: nil, remember: "a"))
    }
    func testTheSameAccountAgainErasesNothing() {
        // A → refused session → A: the keys of A stay (a refusal may be wrong; the history is the person's).
        XCTAssertEqual(AccountSwitch.opening("a", previous: "a", preview: false), .init(forget: nil, remember: "a"))
    }
    func testAnotherAccountErasesThePreviousOnesFirst() {
        // A → refused session → B: what is left of A goes before B's shell opens.
        XCTAssertEqual(AccountSwitch.opening("b", previous: "a", preview: false), .init(forget: "a", remember: "b"))
    }
    func testTheDemonstrationNeitherErasesNorIsRemembered() {
        XCTAssertEqual(AccountSwitch.opening("preview", previous: "a", preview: true), .init(forget: nil, remember: nil))
        XCTAssertEqual(AccountSwitch.opening("preview", previous: nil, preview: true), .init(forget: nil, remember: nil))
    }
    func testAnEmptyIdIsNoAccount() {
        XCTAssertEqual(AccountSwitch.opening("", previous: "a", preview: false), .init(forget: nil, remember: nil))
        XCTAssertEqual(AccountSwitch.opening("b", previous: "", preview: false), .init(forget: nil, remember: "b"))
    }

    func testOpeningAnAccountSweepsEveryOtherAccountsKeysAndKeepsItsOwn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        func folder(_ account: String) -> URL { directory.appendingPathComponent(KeysAPI.hex(Data(account.utf8)), isDirectory: true) }
        for account in ["a", "old-1", "old-2"] { try FileManager.default.createDirectory(at: folder(account), withIntermediateDirectories: true) }
        let unknown = directory.appendingPathComponent("not-an-account")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
        var cleared: [String] = []
        let swept = AccountSwitch.sweepKeys(opening: "a", preview: false, directory: directory, vault: ["a", "old-2", "keychain-only"]) { cleared.append($0) }
        // Two foreign folders gone, its own in place; a Keychain item with no folder goes too.
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder("old-1").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder("old-2").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder("a").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
        XCTAssertEqual(swept, ["keychain-only", "old-1", "old-2"])
        XCTAssertEqual(cleared.sorted(), ["keychain-only", "old-1", "old-2"])
    }
    func testTheDemonstrationSweepsNothing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = directory.appendingPathComponent(KeysAPI.hex(Data("b".utf8)), isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertTrue(AccountSwitch.sweepKeys(opening: "preview", preview: true, directory: directory, vault: ["b"]) { _ in XCTFail() }.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }
    func testARefusedSessionKeepsTheKeysForTheSameAccountSigningInAgain() throws {
        XCTAssertTrue(AccountSwitch.SignOut.sessionRefused.keepsKeys)
        XCTAssertFalse(AccountSwitch.SignOut.byPerson.keepsKeys)
        XCTAssertFalse(AccountSwitch.SignOut.accountDeleted.keepsKeys)
        // Refused while used: nothing of the keys is erased; then the same account opens — its folder stays.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let own = directory.appendingPathComponent(KeysAPI.hex(Data("a".utf8)), isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        XCTAssertEqual(AccountSwitch.opening("a", previous: "a", preview: false).forget, nil)
        XCTAssertTrue(AccountSwitch.sweepKeys(opening: "a", preview: false, directory: directory, vault: ["a"]) { _ in XCTFail() }.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.path))
    }
}

/// Another account opens while the keys of an earlier one's protected chats are here: the person is asked, and nothing of
/// them goes before the answer (AccountSwitch.admit).
final class EarlierKeysTests: XCTestCase {
    /// The phone as it stays between launches: the folders of the keys and the Keychain's items.
    private final class Phone {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        var items: [String: AccountKeys] = [:]
        /// The list of items, or one of them, cannot be read.
        var listClosed = false
        var closed: Set<String> = []
        var cleared: [String] = []
        var last: String?

        func folder(_ account: String) -> URL { directory.appendingPathComponent(KeysAPI.hex(Data(account.utf8)), isDirectory: true) }
        func hasFolder(_ account: String) -> Bool { FileManager.default.fileExists(atPath: folder(account).path) }
        func keep(_ account: String, _ change: (inout AccountKeys) -> Void) throws {
            try FileManager.default.createDirectory(at: folder(account), withIntermediateDirectories: true)
            var keys = AccountKeys(accountID: account)
            change(&keys)
            items[account] = keys
        }
        /// As AppSession.enter: the account is remembered only once it opens.
        func enter(_ account: String, agreed: Bool = false, preview: Bool = false) -> AccountSwitch.Entry {
            let entry = AccountSwitch.admit(opening: account, previous: last, agreed: agreed, preview: preview, directory: directory, accounts: {
                if self.listClosed { throw CocoaError(.fileReadUnknown) }
                return self.items.keys.sorted()
            }, load: {
                if self.closed.contains($0) { throw CocoaError(.fileReadUnknown) }
                return self.items[$0]
            }, clear: { self.cleared.append($0); self.items[$0] = nil })
            if case .opens = entry, !preview { last = account }
            return entry
        }
        deinit { try? FileManager.default.removeItem(at: directory) }
    }
    private func device(_ account: String) -> DeviceKeys {
        DeviceKeys(accountID: account, accountSeed: Data(repeating: 1, count: 32), accountKeyVersion: 1, deviceID: Data(repeating: 2, count: 16),
                   cert: Data([3]), storageKey: Data(repeating: 4, count: 32))
    }
    /// A phone whose account «a» was confirmed, and its session ended by the server.
    private func confirmed() throws -> Phone {
        let phone = Phone()
        try phone.keep("a") { $0.current = device("a") }
        phone.last = "a"
        return phone
    }
    private func assertWhole(_ phone: Phone, _ message: String = "", line: UInt = #line) {
        XCTAssertNotNil(phone.items["a"], message, line: line)
        XCTAssertTrue(phone.hasFolder("a"), message, line: line)
        XCTAssertEqual(phone.cleared, [], message, line: line)
        XCTAssertEqual(phone.last, "a", message, line: line)
    }

    func testAnotherAccountAsksBeforeTheKeysGo() throws {
        let phone = try confirmed()
        XCTAssertEqual(phone.enter("b"), .asks(sure: true))
        assertWhole(phone)
    }
    func testAgreeingErasesThemAndOpens() throws {
        let phone = try confirmed()
        XCTAssertEqual(phone.enter("b"), .asks(sure: true))
        XCTAssertEqual(phone.enter("b", agreed: true), .opens(swept: ["a"]))
        XCTAssertNil(phone.items["a"])
        XCTAssertFalse(phone.hasFolder("a"))
        XCTAssertEqual(phone.last, "b")
        XCTAssertEqual(phone.enter("b"), .opens(swept: []), "the next launch does not ask")
    }
    func testAnAppKilledWhileAskingAsksAgainAndErasesNothing() throws {
        let phone = try confirmed()
        // Each launch starts from what the phone keeps: the answer was never given.
        for launch in 1...3 {
            XCTAssertEqual(phone.enter("b"), .asks(sure: true), "launch \(launch)")
            assertWhole(phone, "launch \(launch)")
        }
    }
    func testCancellingLeavesTheEarlierAccountAsItWas() throws {
        let phone = try confirmed()
        let before = phone.items["a"]
        XCTAssertEqual(phone.enter("b"), .asks(sure: true))
        // «Отменить» signs out of «b», of which nothing is here; then the earlier account signs in again.
        assertWhole(phone)
        XCTAssertEqual(phone.enter("a"), .opens(swept: []))
        XCTAssertEqual(phone.items["a"], before)
        assertWhole(phone)
        XCTAssertEqual(phone.enter("b"), .asks(sure: true), "and another account is asked about again")
    }
    func testADeviceSetAsideCountsToo() throws {
        let phone = Phone()
        try phone.keep("a") { $0.past = [device("a")] }
        XCTAssertEqual(phone.enter("b"), .asks(sure: true))
        XCTAssertNotNil(phone.items["a"])
    }
    func testKeysOfADeviceNeverConfirmedGoWithoutAsking() throws {
        let phone = Phone()
        try phone.keep("a") { $0.staged = device("a") }
        phone.last = "a"
        XCTAssertEqual(phone.enter("b"), .opens(swept: ["a"]))
        XCTAssertNil(phone.items["a"])
    }
    func testAFolderWithoutItsKeyIsNothingToLose() throws {
        let phone = try confirmed()
        phone.items = [:]
        XCTAssertEqual(phone.enter("b"), .opens(swept: ["a"]))
        XCTAssertFalse(phone.hasFolder("a"))
    }
    func testAnItemWithoutAFolderAsks() throws {
        // The app was installed again: the Keychain outlived its files, and the account key is there.
        let phone = try confirmed()
        try FileManager.default.removeItem(at: phone.directory)
        phone.last = nil
        XCTAssertEqual(phone.enter("b"), .asks(sure: true))
        XCTAssertNotNil(phone.items["a"])
    }
    func testAnUnreadableKeychainIsNotNothingToLose() throws {
        let list = try confirmed()
        list.listClosed = true
        list.items = [:]
        XCTAssertEqual(list.enter("b"), .asks(sure: false), "the list was not read")
        XCTAssertTrue(list.hasFolder("a"))
        let item = try confirmed()
        item.closed = ["a"]
        XCTAssertEqual(item.enter("b"), .asks(sure: false), "the item was not read")
        assertWhole(item)
        // Nothing is known, not even who was here last.
        let nobody = Phone()
        nobody.listClosed = true
        XCTAssertEqual(nobody.enter("b"), .asks(sure: false))
    }
    func testTheSameAccountOpensWithAnUnreadableKeychainAndNothingIsErased() throws {
        let phone = try confirmed()
        try phone.keep("c") { $0.current = device("c") }
        phone.listClosed = true
        phone.closed = ["c"]
        XCTAssertEqual(phone.enter("a"), .opens(swept: []))
        XCTAssertTrue(phone.hasFolder("c"))
        XCTAssertNotNil(phone.items["c"])
        assertWhole(phone)
    }
    func testTheDemonstrationNeitherAsksNorErases() throws {
        let phone = try confirmed()
        XCTAssertEqual(phone.enter("preview", preview: true), .opens(swept: []))
        assertWhole(phone)
    }
    func testTheFirstAccountIsNotAsked() {
        XCTAssertEqual(Phone().enter("a"), .opens(swept: []))
    }
}
