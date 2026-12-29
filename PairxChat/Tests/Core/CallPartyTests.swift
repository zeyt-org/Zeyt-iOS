import XCTest
@testable import PairxChatCore

/// A media room in memory: every device hears who comes, who goes and what each publishes, as LiveKit tells them.
@MainActor private final class Room {
    private(set) var order: [String] = []
    private var devices: [String: RoomMedia] = [:]
    private(set) var published: [String: [String: String]] = [:]
    /// Identities whose attributes reach nobody: a device that says nothing back.
    var silent: Set<String> = []

    func enter(_ device: RoomMedia) {
        let identity = device.identity
        for other in order {
            devices[other]?.onEvent?(.joined(identity: identity, attributes: [:]))
            device.onEvent?(.joined(identity: other, attributes: silent.contains(other) ? [:] : published[other] ?? [:]))
        }
        order.append(identity)
        devices[identity] = device
        published[identity] = [:]
    }

    func leave(_ identity: String) {
        guard devices.removeValue(forKey: identity) != nil else { return }
        order.removeAll { $0 == identity }
        published[identity] = nil
        for other in order { devices[other]?.onEvent?(.left(identity: identity)) }
    }

    func publish(_ identity: String, _ values: [String: String]) {
        guard devices[identity] != nil else { return }
        var kept = published[identity] ?? [:]
        for (key, value) in values { kept[key] = value.isEmpty ? nil : value }
        published[identity] = kept
        guard !silent.contains(identity) else { return }
        for other in order where other != identity { devices[other]?.onEvent?(.attributes(identity: identity, attributes: kept)) }
    }
}

@MainActor private final class RoomMedia: CallMedia {
    var onEvent: ((CallMediaEvent) -> Void)?
    let room: Room
    private(set) var identity = ""
    private(set) var keys: [String: Data] = [:]
    init(_ room: Room) { self.room = room }
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        self.identity = identity
        room.enter(self)
    }
    func disconnect() { room.leave(identity) }
    func setMicrophone(_ on: Bool) async {}
    func setCamera(_ on: Bool) async {}
    func switchCamera() async {}
    func setSpeaker(_ on: Bool) {}
    func publish(attributes: [String: String]) async { room.publish(identity, attributes) }
    func setFrameKey(_ key: Data, index: Int, for identity: String) { keys[identity] = key }
}

/// The calls service as one device sees it; `call_add` answers what the test set.
@MainActor private final class PartyService: CallService {
    var onFrame: ((CallFrame) -> Void)?
    let user: String
    var call: CallInfo
    var added: [[String]] = []
    var answer: ((CallInfo, [String]) -> CallAdded)?
    var grouped: [[String]] = []
    var groupAnswer: (([String]) -> CallAdded)?
    private(set) var left = 0
    private(set) var declined = 0
    init(user: String, call: CallInfo) { self.user = user; self.call = call }
    func start(conversation: String, video: Bool, requestID: String) async throws -> CallInfo { call }
    func get(call: String) async throws -> CallInfo { self.call }
    func join(call: String) async throws -> CallJoin { CallJoin(url: "wss://room", token: "t", identity: "\(user):d") }
    func decline(call: String, busy: Bool) async throws { declined += 1 }
    func leave(call: String) async throws { left += 1 }
    func end(call: String) async throws { left += 1 }
    func mute(call: String, identity: String, allow: Bool, deafen: Bool) async throws {}
    func setApp(call: CallInfo, app: CallApp?) async throws -> CallInfo { call }
    func invite(call: String, users: [String]) async throws -> [String] { [] }
    func kick(call: String, user: String) async throws {}
    func move(call: String, user: String, to: String) async throws {}
    func add(call: String, users: [String]) async throws -> CallAdded {
        added.append(users)
        if let answer { return answer(self.call, users) }
        return CallAdded(call: PartyTests.party(self.call, people: ["101", "102"], ringing: users), added: users)
    }
    func group(users: [String], video: Bool, requestID: String) async throws -> CallAdded {
        grouped.append(users)
        if let groupAnswer { return groupAnswer(users) }
        var ringing = PartyTests.party(self.call, people: [user], ringing: users, mine: "joined")
        ringing.state = "ringing"
        return CallAdded(call: ringing, added: users)
    }
}

