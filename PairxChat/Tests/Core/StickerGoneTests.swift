import XCTest
@testable import PairxChatCore

/// A sticker or a whole set its author deleted leaves the panel of everyone who had it: «Недавние» lose what the
/// library or the server no longer has, and a sticker the server calls gone is forgotten at once.
@MainActor final class StickerGoneTests: XCTestCase {
    private let fileA = "0123456789abcdef0123456789abcdef"

    private func ref(_ set: String, _ id: String) -> StickerRef { StickerRef(set: set, name: id, emoji: "🐦", file: fileA) }

    private func defaults() -> UserDefaults {
        let name = "sticker-gone-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testRecentsLoseWhatAuthorsDeleted() async throws {
        let server = StickerServerStub()
        // In the library: set «birds» keeps sticker 1, its sticker 2 was deleted.
        server.library = #"{"sets":[{"set":"birds","added":true,"stickers":[{"id":"1","file":"\#(fileA)"}]}]}"#
        // Outside the library: «gone» was deleted as a whole, «trees» keeps 5 and lost 6.
        server.sets = ["trees": #"{"set":"trees","stickers":[{"id":"5","file":"\#(fileA)"}]}"#]
        let store = StickerLibraryStore(client: server, file: nil, demo: false)
        store.refresh()
        for _ in 0..<100 where store.library.sets.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.library.sets.map(\.set), ["birds"])

        let defaults = defaults()
        for sticker in [ref("trees", "6"), ref("trees", "5"), ref("gone", "3"), ref("birds", "2"), ref("birds", "1")] { StickerRecents.used(sticker, defaults) }
        await store.pruneRecents(defaults)
        XCTAssertEqual(StickerRecents.list(defaults).map { "\($0.set)/\($0.name)" }, ["birds/1", "trees/5"])

        // Asked once a session: a second pass does not ask the server about the same sets again.
        let asked = server.asked.filter { $0 == "sticker_set" }.count
        await store.pruneRecents(defaults)
        XCTAssertEqual(server.asked.filter { $0 == "sticker_set" }.count, asked)
    }

    func testAServerFailureKeepsRecents() async {
        let server = StickerServerStub()
        server.down = true
        let store = StickerLibraryStore(client: server, file: nil, demo: false)
        let defaults = defaults()
        StickerRecents.used(ref("trees", "5"), defaults)
        await store.pruneRecents(defaults)
        XCTAssertEqual(StickerRecents.list(defaults).count, 1, "no answer is not «deleted»")
    }
}

/// A stickers server in memory: the library, sets by name (404 for any other), and what was asked.
@MainActor private final class StickerServerStub: ChatClientProtocol {
    var onState: ((ConnectionState, String) -> Void)?
    var onReady: ((String, Set<String>) -> Void)?
    var onChanged: ((ChatChange) -> Void)?
    var onPresence: ((_ user: String, _ online: Bool, _ seenAt: Double?, _ activity: AppActivity?) -> Void)?
    var onAppPresent: ((_ conversation: String, _ message: String, _ users: [String]) -> Void)?
    var onTyping: ((_ conversation: String, _ user: String, _ typing: Bool) -> Void)?
    var onCall: ((CallFrame) -> Void)?
    var onStories: ((StoryFrame) -> Void)?
    var onFriendRequest: ((FriendRequestFrame) -> Void)?
    var presenceVisible: Bool? { nil }
    var nameHidden: Bool? { nil }
    var groupPrivacy: String? { nil }
    var messagePrivacy: String? { nil }
    var movingSince: Date? { nil }
    var isConnected: Bool { true }
    var socketID: Int { 1 }
    func supports(_ feature: String) -> Bool { feature == "sticker_sets" }
    func setAppActive(_ active: Bool) {}
    func start() {}
    func stop() {}
    func networkChanged(probeTimeout: TimeInterval) {}

    var library = #"{"sets":[]}"#
    var sets: [String: String] = [:]
    var down = false
    var asked: [String] = []

    func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        asked.append(op)
        if down { throw ChatError.transport("down") }
        let json: String
        switch op {
        case "sticker_library": json = library
        case "sticker_set":
            guard let found = sets[params["set"] as? String ?? ""] else { throw ChatError.server(code: 404, message: "Набор недоступен.") }
            json = found
        default: json = "{}"
        }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