@MainActor final class PartyTests: XCTestCase {
    private func wait(_ timeout: TimeInterval = 3, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    static func party(_ call: CallInfo, people: [String], ringing: [String], mine: String? = nil) -> CallInfo {
        var info = call
        info.kind = .party; info.state = "active"
        info.people = people.map { VoicePerson(id: $0, name: "P\($0)") }
        info.ringing = ringing.map { VoicePerson(id: $0, name: "P\($0)") }
        info.mine = mine
        return info
    }

    private let direct = CallInfo(id: "c1", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "101")

    private func quick(_ store: CallStore, adds: Bool = true) {
        store.linger = 0; store.rotationDelay = 0.01; store.keyActivationDelay = 0.01; store.resendInterval = 0.05
        store.canAddPeople = adds
    }

    /// 101 calls 102 and both are in the call, protected.
    private func talking(_ room: Room, callerAdds: Bool = true, calleeAdds: Bool = true) async -> (a: CallStore, b: CallStore, sa: PartyService, sb: PartyService, ma: RoomMedia, mb: RoomMedia) {
        let (sa, sb) = (PartyService(user: "101", call: direct), PartyService(user: "102", call: direct))
        let (ma, mb) = (RoomMedia(room), RoomMedia(room))
        let a = CallStore(placing: .direct, conversation: "201", title: "B", avatarURL: nil, video: false, selfID: "101", peer: "102", service: sa, media: ma)
        let b = CallStore(incoming: direct, title: "A", avatarURL: nil, selfID: "102", service: sb, media: mb)
        quick(a, adds: callerAdds); quick(b, adds: calleeAdds)
        a.begin()
        b.accept()
        await wait { a.phase == .active && b.phase == .active && a.secure && b.secure }
        XCTAssertEqual(a.phase, .active)
        XCTAssertEqual(b.phase, .active)
        return (a, b, sa, sb, ma, mb)
    }

    /// 103 is rung into the call 101 added them to, and answers.
    private func joining(_ room: Room, user: String = "103", from: String = "101") async -> (c: CallStore, sc: PartyService, mc: RoomMedia) {
        let ringing = Self.party(direct, people: ["101", "102"], ringing: [user], mine: "ringing")
        let sc = PartyService(user: user, call: ringing)
        let mc = RoomMedia(room)
        let c = CallStore(incoming: ringing, title: "A", avatarURL: nil, selfID: user, from: from, service: sc, media: mc)
        quick(c)
        XCTAssertEqual(c.kind, .party)
        c.accept()
        return (c, sc, mc)
    }

    func testRosterOpensOnlyForItsRecipientFromItsSender() throws {
        let a = CallCrypto(callID: "c", identity: "1:a"), b = CallCrypto(callID: "c", identity: "2:b"), e = CallCrypto(callID: "c", identity: "3:e")
        let box = try a.sealRoster(["3", "2"], version: 4, for: "2:b", publicKey: b.publicKey)
        let list = try b.openRoster(box, from: "1:a", publicKey: a.publicKey)
        XCTAssertEqual(list.version, 4)
        XCTAssertEqual(list.users, ["2", "3"])
        XCTAssertThrowsError(try e.openRoster(box, from: "1:a", publicKey: a.publicKey), "not for them")
        XCTAssertThrowsError(try b.openRoster(box, from: "3:e", publicKey: e.publicKey), "not from them")
        XCTAssertThrowsError(try CallCrypto(callID: "other", identity: "2:b").openRoster(box, from: "1:a", publicKey: a.publicKey), "another call")
        // A frame key's box is not a list, and a list is not a frame key.
        let frameKey = try a.seal(for: "2:b", publicKey: b.publicKey)
        XCTAssertThrowsError(try b.openRoster(frameKey, from: "1:a", publicKey: a.publicKey))
        XCTAssertThrowsError(try b.open(box, from: "1:a", publicKey: a.publicKey, index: a.keyIndex))
    }

    func testAPersonIsAddedAndEveryoneHearsEveryone() async throws {
        let room = Room()
        let (a, b, sa, _, ma, mb) = await talking(room)
        XCTAssertTrue(a.mayAdd && b.mayAdd)
        XCTAssertEqual(a.kind, .direct)

        let result = try await a.add(["103", "102", "101", "103"])
        XCTAssertEqual(sa.added, [["103"]], "once, and nobody who is here")
        XCTAssertEqual(result.added, ["103"])
        XCTAssertEqual(a.kind, .party)
        XCTAssertEqual(b.kind, .party, "from the list sealed for them, before the server said a word")
        XCTAssertEqual(a.ringing.map(\.id), ["103"])
        XCTAssertEqual(a.phase, .active)
        XCTAssertEqual(a.status(), CallText.status(.active, video: false, group: false, connectedFor: a.elapsed()), "still a call, not a video chat")

        let (c, _, mc) = await joining(room)
        await wait { [a, b, c].allSatisfy { $0.remotes.count == 2 && $0.secure && $0.phase == .active } }
        for store in [a, b, c] {
            XCTAssertEqual(store.remotes.count, 2)
            XCTAssertTrue(store.secure)
            XCTAssertEqual(store.phase, .active)
        }
        XCTAssertEqual(Set(c.remotes.map(\.userID)), ["101", "102"], "102 by the list of 101, who added me")
        // Each decrypts the others with the key their frames use now.
        await wait { ma.keys["103:d"] == mc.keys["103:d"] && mb.keys["103:d"] == mc.keys["103:d"] && mc.keys["101:d"] == ma.keys["101:d"] && mc.keys["102:d"] == mb.keys["102:d"] }
        XCTAssertEqual(ma.keys["103:d"], mc.keys["103:d"])
        XCTAssertEqual(mb.keys["103:d"], mc.keys["103:d"])
        XCTAssertEqual(mc.keys["101:d"], ma.keys["101:d"])
        XCTAssertEqual(mc.keys["102:d"], mb.keys["102:d"])
        XCTAssertEqual(a.emoji, b.emoji)
        XCTAssertEqual(a.emoji, c.emoji)

        // One goes: the others talk on, and nobody ends the call for them.
        b.hangUp()
        await wait { a.remotes.count == 1 && c.remotes.count == 1 }
        XCTAssertEqual(a.phase, .active)
        XCTAssertEqual(c.phase, .active)
        XCTAssertEqual(a.remotes.map(\.userID), ["103"])
    }

    /// The server puts a listener into the room of a call people were added to. Nobody named them: they are not there.
    func testWhoeverIsOnNobodysListGetsNoKey() async throws {
        let room = Room()
        let (a, b, _, _, _, _) = await talking(room)
        _ = try await a.add(["103"])
        let (c, _, _) = await joining(room)
        await wait { a.remotes.count == 2 && a.secure }

        // A stranger, and a second device «of 103» while theirs is in the call.
        for identity in ["666:x", "103:other"] {
            let media = RoomMedia(room)
            let crypto = CallCrypto(callID: "c1", identity: identity)
            try await media.connect(url: "", token: "", identity: identity, microphone: true, camera: false)
            await media.publish(attributes: [CallKeyAttributes.commitment: crypto.commitment, CallKeyAttributes.publicKey: crypto.publicKey.base64EncodedString()])
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        for store in [a, b, c] {
            XCTAssertEqual(store.phase, .active, "the call goes on")
            XCTAssertEqual(store.remotes.count, 2, "and they are not in it")
        }
        for owner in ["101:d", "102:d", "103:d"] {
            let mine = room.published[owner] ?? [:]
            for identity in ["666:x", "103:other"] {
                XCTAssertNil(mine[CallKeyAttributes.box(for: identity)], "\(owner) sealed no key for \(identity)")
                XCTAssertNil(mine[CallKeyAttributes.roster(for: identity)])
            }
        }
    }

    /// Someone left the room and «came back» with other keys while still on the list: not the person whose key was seen.
    func testAnotherKeyUnderAKnownNameIsNotLetIn() async throws {
        let room = Room()
        let (a, b, _, _, _, _) = await talking(room)
        defer { withExtendedLifetime(b) {} }
        _ = try await a.add(["103"])
        let (c, _, mc) = await joining(room)
        await wait { a.remotes.count == 2 && a.secure }
        XCTAssertEqual(c.phase, .active)
        // Their device drops out of the room without leaving the call, and a forged one takes its name.
        room.leave("103:d")
        await wait { a.remotes.count == 1 }
        let forged = RoomMedia(room)
        let crypto = CallCrypto(callID: "c1", identity: "103:d")
        try await forged.connect(url: "", token: "", identity: "103:d", microphone: true, camera: false)
        await forged.publish(attributes: [CallKeyAttributes.commitment: crypto.commitment, CallKeyAttributes.publicKey: crypto.publicKey.base64EncodedString()])
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(a.phase, .active)
        XCTAssertEqual(a.remotes.map(\.userID), ["102"])
        XCTAssertNil(room.published["101:d"]?[CallKeyAttributes.box(for: "103:d")])
    }

    /// The server may take people out of the call, never put them in.
    func testTheServerTakesPeopleOutButPutsNobodyIn() async throws {
        let room = Room()
        let (a, b, sa, _, _, _) = await talking(room)
        _ = try await a.add(["103"])
        let (c, _, _) = await joining(room)
        await wait { a.remotes.count == 2 && a.secure && b.remotes.count == 2 }
        // It names someone nobody added: a device under that name stays out.
        let lying = Self.party(direct, people: ["101", "102", "103", "104"], ringing: [])
        sa.onFrame?(CallFrame(event: "updated", call: lying))
        let media = RoomMedia(room)
        let crypto = CallCrypto(callID: "c1", identity: "104:d")
        try await media.connect(url: "", token: "", identity: "104:d", microphone: true, camera: false)
        await media.publish(attributes: [CallKeyAttributes.commitment: crypto.commitment, CallKeyAttributes.publicKey: crypto.publicKey.base64EncodedString()])
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(a.remotes.count, 2)
        XCTAssertNil(room.published["101:d"]?[CallKeyAttributes.box(for: "104:d")])
        // It says 103 left while their device is still in the room: no further key of mine is theirs.
        sa.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102"], ringing: [])))
        await wait { a.remotes.count == 1 && room.published["101:d"]?[CallKeyAttributes.box(for: "103:d")] == nil }
        XCTAssertEqual(a.remotes.map(\.userID), ["102"])
        XCTAssertNil(room.published["101:d"]?[CallKeyAttributes.box(for: "103:d")])
        XCTAssertEqual(a.phase, .active)
        // «Back», it says of the one nobody ever added: coming back is for those who were on the list.
        sa.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102", "104"], ringing: [])))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(a.remotes.map(\.userID), ["102"])
        XCTAssertNil(room.published["101:d"]?[CallKeyAttributes.box(for: "104:d")])
        _ = c
    }

    func testNobodyIsAddedUnlessEveryoneInTheCallTakesIt() async {
        let room = Room()
        let (a, b, sa, _, _, _) = await talking(room, calleeAdds: false)
        XCTAssertFalse(a.mayAdd, "their app lets exactly one other person in")
        XCTAssertFalse(b.mayAdd)
        do { _ = try await a.add(["103"]); XCTFail("added") } catch { XCTAssertEqual(error as? CallAddError, .unavailable) }
        XCTAssertTrue(sa.added.isEmpty)
        XCTAssertEqual(a.kind, .direct)
        // And a stranger in such a call still ends it, as ever.
        let media = RoomMedia(room)
        try? await media.connect(url: "", token: "", identity: "103:d", microphone: true, camera: false)
        XCTAssertEqual(a.phase, .ended(.failed))
    }

    /// Someone in the room does not name the newcomer back: the server is never asked to ring them.
    func testTheServerIsAskedOnlyOnceEveryoneConfirmed() async {
        let room = Room()
        let (a, b, sa, _, _, _) = await talking(room)
        defer { withExtendedLifetime(b) {} }
        room.silent = ["102:d"]
        a.addTimeout = 0.3
        do { _ = try await a.add(["103"]); XCTFail("added") } catch { XCTAssertEqual(error as? CallAddError, .unconfirmed) }
        XCTAssertTrue(sa.added.isEmpty)
        XCTAssertEqual(a.phase, .active)
        // 103 was taken off my list again: in the room, they are nobody.
        let media = RoomMedia(room)
        try? await media.connect(url: "", token: "", identity: "103:d", microphone: true, camera: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(a.remotes.count, 1)
        XCTAssertEqual(a.phase, .active)
    }

    /// The server refused whoever I added (busy, their privacy): they are off my list again.
    func testAPersonTheServerDidNotRingIsNotExpected() async throws {
        let room = Room()
        let (a, b, sa, _, _, _) = await talking(room)
        defer { withExtendedLifetime(b) {} }
        sa.answer = { call, users in CallAdded(call: call, added: [], refused: users.map { .init(user_id: $0, reason: "busy") }) }
        let result = try await a.add(["103"])
        XCTAssertEqual(result.refused, [.init(user_id: "103", reason: "busy")])
        let media = RoomMedia(room)
        try await media.connect(url: "", token: "", identity: "103:d", microphone: true, camera: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(a.remotes.count, 1)
        XCTAssertEqual(a.phase, .active)
    }

    func testACallIAmAddedToStopsRingingWhenItIsNoLongerMine() async {
        let ringing = Self.party(direct, people: ["101", "102"], ringing: ["103"], mine: "ringing")
        func rung() -> (CallStore, PartyService) {
            let service = PartyService(user: "103", call: ringing)
            let store = CallStore(incoming: ringing, title: "A", avatarURL: nil, selfID: "103", from: "101", service: service, media: RoomMedia(Room()))
            store.linger = 0
            return (store, service)
        }
        // Taken on another device of mine.
        var (store, service) = rung()
        service.onFrame?(CallFrame(event: "accepted", call: Self.party(direct, people: ["101", "102", "103"], ringing: []), session: "other"))
        XCTAssertEqual(store.phase, .ended(.answeredElsewhere))
        // Nobody answered in time, on any device.
        (store, service) = rung()
        service.onFrame?(CallFrame(event: "dismissed", call: ringing, reason: "missed"))
        XCTAssertEqual(store.phase, .ended(.missed))
        // Declined on another device.
        (store, service) = rung()
        service.onFrame?(CallFrame(event: "dismissed", call: ringing, reason: "declined"))
        XCTAssertEqual(store.phase, .ended(.declined))
        // A phone a push woke asks the server: the call went on without me.
        (store, service) = rung()
        service.call = Self.party(direct, people: ["101", "102"], ringing: [], mine: "missed")
        store.check()
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.missed))
        // Declining says so to the server, and the others' call is not ended by it.
        (store, service) = rung()
        store.decline()
        await wait { service.declined == 1 }
        XCTAssertEqual(service.declined, 1)
        XCTAssertEqual(service.left, 0)
    }

    /// A call placed to several people at once: it rings until the first of them is in the room, and each learns of the
    /// others from the list of whoever placed it.
    func testACallIsPlacedToSeveralPeopleAtOnce() async {
        let room = Room()
        let sa = PartyService(user: "101", call: direct)
        let a = CallStore(calling: ["102", "103", "101"], title: "B, C", video: false, selfID: "101", service: sa, media: RoomMedia(room))
        quick(a)
        XCTAssertEqual(a.kind, .party)
        a.begin()
        await wait { room.order == ["101:d"] }
        XCTAssertEqual(sa.grouped, [["102", "103"]], "not myself")
        XCTAssertEqual(a.phase, .outgoing, "in the room, and it still rings")
        XCTAssertEqual(a.ringing.map(\.id), ["102", "103"])
        XCTAssertFalse(a.mayAdd)

        let (b, _, _) = await joining(room, user: "102")
        await wait { a.phase == .active && a.secure && b.secure && a.remotes.count == 1 }
        XCTAssertEqual(a.phase, .active)
        XCTAssertNotNil(a.connectedAt)
        let (c, _, _) = await joining(room, user: "103")
        await wait { [a, b, c].allSatisfy { $0.remotes.count == 2 && $0.secure } }
        for store in [a, b, c] {
            XCTAssertEqual(store.remotes.count, 2)
            XCTAssertTrue(store.secure)
        }
        XCTAssertEqual(a.emoji, c.emoji)
        // Whoever placed it goes: the others talk on.
        a.hangUp()
        await wait { b.remotes.count == 1 && sa.left == 1 }
        XCTAssertEqual(b.phase, .active)
        XCTAssertEqual(sa.left, 1)
    }

    func testACallToPeopleWhoCannotBeRungNeverStarts() async {
        let sa = PartyService(user: "101", call: direct)
        sa.groupAnswer = { users in CallAdded(call: nil, added: [], refused: users.map { .init(user_id: $0, reason: "busy") }) }
        let media = RoomMedia(Room())
        let a = CallStore(calling: ["102"], title: "B", video: false, selfID: "101", service: sa, media: media)
        a.linger = 0
        a.begin()
        await wait { a.phase.ended }
        XCTAssertEqual(a.phase, .ended(.busy))
        XCTAssertEqual(a.refusals, [.init(user_id: "102", reason: "busy")])
        XCTAssertEqual(media.identity, "", "never came into a room")
    }

    /// Someone who left comes back by themselves while the call goes on: with new keys, let in on the
    /// server's word — which is enough only for those who were in the call before.
    func testSomeoneWhoLeftComesBackWhileTheCallGoesOn() async throws {
        let room = Room()
        let (a, b, sa, sb, _, _) = await talking(room)
        _ = try await a.add(["103"])
        // Everyone in the call hears of the new one from the server, as it tells them when someone is added.
        sb.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102"], ringing: ["103"])))
        let (c, _, _) = await joining(room)
        await wait { a.remotes.count == 2 && a.secure && b.remotes.count == 2 }
        var returned: [String] = []
        a.onReturn = { returned.append($0) }

        c.hangUp()
        let without = Self.party(direct, people: ["101", "102"], ringing: [])
        sa.onFrame?(CallFrame(event: "updated", call: without))
        sb.onFrame?(CallFrame(event: "updated", call: without))
        await wait { a.remotes.count == 1 && b.remotes.count == 1 }

        // Back: another store, other keys, nobody called them.
        let service = PartyService(user: "103", call: without)
        let back = CallStore(returning: without, title: "A, B", selfID: "103", service: service, media: RoomMedia(room))
        quick(back)
        XCTAssertEqual(back.phase, .connecting)
        back.begin()
        await wait { room.order.contains("103:d") }
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(a.remotes.count, 1, "in the room, and not in the call until the server says they are back")
        let with = Self.party(direct, people: ["101", "102", "103"], ringing: [])
        sa.onFrame?(CallFrame(event: "updated", call: with))
        sb.onFrame?(CallFrame(event: "updated", call: with))
        await wait { [a, b, back].allSatisfy { $0.remotes.count == 2 && $0.secure } }
        for store in [a, b, back] {
            XCTAssertEqual(store.remotes.count, 2, "\(store.selfID): \(store.remotes.map(\.id)) secure \(store.secure) phase \(store.phase)")
            XCTAssertTrue(store.secure)
            XCTAssertEqual(store.phase, .active)
        }
        XCTAssertEqual(returned, ["103"])
        XCTAssertEqual(a.emoji, back.emoji)
        // People can be added again at once: the list of whoever came back counts from its first number.
        sa.answer = { call, users in CallAdded(call: Self.party(call, people: ["101", "102", "103"], ringing: users), added: users) }
        let more = try await a.add(["104"])
        XCTAssertEqual(more.added, ["104"])
        XCTAssertEqual(sa.added.last, ["104"])
    }

    /// A call come back into is on screen before the server has said how it stands; found, it is entered as any such call.
    func testACallSoughtIsOnScreenThenEntered() async {
        let room = Room()
        let running = Self.party(direct, people: ["101", "102"], ringing: [], mine: "left")
        let service = PartyService(user: "103", call: running)
        let back = CallStore(seeking: "A, B", video: false, selfID: "103", service: service, media: RoomMedia(room))
        quick(back)
        XCTAssertEqual(back.phase, .connecting)
        XCTAssertEqual(back.status(), Strings.Calls.connecting)
        XCTAssertNil(back.call)
        back.found(running, title: "P101, P102")
        XCTAssertEqual(back.title, "P101, P102")
        back.begin()
        await wait { room.order.contains("103:d") && back.phase == .active }
        XCTAssertEqual(back.phase, .active)
        XCTAssertEqual(back.call?.id, running.id)
    }

    /// Closed while it was asked for, it is not entered by the answer that comes later, and nothing is told to the server.
    func testACallSoughtAndClosedStaysClosed() async {
        let room = Room()
        let running = Self.party(direct, people: ["101", "102"], ringing: [])
        let service = PartyService(user: "103", call: running)
        let back = CallStore(seeking: "A, B", video: false, selfID: "103", service: service, media: RoomMedia(room))
        quick(back)
        back.hangUp()
        XCTAssertTrue(back.phase.ended)
        back.found(running, title: "P101, P102")
        XCTAssertNil(back.call)
        XCTAssertTrue(room.order.isEmpty)
        XCTAssertEqual(service.left, 0)
    }

    /// No connection in time: the screen says why instead of going silently.
    func testACallSoughtInVainSaysWhy() {
        let service = PartyService(user: "103", call: direct)
        let back = CallStore(seeking: "A, B", video: false, selfID: "103", service: service, media: RoomMedia(Room()))
        back.lost(ChatError.server(code: 0, message: Strings.Client.waitConnection, reason: ChatError.unsent))
        XCTAssertEqual(back.phase, .ended(.failed))
        XCTAssertEqual(back.notice, Strings.Client.waitConnection)
    }

    /// The first answer makes a call placed to several people a talk by the server's word: my own ring running out a
    /// moment before their device shows in the room must not end it (the audit).
    func testACallToSeveralIsATalkFromTheServersWordOfTheFirstAnswer() async {
        let room = Room()
        let sa = PartyService(user: "101", call: direct)
        let a = CallStore(calling: ["102", "103"], title: "B, C", video: false, selfID: "101", service: sa, media: RoomMedia(room))
        quick(a)
        a.ringTimeout = 0.25
        a.begin()
        await wait { room.order == ["101:d"] }
        XCTAssertEqual(a.phase, .outgoing)
        sa.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102"], ringing: ["103"], mine: "joined")))
        XCTAssertEqual(a.phase, .active)
        XCTAssertNotNil(a.connectedAt)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(a.phase, .active, "the ring that ran out is not this call's any more")
        XCTAssertEqual(sa.left, 0)
        // Nobody answering, the ring does run out.
        let sb = PartyService(user: "101", call: direct)
        let other = CallStore(calling: ["102"], title: "B", video: false, selfID: "101", service: sb, media: RoomMedia(Room()))
        quick(other)
        other.ringTimeout = 0.1
        other.begin()
        await wait { other.phase.ended }
        XCTAssertEqual(other.phase, .ended(.missed))
    }

    /// Back by myself into a call whose people never knew me in it (all who did have left): nobody lets me in, so I leave
    /// and say why rather than sit in a room that is silent for me.
    func testComingBackToPeopleWhoNeverKnewMeEndsWithAWord() async throws {
        let room = Room()
        let (a, b, _, sb, _, _) = await talking(room)
        _ = try await a.add(["104"])
        sb.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102"], ringing: ["104"])))
        await wait { a.kind == .party && b.kind == .party }
        let now = Self.party(direct, people: ["101", "102"], ringing: [], mine: "left")
        let service = PartyService(user: "103", call: now)
        let back = CallStore(returning: now, title: "A, B", selfID: "103", service: service, media: RoomMedia(room))
        quick(back)
        back.keyTimeout = 0.3
        back.begin()
        await wait { back.phase.ended }
        XCTAssertEqual(back.phase, .ended(.failed))
        XCTAssertEqual(back.notice, Strings.Calls.returnFailed)
        await wait { service.left == 1 }
        XCTAssertEqual(service.left, 1, "and the server hears I am out again")
        XCTAssertEqual(a.remotes.count, 1)
        XCTAssertEqual(a.phase, .active)
        XCTAssertTrue(a.secure)
    }

    /// Someone the server counted out while their device stayed in the room, and counted in again before the room showed
    /// it going: what the device publishes next is its coming, and it is keyed anew.
    func testADeviceThatStayedInTheRoomIsLetInAgainWhenItsPersonIsBack() async throws {
        let room = Room()
        let (a, b, sa, sb, _, _) = await talking(room)
        _ = try await a.add(["103"])
        sb.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102"], ringing: ["103"])))
        let (c, sc, _) = await joining(room)
        await wait { [a, b, c].allSatisfy { $0.remotes.count == 2 && $0.secure } }
        XCTAssertEqual(a.remotes.count, 2)
        let without = Self.party(direct, people: ["101", "102"], ringing: [])
        sa.onFrame?(CallFrame(event: "updated", call: without))
        sb.onFrame?(CallFrame(event: "updated", call: without))
        XCTAssertEqual(a.remotes.count, 1, "out by the server's word, though still in the room")
        let with = Self.party(direct, people: ["101", "102", "103"], ringing: [])
        sa.onFrame?(CallFrame(event: "updated", call: with))
        sb.onFrame?(CallFrame(event: "updated", call: with))
        sc.onFrame?(CallFrame(event: "updated", call: with))
        room.publish("103:d", room.published["103:d"] ?? [:])
        await wait { a.remotes.count == 2 && b.remotes.count == 2 && a.secure && b.secure }
        XCTAssertEqual(a.remotes.count, 2)
        XCTAssertTrue(a.secure)
        XCTAssertTrue(b.secure)
    }

    /// Whoever called me in hung up before I answered: nobody is there to vouch for the people in the call, so they are
    /// taken from the server's word — otherwise I would see nobody and drop out (the audit).
    func testAnsweringACallItsCallerHasLeftStillFindsItsPeople() async throws {
        let room = Room()
        let (a, b, _, sb, _, _) = await talking(room)
        _ = try await a.add(["103"])
        sb.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["101", "102"], ringing: ["103"])))
        await wait { b.kind == .party }
        // 101 goes while it still rings for 103; 102 stays, alone with the ring.
        a.hangUp()
        sb.onFrame?(CallFrame(event: "updated", call: Self.party(direct, people: ["102"], ringing: ["103"])))
        await wait { b.remotes.isEmpty }
        let (c, sc, _) = await joining(room)
        await wait { room.order.contains("103:d") }
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(c.remotes.isEmpty, "nobody is there for me until the server says who is")
        let now = Self.party(direct, people: ["102", "103"], ringing: [])
        sc.onFrame?(CallFrame(event: "updated", call: now))
        sb.onFrame?(CallFrame(event: "updated", call: now))
        await wait { c.remotes.count == 1 && c.secure && b.remotes.count == 1 && b.secure }
        XCTAssertEqual(c.remotes.map(\.userID), ["102"])
        XCTAssertTrue(c.secure)
        XCTAssertTrue(b.secure)
        XCTAssertEqual(c.phase, .active)
        XCTAssertEqual(b.emoji, c.emoji)
    }

    func testCallFramesOfAPartyDecode() throws {
        let frame = try ChatProtocol.decode(#"{"type":"call","event":"dismissed","reason":"missed","call":{"id":"7","conversation_id":"201","kind":"party","video":false,"state":"active","created_by":"101","participants":2,"people":[{"id":"101","name":"A"},{"id":"102","name":"B"}],"ringing":[{"id":"103","name":"C","mobile_account_id":"acc"}],"mine":"missed"}}"#)
        guard case .call(let call) = frame else { return XCTFail("\(frame)") }
        XCTAssertEqual(call.reason, "missed")
        XCTAssertEqual(call.call.kind, .party)
        XCTAssertEqual(call.call.ringing?.first?.mobile_account_id, "acc")
        XCTAssertEqual(call.call.mine, "missed")
        // An app before such calls would not know the kind: it is never sent one.
        let record = try JSONDecoder().decode(CallRecord.self, from: Data(#"{"id":"c-103-1","video":false,"reason":"hangup","duration":12,"group":true}"#.utf8))
        XCTAssertEqual(record.group, true)
        // The calls tab: such a call is one row, whatever records of it the page had, and never folds with another.
        let party = CallParty(call_id: "c", people: [VoicePerson(id: "102", name: "B"), VoicePerson(id: "103", name: "C")], running: true, records: ["8"])
        let item = { (id: String, group: CallParty?) in
            CallHistoryItem(message_id: id, conversation_id: "201", peer_id: "102", peer_name: "B", outgoing: true,
                            call: CallRecord(id: "c-102-1", video: false, reason: "hangup", duration: 5, group: group != nil), created_at: 100, party: group)
        }
        let rows = CallHistoryFold.rows([item("9", party), item("8", party), item("7", nil), item("6", nil)])
        XCTAssertEqual(rows.map { $0.items.map(\.message_id) }, [["9"], ["7", "6"]])
        XCTAssertEqual(rows[0].newest.messages, ["9", "8"])
        XCTAssertEqual(party.names, "B, C")
    }
}
