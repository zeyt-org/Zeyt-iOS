import CallKit
import SwiftUI
import UIKit

extension Notification.Name {
    /// A group's video chat started, changed or ended: the bar over the chat follows.
    static let pairxGroupCallsChanged = Notification.Name("pairx.groupCallsChanged")
}

/// The one call of the app. It places and answers calls and shows them in a window of their own
/// over any screen: the dark call screen, or a capsule in a corner over the app while the call is minimized.
@MainActor final class CallCenter: NSObject {
    static let shared = CallCenter()
    private override init() { super.init() }

    private(set) var store: CallStore? {
        // Nothing is fetched ahead while a call needs the network.
        didSet { MediaDispatcher.shared.inCall = store != nil }
    }
    /// The audio session is the call's (AppAudio): a call is here, or CallKit rings or holds the audio for one the app does not
    /// have yet (a pushed call answered on the lock screen before the chat session came up).
    var holdsAudio: Bool { store != nil || system.engaged }
    private var model: CallScreenModel?
    private var screen: UIWindow?
    private var capsule: UIWindow?
    /// The corner a minimized call stands in, capsule or picture, and the picture's size (a pinch changes it): as the person
    /// left them, until the call ends. At first above the tab bar or the composer, where nothing of the app is read or searched.
    private var corner = CallPlacement.Corner.bottomRight
    private var large = false
    /// The keyboard's top on the screen while it is up, and the timer that follows the app's bars (`follow`).
    private var keyboard: CGFloat?
    private var following: Timer?
    private weak var session: ChatSession?
    /// Video chats running in groups, from `call` frames; the chat shows a bar to join them.
    private(set) var groupCalls: [String: CallInfo] = [:]
    /// A video chat whose lobby is open: the people of the group, for names in the call.
    private var lobby: (conversation: Conversation, people: LobbyPeople)?
    /// The open lobby's own model, when it is a voice room's.
    private weak var voiceLobby: VideoChatLobbyModel?
    /// Shared by the lobby and the call it opens: names asked for in the lobby may come when the call has begun.
    @MainActor private final class LobbyPeople {
        var members: [String: CallPerson] = [:]
        weak var store: CallStore?
    }
    private lazy var system = CallSystem(center: self)
    /// The screen at the ear and the screen that stays on (CallDevice).
    private let device = CallDevice()
    /// The call's picture over other apps once this one is left (CallMiniWindow.swift).
    private let pictureInPicture = CallPictureInPicture()
    /// «Занято» in the ear (CallBusyTone), said once for the call whose line was busy.
    private lazy var busyTone = CallBusyTone(engaged: { [weak self] in self?.system.engaged ?? false })
    private weak var busySaid: CallStore?
    private weak var refusalSaid: CallStore?
    /// The tone in the ear while a personal call I placed rings (CallRingback).
    private let ringback = CallRingback()
    /// Lets the chat socket go a while after the call, once its last steps (hang up, decline) are out.
    private var release: Task<Void, Never>?
    /// Time to run in the background while a call rings before CallKit's audio keeps the app alive, and while its last steps go out.
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// A pushed call declined on the lock screen before there was a chat session: the decline goes out with the session.
    private var pendingDecline: CallInfo?
    /// The community of the voice room I am in.
    private var voiceSpace: String?
    /// While I am in it: my rights there may change (a role given or taken), and the community is read again for them.
    private var unwatchVoice: (() -> Void)?
    private var readingVoice: Task<Void, Never>?
    /// What comes once the call now ending is gone: the next voice room, one call at a time.
    private var next: (() -> Void)?
    /// The call of the person I am calling right now, arrived as I call: my `call_start` answers it. Rung after mine, should mine fail.
    private var crossed: CallInfo?
    /// Whom the personal call on screen is placed to, for calling again.
    private var placed: Conversation?
    /// «Голосовое сообщение» asked for after a call nobody took (CallVoiceMessage.swift).
    private let voiceMessage = CallVoiceMessage()
    /// A second call while this one goes on (call waiting): it rings over the call — the system's banner with
    /// its waiting tone, and a strip on the call's screen — and is answered by ending this call; a third finds the line busy.
    private(set) var waiting: (call: CallInfo, person: CallPerson, from: String)?

    /// For the video chat's apps (CallApps.swift): the chat session, the screen's model and the screen's window.
    var chatSession: ChatSession? { session }
    var currentModel: CallScreenModel? { model }
    var callScreenWindow: UIWindow? { screen }
    /// The call's strips on screen under the headers of apps (CallApps.swift): each is the way back to the call, so the capsule
    /// stays hidden while any is shown instead of covering the app.
    private var strips: Set<UUID> = [] {
        didSet { if strips.isEmpty != oldValue.isEmpty { syncCapsule(); syncPictureInPicture() } }
    }

    func strip(_ token: UUID, shown: Bool) {
        if shown { strips.insert(token) } else { strips.remove(token) }
    }

    /// At app launch: CallKit and the VoIP push registry must exist before a push that woke the app arrives.
    func launch() {
        // This app shows calls people are added to: the server sends such a call only to an app that says so. Before the chat connects.
        if !ChatClient.extraCapabilities.contains("call_add") { ChatClient.extraCapabilities.append("call_add") }
        // Calls keyed with one MLS group per call where the server has them.
        CallMlsSupport.announce()
        system.launch()
        watchKeyboard()
        // A call that is over does not wait for its choice behind another app.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.voiceMessage.cancel()
                if let self, let store = self.store, store.offersNext { self.finish(store) }
            }
        }
        pictureInPicture.onChange = { [weak self] in self?.syncAway() }
        // The picture's own button asks for the call. A minimized call unfolds at once, before the picture flies back: it
        // then lands on the call's screen and stays. Unfolding after it had landed showed the call opening, folding and
        // opening again (owner's iPhone).
        pictureInPicture.onRestore = { [weak self] in
            if self?.store?.minimized == true { self?.expand(animated: false) }
        }
        pictureInPicture.onStop = { [weak self] in
            self?.syncAway()
            self?.syncPictureInPicture()
        }
    }

    /// A call's VoIP push woke an app closed for good: iOS may draw no screen until the phone is unlocked and the app opened,
    /// and the chat session came only from the chat tab. Without it the call answered on the lock screen never connected
    /// and the caller's cancel never arrived. The account is signed in and the chat session started
    /// here, without screens; the shell takes both over when it is drawn (ChatRuntime.session(for:) keeps the session).
    func wake() {
        guard session == nil, !waking else { return }
        waking = true
        Task { @MainActor [weak self] in
            defer { self?.waking = false }
            let app = AppSession.shared
            guard let user = await app.callAccount(), let client = app.client, ChatRuntime.shared.session == nil else { return }
            // This device's keys before the chat, which takes them only as it is made (AppKeys.attach): the shell, coming later,
            // finds that chat and would leave its protected chats unread until the app starts again.
            _ = AppKeys.shared.store(account: user.id, client: client, preview: false)
            // The chat asks the app for its ticket; with no shell yet, the call's account answers. The shell replaces it.
            if ChatRuntime.shared.sendEvent == nil {
                ChatRuntime.shared.sendEvent = { name, body in
                    guard name == "onSessionRequest", let id = body["id"] as? Int, let kind = body["kind"] as? String else { return }
                    guard body["account"] as? String == user.id else {
                        ChatRuntime.shared.respond(id: id, ok: false, payload: ["code": 409, "message": Strings.Error.sessionChanged]); return
                    }
                    let peer = body["peer"] as? String
                    Task { @MainActor in
                        do { ChatRuntime.shared.respond(id: id, ok: true, payload: try await AppPersonal.chatSession(client: client, kind: kind, peer: peer)) }
                        catch { ChatRuntime.shared.respond(id: id, ok: false, payload: ["code": (error as? ApiError)?.status ?? 0, "message": (error as? ApiError)?.message ?? Strings.Error.chatUnavailable]) }
                    }
                }
            }
            _ = ChatRuntime.shared.session(for: ChatHostConfig(account: user.id, dark: app.scheme != .light, haptics: true, active: false, preview: false,
                                                               scenario: .data, friends: [], name: user.fullName))
        }
    }
    private var waking = false

    /// Calls are offered when the server has them, and always in the demo.
    func available(_ session: ChatSession?) -> Bool {
        guard let session else { return false }
        return session.config.preview || session.store.client.supports("calls")
    }

    func attach(_ session: ChatSession) {
        guard self.session !== session else { return }
        if store != nil { store?.hangUp() }
        self.session = session
        groupCalls = session.config.preview ? Self.demoGroupCalls() : [:]
        session.store.client.onCall = { [weak self, weak session] frame in
            guard let self, let session, self.session === session else { return }
            self.received(frame)
        }
        // The call's MLS group speaks to this device alone: its events go to the call going on here.
        session.store.client.onCallMls = { [weak self, weak session] event in
            guard let self, let session, self.session === session else { return }
            self.store?.handle(mls: event)
        }
        system.attach(preview: session.config.preview)
        if !session.config.preview { watchGroupCalls(session) }
        if let call = pendingDecline {
            pendingDecline = nil
            if !session.config.preview { sendDecline(call, session) }
        }
    }

    /// After every (re)connect: which of my groups have a video chat going, so their bars show without waiting
    /// for the next change (frames keep it current afterwards).
    private func watchGroupCalls(_ session: ChatSession) {
        Task { [weak self, weak session] in
            var seen = -1
            while let self, let session, self.session === session {
                let client = session.store.client
                if client.isConnected, client.socketID != seen, client.supports("calls") {
                    seen = client.socketID
                    // Frames of a socket that was down are lost: the call going on here is checked with the server.
                    self.store?.check()
                    // A VoIP token the server has not taken yet (a failed try at launch) goes with this socket.
                    if !session.config.preview { self.system.registerIfNeeded() }
                    if let calls = try? await ChatCallService(client: client).activeGroupCalls() {
                        self.groupCalls = Dictionary(calls.map { ($0.conversation_id, $0) }, uniquingKeysWith: { first, _ in first })
                        NotificationCenter.default.post(name: .pairxGroupCallsChanged, object: nil)
                    }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func detach(_ session: ChatSession) {
        guard self.session === session else { return }
        store?.hangUp()
        self.session = nil
        groupCalls = [:]
    }

    func groupCall(for conversation: String) -> CallInfo? {
        guard store?.conversationID != conversation else { return nil }
        return groupCalls[conversation]
    }

    // MARK: - Placing and joining

    /// A personal call from the chat header or the profile.
    func call(_ conversation: Conversation, video: Bool) {
        closeEnded()
        // One call at a time: a tap while another goes on brings that one back, so it is clear why nothing new rang.
        if store != nil { expand(); return }
        guard let session, available(session), !conversation.isGroup, !conversation.is_saved, !conversation.blocked else { return }
        let person = CallPerson(name: conversation.name, avatarURL: session.avatars.url(for: conversation.mobile_account_id))
        let service = makeService(session)
        let media = makeMedia(session, people: [.init(userID: conversation.peer_id, camera: video)], service: service)
        let store = CallStore(placing: .direct, conversation: conversation.id, title: person.name, avatarURL: person.avatarURL, video: video,
                              selfID: session.store.selfID, peer: conversation.peer_id, service: service, media: media)
        // Whoever is added later is named by the call's own lists, or by my chat with them.
        store.resolve = { [weak self, weak store] user in
            if user == conversation.peer_id { return person }
            return self?.person(user, in: store?.call)
        }
        placed = conversation
        present(store, media: media)
        system.placed(store)
        store.begin()
    }

    /// A call to several people at once: from «Новый звонок», or calling
    /// everyone of a call that is over again. It rings each of them and is a talk from the first answer.
    func callGroup(_ people: [Conversation], video: Bool) {
        closeEnded()
        if store != nil { expand(); return }
        let people = people.filter { !$0.isGroup && !$0.is_saved && !$0.blocked && !$0.peer_id.isEmpty }
        guard let session, available(session), groupCallsOffered, !people.isEmpty else { return }
        let service = makeService(session)
        let media = makeMedia(session, people: [], service: service)
        let store = CallStore(calling: people.map(\.peer_id), title: people.map(\.name).joined(separator: ", "), video: video,
                              selfID: session.store.selfID, service: service, media: media)
        store.resolve = { [weak self, weak store] user in self?.person(user, in: store?.call) }
        present(store, media: media)
        system.placed(store)
        store.begin()
    }

    /// Calls to several people and coming back into one: where the server takes them (`call_group`); always in the demonstration.
    var groupCallsOffered: Bool {
        guard let session else { return false }
        return session.config.preview || session.store.client.supports("call_group")
    }

    /// A call people were added to, opened from its record in a chat or its row in the calls list: while it goes on I come
    /// back into it; once it is over everyone who was in it is called again. `fallback` — what the record did before such
    /// calls (a personal call back): when the server no longer knows the call, or knows no such calls at all.
    ///
    /// `running`: the row said the call still goes on. Found over since, it is not placed again to everyone — the tap was
    /// to come back, not to ring them all — and `over` tells the list to read itself anew. `video`: how to call them again
    /// when the tap chose (the row's menu); otherwise as the call was.
    ///
    /// The call's screen comes up at once and says «Соединение…» while the server is asked: without a connection that takes up to
    /// 15 s, and nothing showed that the tap was heard. `title`: the call's people, where the row names them.
    func openGroupCall(_ callID: String, title: String? = nil, running: Bool = false, video: Bool? = nil, over: (() -> Void)? = nil, fallback: @escaping () -> Void) {
        if let store, store.call?.id == callID, !store.phase.ended { expand(); return }
        closeEnded()
        if store != nil { expand(); return }
        guard let session, available(session), groupCallsOffered, !session.config.preview else { fallback(); return }
        let me = session.store.selfID
        let service = makeService(session)
        let media = makeMedia(session, people: [], service: service)
        let store = CallStore(seeking: title.flatMap { $0.isEmpty ? nil : $0 } ?? Strings.Calls.groupCall, video: video ?? false, selfID: me,
                              service: service, media: media)
        store.resolve = { [weak self, weak store] user in self?.person(user, in: store?.call) }
        present(store, media: media)
        hurry(session)
        Task { @MainActor [weak self] in
            let answer: Result<CallInfo, Error>
            do { answer = .success(try await service.get(call: callID)) } catch { answer = .failure(error) }
            // Closed while it was asked for, or another account's by now.
            guard let self, self.store === store, !store.phase.ended, self.session === session else { return }
            switch answer {
            case .failure(let error) where !CallStore.refused(error):
                // Not a word from the server: it may well go on, so nobody is called in its stead.
                store.lost(error)
            case .success(let found) where found.kind == .party && !found.ended:
                // Back into a call that goes on without me: I had left it, or did not take it when it rang.
                let names = (found.people ?? []).filter { $0.id != me }.map(\.name)
                store.found(found, title: names.isEmpty ? store.title : names.joined(separator: ", "))
                self.system.placed(store)
                store.begin()
            case .success(let found) where found.kind == .party && running:
                self.finish(store)
                over?()
            case .success(let found) where found.kind == .party:
                let ids = Set((found.everyone ?? []).map(\.id))
                let people = session.store.conversations.filter { !$0.isGroup && !$0.is_saved && !$0.blocked && ids.contains($0.peer_id) }
                self.finish(store, replaced: true)
                if people.isEmpty { fallback() } else { self.callGroup(people, video: video ?? found.video) }
                // No call came of it: the screen left up for it goes.
                if self.store == nil { self.dismissScreen() }
            default:
                self.finish(store, replaced: true)
                fallback()
                if self.store == nil { self.dismissScreen() }
            }
        }
    }

    /// A call is wanted now: a chat socket that is sitting out its delay before the next try (up to 15 s) tries at once.
    private func hurry(_ session: ChatSession) {
        guard !session.config.preview, !session.store.client.isConnected else { return }
        session.store.networkChanged()
    }

    /// The lobby of a group's video chat: who is there, microphone and camera, then «Присоединиться». `invited`: the video chat I am
    /// called into, before the server has told more of it than that.
    func openVideoChat(_ conversation: Conversation, photo: String?, invited: CallInfo? = nil) {
        closeEnded()
        if store != nil { expand(); return }
        guard let session, available(session), conversation.isGroup else { return }
        let group = LobbyPeople()
        lobby = (conversation, group)
        let running = groupCalls[conversation.id] ?? invited
        let lobbyModel = VideoChatLobbyModel(title: conversation.name, photo: photo, participants: running?.participants ?? 0, starting: running == nil,
                                             canStart: GroupRights.canManageCalls(role: conversation.role, rights: conversation.rights))
        lobbyModel.id = conversation.id
        lobbyModel.onJoin = { [weak self] microphone, camera in self?.joinVideoChat(conversation, photo: photo, invited: invited, microphone: microphone, camera: camera) }
        lobbyModel.onCancel = { [weak self] in self?.lobby = nil; self?.dismissScreen() }
        showScreen(AnyView(VideoChatLobby(model: lobbyModel)))
        Task {
            guard let page = try? await session.store.groupMembers(conversation.id) else { return }
            var people: [String: CallPerson] = [:]
            for member in page.members { people[member.id] = CallPerson(name: member.id == session.store.selfID ? Strings.Chat.you : member.name, avatarURL: session.avatars.url(for: member.mobile_account_id)) }
            group.members = people
            group.store?.namesCame()
            lobbyModel.faces = page.members.filter { $0.id != session.store.selfID }.prefix(5).map { VideoChatLobbyModel.Face(id: $0.id, person: CallPerson(name: $0.name, avatarURL: session.avatars.url(for: $0.mobile_account_id))) }
        }
    }

    // MARK: - Invitations

    /// «Пригласить» in a group's video chat: where the server takes invitations and I write in the group.
    func invitesOffered(_ store: CallStore) -> Bool {
        guard let session, store.isGroup, !store.isVoice, store.kind != .party, store.call != nil else { return false }
        guard session.config.preview || session.store.client.supports("call_invites") else { return false }
        let group = session.store.conversations.first { $0.id == store.conversationID }
        return group.map { ($0.rights ?? GroupRights.send) & GroupRights.send != 0 } ?? true
    }

    /// The group's members for «Пригласить», matching `query` when given; not me.
    func groupMembers(of store: CallStore, query: String?) async throws -> [ChatGroupMember] {
        guard let session else { return [] }
        let me = session.store.selfID
        let found = try await session.store.groupMembers(store.conversationID, query: query).members.filter { $0.id != me }
        if query == nil { session.store.memory.keep(found, "call-members:" + store.conversationID) }
        return found
    }
    func knownMembers(of store: CallStore) -> [ChatGroupMember] { session?.store.memory.recall("call-members:" + store.conversationID) ?? [] }

    func avatarURL(of member: ChatGroupMember) -> String? { session?.avatars.url(for: member.mobile_account_id) }

    /// Someone calls me into a group's video chat while the app is open: a banner, titled by the group; I am in it already —
    /// nothing.
    private func invited(_ frame: CallFrame) {
        let call = frame.call
        guard let session, store?.call?.id != call.id, !call.ended,
              let group = session.store.conversations.first(where: { $0.id == call.conversation_id }), group.isGroup else { return }
        InAppBanner.shared.showInvitation(group, from: frame.fromName ?? Strings.ChatSearch.member) { [weak self] in
            self?.openInvitation(group.id, call: call.id)
        }
    }

    /// An invitation tapped — its banner or its push: the group opens, then its video chat's lobby, as «Присоединиться» opens
    /// it; nobody goes in without the tap there. A video chat that ended says so.
    func openInvitation(_ conversationID: String, call callID: String) {
        if let store, store.call?.id == callID { expand(); return }
        AppNotifications.shared.openChat(conversationID)
        Task { @MainActor [weak self] in
            // After a cold start the session and the chats come a moment after the shell.
            var waits = 0
            while waits < 50, self?.session?.store.conversations.contains(where: { $0.id == conversationID }) != true {
                waits += 1; try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let self, let session = self.session, let group = session.store.conversations.first(where: { $0.id == conversationID }), group.isGroup else { return }
            // One at a time in a group: what runs there now is what one is invited into.
            if let known = self.groupCalls[conversationID], !known.ended { self.openVideoChat(group, photo: session.groupPhotoURL(group)); return }
            // The lobby comes up at once; «Присоединиться» asks for this very video chat, and is told if it is over.
            let invited = CallInfo(id: callID, conversation_id: conversationID, kind: .group, video: false, state: "active", created_by: "")
            let service = self.makeService(session)
            self.hurry(session)
            self.openVideoChat(group, photo: session.groupPhotoURL(group), invited: invited)
            let found: CallInfo
            do { found = try await service.get(call: callID) } catch {
                guard CallStore.refused(error) else { return }
                found = CallInfo(id: callID, conversation_id: conversationID, kind: .group, video: false, state: "ended", created_by: "")
            }
            guard !found.ended else {
                // In it already by the button: the call's own screen says how it ended.
                guard self.store == nil else { return }
                if self.lobby?.conversation.id == conversationID { self.closeLobby() }
                let alert = UIAlertController(title: nil, message: Strings.Calls.videoChatOver, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
                if let top = AppsRuntime.topController() { top.whenFree { top.present(alert, animated: true) } }
                return
            }
            self.groupCalls[conversationID] = found
            NotificationCenter.default.post(name: .pairxGroupCallsChanged, object: nil)
        }
    }

    private func joinVideoChat(_ conversation: Conversation, photo: String?, invited: CallInfo?, microphone: Bool, camera: Bool) {
        guard let session, store == nil else { return }
        let group = lobby?.people ?? LobbyPeople(), members = group.members
        lobby = nil
        let service = makeService(session)
        // The demo room: the group's other members, every other one with a camera.
        let others = members.keys.filter { $0 != session.store.selfID }.sorted()
        // One of them stays out, so that «Пригласить» has somebody to call.
        // The second of them shows a screen, so that the demonstration has one to look at.
        let people = others.prefix(3).enumerated().map { DemoCallMedia.Person(userID: $0.element, camera: $0.offset % 2 == 0, screen: $0.offset == 1) }
        let media = makeMedia(session, people: people, service: service)
        let store = CallStore(placing: .group, conversation: conversation.id, title: conversation.name, avatarURL: photo, video: camera,
                              call: groupCalls[conversation.id] ?? invited, selfID: session.store.selfID,
                              canManage: GroupRights.canManageCalls(role: conversation.role, rights: conversation.rights),
                              microphone: microphone, service: service, media: media)
        group.store = store
        store.resolve = { [weak self, weak store] user in group.members[user] ?? self?.person(user, in: store?.call) }
        present(store, media: media)
        system.placed(store)
        store.begin()
        NotificationCenter.default.post(name: .pairxGroupCallsChanged, object: nil)
    }

    // MARK: - Voice rooms

    /// Voice rooms take people in: the server has them and this device can be in a call.
    func voiceAvailable(_ session: ChatSession?) -> Bool {
        guard let session else { return false }
        return available(session) && (session.config.preview || session.store.voiceSupported)
    }

    /// The lobby of a voice room: who is inside, the microphone, then «Войти в комнату»; in it already, the call itself.
    func openVoice(_ space: Space, _ section: SpaceSection) {
        guard let session else { return }
        closeEnded()
        if store?.conversationID == section.id { expand(); return }
        guard voiceAvailable(session), lobby == nil else { return }
        // One call at a time: a personal call or a video chat going on comes back instead.
        if let store, !store.isVoice { _ = store; expand(); return }
        let model = VideoChatLobbyModel(title: section.name, photo: session.spacePhotoURL(space.id, photo: space.photo), participants: section.call?.participants ?? 0,
                                        starting: false, canStart: true)
        model.id = space.id
        fill(model, space, section, session)
        voiceLobby = model
        model.onJoin = { [weak self] microphone, camera in self?.joinVoice(space.id, section.id, microphone: microphone, camera: camera) }
        model.onCancel = { [weak self] in self?.closeLobby() }
        lobby = (SpaceLayout.conversation(space, section), LobbyPeople())
        showScreen(AnyView(VideoChatLobby(model: model)))
    }

    /// Who is in the room of the lobby and what I may do there; again as they come and go while it is open.
    private func fill(_ model: VideoChatLobbyModel, _ space: Space, _ section: SpaceSection, _ session: ChatSession) {
        let connect = SpaceRights.has(section.rights, SpaceRights.connect)
        let speak = connect && SpaceRights.has(section.rights, SpaceRights.speak)
        let voice = section.call
        let selfID = session.store.selfID
        let names = voice.map { Self.names($0, selfID: selfID) }
        model.voice = .init(status: voice.map { Strings.Calls.inRoom(PairxChatController.members($0.participants)) } ?? Strings.Calls.roomEmpty,
                            names: names ?? nil,
                            note: !connect ? Strings.Calls.roomForbidden : section.isFull ? Strings.Calls.roomFull : !speak ? Strings.Calls.listenOnly : nil,
                            canEnter: connect && !section.isFull, speak: speak, video: connect && SpaceRights.has(section.rights, SpaceRights.video),
                            onChat: { [weak self, weak session] in self?.closeLobby(); session?.store.openSection(space, section) })
        model.faces = (voice?.people ?? []).filter { $0.id != selfID }.prefix(5).map {
            VideoChatLobbyModel.Face(id: $0.id, person: CallPerson(name: $0.name, avatarURL: session.avatars.url(for: $0.mobile_account_id)))
        }
    }

    /// The lobby goes away. Opened over the voice room I am in (another room's lobby), it gives the window back to that call, folded
    /// as it was: else its capsule would have no screen to open.
    private func closeLobby() {
        lobby = nil
        guard let store, let model, !store.phase.ended else { dismissScreen(); return }
        showScreen(AnyView(CallScreen(model: model)))
        if store.minimized { minimize() }
    }

    /// «Анна, Борис и ещё 3»: who is inside, by the community's names, me as «вы».
    static func names(_ voice: VoiceState, selfID: String) -> String? {
        let shown = voice.people.prefix(3).map { $0.id == selfID ? Strings.Calls.youLower : $0.name }
        guard !shown.isEmpty else { return nil }
        let rest = voice.participants - shown.count
        return shown.joined(separator: ", ") + (rest > 0 ? Strings.Calls.andMore(rest) : "")
    }

    private func joinVoice(_ spaceID: String, _ sectionID: String, microphone: Bool, camera: Bool) {
        guard let session else { return }
        lobby = nil
        let enter = { [weak self, weak session] in
            guard let self, let session else { return }
            self.enterVoice(session, spaceID, sectionID, microphone: microphone, camera: camera)
        }
        if let store {
            // Entering another voice room leaves the one I am in: the server takes me out as well, this keeps the screen in step.
            guard store.isVoice, store.conversationID != sectionID else { return }
            next = enter
            store.hangUp()
        } else {
            enter()
        }
    }

    private func enterVoice(_ session: ChatSession, _ spaceID: String, _ sectionID: String, microphone: Bool, camera: Bool) {
        guard store == nil, self.session === session, let space = session.store.space(spaceID), let section = space.section(sectionID), section.isVoice else { return }
        let maySpeak = SpaceRights.has(section.rights, SpaceRights.speak), mayShow = SpaceRights.has(section.rights, SpaceRights.video)
        let service = makeService(session, voice: true)
        // The demo room: those in the room, as a voice room without cameras.
        let people = (section.call?.people ?? []).filter { $0.id != session.store.selfID }.map { DemoCallMedia.Person(userID: $0.id, camera: false) }
        let media = makeMedia(session, people: people, service: service)
        (service as? DemoVoiceService)?.media = media as? DemoCallMedia
        let created = CallStore(placing: .voice, conversation: section.id, title: section.name, avatarURL: session.spacePhotoURL(space.id, photo: space.photo),
                                video: camera && mayShow, selfID: session.store.selfID, canManage: SpaceRights.has(section.rights, SpaceRights.manageCalls),
                                microphone: microphone && maySpeak, service: service, media: media)
        created.maySpeak = maySpeak; created.mayShow = mayShow
        created.resolve = { [weak session] user in
            guard let session, let space = session.store.space(spaceID) else { return nil }
            for room in space.sections { if let person = room.call?.people.first(where: { $0.id == user }) { return CallPerson(name: person.name, avatarURL: session.avatars.url(for: person.mobile_account_id)) } }
            return nil
        }
        voiceSpace = spaceID
        unwatchVoice = session.store.observe { [weak self, weak session, weak created] in
            guard let self, let session, let created, self.store === created else { return }
            self.followVoiceRights(session.store, created, spaceID)
        }
        present(created, media: media)
        system.placed(created)
        created.begin()
    }

    /// The buttons follow my rights in the room as they are now. The community's page reads it anew only while it is on screen;
    /// in the room this does, one read at a time and no more often than every two seconds.
    private func followVoiceRights(_ chats: ChatStore, _ room: CallStore, _ spaceID: String) {
        if let rights = chats.space(spaceID)?.section(room.conversationID)?.rights {
            room.setRights(manage: SpaceRights.has(rights, SpaceRights.manageCalls), speak: SpaceRights.has(rights, SpaceRights.speak),
                           show: SpaceRights.has(rights, SpaceRights.video))
        }
        guard readingVoice == nil, chats.connected, chats.awaitsReading(spaceID, shown: false) else { return }
        readingVoice = Task { [weak self, weak chats] in
            _ = try? await chats?.loadSpace(spaceID)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.readingVoice = nil
            // What changed meanwhile.
            if let chats, let room = self.store, room.isVoice, self.voiceSpace == spaceID { self.followVoiceRights(chats, room, spaceID) }
        }
    }

    /// The chat of the voice room I am in: the call folds into its capsule, the room's chat opens on its community's page.
    func openVoiceChat() {
        guard let store, store.isVoice, let space = voiceSpace else { return }
        minimize()
        session?.store.requestOpenSpace(space, section: store.conversationID)
    }

    private func voiceFrame(_ frame: CallFrame) {
        guard let session else { return }
        let call = frame.call
        if frame.event == "moved" {
            // A moderator sends me over: my app goes, with the microphone and camera as they are.
            guard let current = store, current.call?.id == call.id, let space = voiceSpace, let to = frame.to else { return }
            let microphone = current.local.micOn, camera = current.local.cameraOn
            next = { [weak self, weak session] in
                guard let self, let session else { return }
                self.enterVoice(session, space, to, microphone: microphone, camera: camera)
            }
            current.hangUp()
            return
        }
        if let space = call.space_id { session.store.voiceChanged(space, call.conversation_id, call.voice) }
        if let voiceLobby, lobby?.conversation.id == call.conversation_id, let space = call.space_id.flatMap({ session.store.space($0) }),
           let section = space.section(call.conversation_id) { fill(voiceLobby, space, section, session) }
    }

    // MARK: - Server events

    private func received(_ frame: CallFrame) {
        let call = frame.call
        if call.kind == .voice { voiceFrame(frame) }
        if call.kind == .group {
            if call.ended { groupCalls[call.conversation_id] = nil } else { groupCalls[call.conversation_id] = call }
            NotificationCenter.default.post(name: .pairxGroupCallsChanged, object: nil)
        }
        if frame.event == "invited" { invited(frame); return }
        if let store, store.call?.id == call.id { store.handle(frame); return }
        // The waiting call stopped ringing: its caller gave up, it was answered on another device, or nobody answered.
        if let waiting, waiting.call.id == call.id {
            if call.ended || frame.event == "accepted" || frame.event == "ended" { waitingGone(frame.event == "accepted" ? .answeredElsewhere : .remoteEnded) }
            return
        }
        // Someone added me to their call: it rings as a personal call from them does.
        if frame.event == "incoming", call.kind == .party, let session {
            closeEnded()
            if store != nil {
                if !offerWaiting(call, session, from: frame.from, fromName: frame.fromName) {
                    let service = makeService(session)
                    Task { try? await service.decline(call: call.id, busy: true) }
                }
                return
            }
            ring(call, session: session, from: frame.from, fromName: frame.fromName)
            return
        }
        guard frame.event == "incoming", call.kind == .direct, let session else { return }
        closeEnded()
        // Calling the very person who calls me at the same moment: the server gives their call back to my `call_start` and I join
        // it, so it is not refused as busy.
        if let store, store.kind == .direct, store.conversationID == call.conversation_id, store.phase == .outgoing {
            crossed = call
            return
        }
        // A call while I talk rings as a waiting call; a third while that one rings finds the line busy, as on a phone.
        if store != nil {
            if !offerWaiting(call, session, from: frame.from, fromName: frame.fromName) {
                let service = makeService(session)
                Task { try? await service.decline(call: call.id, busy: true) }
            }
            return
        }
        ring(call, session: session)
    }

    // MARK: - Call waiting

    #if DEBUG
    private static var demoWaitingRang = false
    /// The demo launched with `-demoCallWaiting`: five seconds into the first call, another chat's person calls (to see the
    /// waiting call in the simulator, which has no second phone). Debug builds only.
    private func demoWaiting(_ store: CallStore) {
        guard !Self.demoWaitingRang, let session, session.config.preview,
              ProcessInfo.processInfo.arguments.contains("-demoCallWaiting") else { return }
        Self.demoWaitingRang = true
        let busy = store.conversationID
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, let other = session.store.conversations.first(where: { !$0.isGroup && !$0.is_saved && $0.id != busy && !$0.peer_id.isEmpty }) else { return }
            let call = CallInfo(id: "demo-waiting", conversation_id: other.id, kind: .direct, video: false, state: "ringing", created_by: other.peer_id)
            self.received(CallFrame(event: "incoming", call: call, from: other.peer_id, fromName: other.name))
        }
    }
    #endif

    /// Who calls, as the call's screen names them: their chat with me, or whoever added me to a call of several.
    private func caller(of call: CallInfo, _ session: ChatSession, from: String?, fromName: String?) -> (person: CallPerson, id: String) {
        let caller = from ?? call.created_by
        let conversation = call.kind == .party
            ? session.store.conversations.first { !$0.isGroup && $0.peer_id == caller }
            : session.store.conversations.first { $0.id == call.conversation_id }
        return (CallPerson(name: conversation?.name ?? fromName ?? Brand.app, avatarURL: session.avatars.url(for: conversation?.mobile_account_id)), caller)
    }

    /// A call came while another goes on: it waits, ringing over this one, unless one waits already or this one is over.
    @discardableResult private func offerWaiting(_ call: CallInfo, _ session: ChatSession, from: String?, fromName: String?) -> Bool {
        guard let store, !store.phase.ended else { return false }
        if let waiting { return waiting.call.id == call.id }
        let (person, id) = caller(of: call, session, from: from, fromName: fromName)
        waiting = (call, person, id)
        let title = call.kind == .party ? Strings.Calls.groupCallFrom(person.name) : person.name
        model?.waiting = CallWaiting(name: title, avatarURL: person.avatarURL, id: id, video: call.video)
        system.waitingRang(call, title: title)
        // The server ends an unanswered call after 45 s and says so; should that word not come (the socket lost), the strip
        // does not stay for ever.
        let ringing = call.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            if let self, self.waiting?.call.id == ringing { self.waitingGone(.unanswered) }
        }
        // The demo has no system banner: the call's screen comes up to show the strip.
        if session.config.preview, store.minimized { expand() }
        return true
    }

    /// A pushed call while I talk (CallSystem): the strip shows it at once; the socket's frame of the same call adds nothing.
    func waitingPushed(_ call: CallInfo, fromName: String?) {
        guard let session else { return }
        offerWaiting(call, session, from: nil, fromName: fromName)
    }

    /// Whether a pushed call now would wait rather than find the line busy.
    var takesWaiting: Bool { waiting == nil && store.map { !$0.phase.ended } == true }

    /// «Завершить и ответить»: this call ends and the waiting one is answered, its screen in this one's place. From the
    /// system's banner CallKit has ended this call and answered the other already (`fromSystem`).
    func acceptWaiting(fromSystem: Bool = false) {
        guard let waiting, let session else { return }
        self.waiting = nil
        model?.waiting = nil
        if !fromSystem { system.answeringWaiting(waiting.call.id) }
        if let store {
            if !store.phase.ended { store.hangUp() }
            // The screen goes now, not after the last line of the call: the hang-up goes out by itself.
            finish(store)
        }
        ring(waiting.call, session: session, from: waiting.from, fromName: waiting.person.name)
        // The demo has no CallKit to answer through.
        if session.config.preview, let store = self.store, store.call?.id == waiting.call.id { store.accept() }
    }

    /// «Отклонить» on the strip or the system's banner: the caller hears that I declined; this call goes on.
    func declineWaiting() {
        guard let waiting, let session else { return }
        self.waiting = nil
        model?.waiting = nil
        system.waitingEnded(waiting.call.id, reason: nil)
        let service = makeService(session)
        Task { try? await service.decline(call: waiting.call.id, busy: false) }
    }

    /// The waiting call stopped ringing by itself: given up, missed, or answered on another device.
    private func waitingGone(_ reason: CXCallEndedReason) {
        guard let waiting else { return }
        self.waiting = nil
        model?.waiting = nil
        system.waitingEnded(waiting.call.id, reason: reason)
    }

    /// The call before is over and only its last line is on screen (`CallStore.linger`): it goes now, so that a new call is not
    /// answered «занято» and a tap on «Позвонить» does not bring back a screen that is closing.
    func closeEnded() {
        if let store, store.phase.ended { finish(store) }
    }

    /// A pushed call declined on the lock screen before the chat session took it (CallSystem): the server hears it as soon as
    /// a socket is up, and the caller stops ringing.
    func declineLater(_ call: CallInfo) {
        guard let session, !session.config.preview else { pendingDecline = call; return }
        sendDecline(call, session)
    }

    /// A pushed call while another goes on here: the caller hears «занято» at once, as from the socket, not a minute of ringing.
    func declineBusy(_ call: CallInfo) {
        guard let session, !session.config.preview else { return }
        // The person I am calling right now calls me: the server gives their call to my `call_start`, «занято» would end it.
        if let store, store.kind == .direct, store.conversationID == call.conversation_id, store.phase == .outgoing { return }
        sendDecline(call, session, busy: true)
    }

    private func sendDecline(_ call: CallInfo, _ session: ChatSession, busy: Bool = false) {
        keepConnected(true)
        let service = makeService(session)
        Task { [weak self] in
            try? await service.decline(call: call.id, busy: busy)
            if let self, self.store == nil { self.keepConnected(false) }
        }
    }

    /// A personal call ringing here: from the socket, or from a VoIP push through CallSystem.
    /// A call I am added to (`party`) rings the same way, from whoever added me (`from`; a push names them as its caller).
    func ring(_ call: CallInfo, session: ChatSession? = nil, from: String? = nil, fromName: String? = nil) {
        guard store == nil, let session = session ?? self.session else { return }
        let caller = from ?? call.created_by
        // A call people were added to is of no chat of mine: whoever added me is found by the chat of the two of us.
        let conversation = call.kind == .party
            ? session.store.conversations.first { !$0.isGroup && $0.peer_id == caller }
            : session.store.conversations.first { $0.id == call.conversation_id }
        let person = CallPerson(name: conversation?.name ?? fromName ?? Brand.app, avatarURL: session.avatars.url(for: conversation?.mobile_account_id))
        let service = makeService(session)
        let media = makeMedia(session, people: [.init(userID: caller, camera: call.video)], service: service)
        let store = CallStore(incoming: call, title: person.name, avatarURL: person.avatarURL, selfID: session.store.selfID, from: caller, service: service, media: media)
        store.resolve = { [weak self, weak store] user in
            if user == caller { return person }
            return self?.person(user, in: store?.call)
        }
        present(store, media: media)
        system.ringing(store)
        // Tells the server it rings here, and ends a call that is over already (cancelled before the push woke the phone).
        store.check()
    }

    // MARK: - Windows

    private func present(_ store: CallStore, media: CallMedia) {
        self.store = store
        voiceMessage.cancel()
        store.choiceLinger = Self.choiceTime
        // «Отключить звук» where the server takes it; the demo plays the server's part.
        if let session { store.canDeafen = session.config.preview || session.store.client.supports("call_deafen") }
        // People are added where the server takes it; the demo plays its part.
        if let session { store.canAddPeople = session.config.preview || session.store.client.supports("call_add") }
        // The call's MLS group where the server has it; the demo has no server and keeps the pairwise keys.
        if let session { CallMlsSupport.configure(store, serverTakesIt: !session.config.preview && session.store.client.supports(CallMlsSupport.capability)) }
        // A call that rang over an open lobby replaces it: a lobby left behind would keep every voice room from opening again.
        lobby = nil
        #if canImport(LiveKit)
        // LiveKit's senders use one key slot: the new key replaces it at once (LiveKitCallMedia.setFrameKey).
        if media is LiveKitCallMedia { store.keyActivationDelay = 0 }
        #endif
        let model = CallScreenModel(store: store, media: media)
        if let scene = Self.scene() { model.screenSize = scene.coordinateSpace.bounds.size }
        model.onMinimize = { [weak self] in self?.minimize() }
        model.onAccept = { [weak self, weak store] in if let self, let store { self.system.answer(store) } }
        model.onWaitingAccept = { [weak self] in self?.acceptWaiting() }
        model.onWaitingDecline = { [weak self] in self?.declineWaiting() }
        self.model = model
        keepConnected(true)
        store.onChange = { [weak self, weak model, weak store] in
            model?.objectWillChange.send()
            model?.storeChanged()
            guard let self, let store, self.store === store else { return }
            // Over: the system hears it now, not once the last line has been on screen. Until then it kept ringing a call the
            // caller had cancelled, and «Ответить» there answered nothing; and its audio session comes back for the busy tones.
            if store.phase.ended { self.system.ended(store) } else { self.system.update(store) }
            // A call minimized, or over with the app left, leaves as it always did: nobody looks at its screen to choose.
            if store.phase.ended, store.minimized || UIApplication.shared.applicationState == .background { store.choiceLinger = nil }
            // Over while another call waits, or while the very person I called was calling me: that one rings at once as any
            // incoming call (`finish`), not after this one's last line has been on screen. After this change is told, not from
            // inside it.
            if store.phase.ended, self.waiting != nil || self.crossed.map({ $0.id != store.call?.id }) == true {
                DispatchQueue.main.async { [weak self, weak store] in
                    if let self, let store, self.store === store { self.finish(store) }
                }
            }
            self.syncRingback()
            if store.lineBusy, self.busySaid !== store {
                self.busySaid = store
                self.busyTone.play(speaker: store.video)
            }
            // Who could not be rung when a call was placed to several people: said once.
            if let refusal = store.refusals.first, self.refusalSaid !== store {
                self.refusalSaid = store
                let name = self.person(refusal.user_id, in: store.call)?.name ?? Strings.Calls.participant
                switch refusal.reason {
                case "busy": model?.say(Strings.Calls.addBusy(name))
                case "old_app": model?.say(Strings.Calls.addOldApp(name))
                default: model?.say(Strings.Calls.addUnavailable(name))
                }
            }
            self.device.update(store)
            if store.minimized { self.syncCapsule() }
            self.syncPictureInPicture()
        }
        store.onFinish = { [weak self, weak store] in
            guard let self, let store, self.store === store else { return }
            self.finish(store)
        }
        // Someone who had left is in the call again: said over the call, as their coming back is let in by itself.
        store.onReturn = { [weak self, weak model, weak store] user in
            let name = self?.person(user, in: store?.call)?.name ?? Strings.Calls.participant
            model?.say(Strings.Calls.returned(name))
        }
        showScreen(AnyView(CallScreen(model: model)))
        #if DEBUG
        demoWaiting(store)
        #endif
        // What the folded screen shows where its own picture is not the small picture's (a video chat, a shown screen).
        let folded = UIHostingController(rootView: CallFoldedOverlay(model: model))
        folded.safeAreaRegions = []
        (screen?.rootViewController as? CallContainerController)?.setOverlay(folded)
        syncRingback()
        syncPictureInPicture()
    }

    /// CallKit activated or released the audio session (CallSystem): the ringback plays only while the session is the call's.
    func audioChanged() { syncRingback() }

    /// The ringback sounds while my personal call rings and there is a session to play it into: CallKit's, or its own in the demo.
    private func syncRingback() {
        guard let store, store.phase == .outgoing else { ringback.stop(); return }
        let preview = session?.config.preview ?? false
        guard preview || system.audioActive else { ringback.stop(); return }
        ringback.play(ownSession: preview, speaker: store.video)
    }

    // MARK: - Nobody took the call (`CallStore.offersNext`)

    /// How long the screen of a call nobody took waits for a choice.
    private static let choiceTime: TimeInterval = 60

    /// «Перезвонить»: the same call again, with video if it was; its screen takes this one's place.
    func callAgain() {
        guard let store, store.mayCallAgain, let session else { return }
        let known = session.store.conversations.first { $0.id == store.conversationID }
        guard let conversation = known ?? placed else { return }
        let video = store.video
        finish(store, replaced: true)
        call(conversation, video: video)
        // No call came of it (the person is blocked by now): the screen left up for it goes.
        if self.store == nil { dismissScreen() }
    }

    /// «Написать»: the screen goes, and the chat with the person opens, as from a tapped notification.
    func writeInstead() {
        guard let store, store.phase.ended else { return }
        let conversation = store.conversationID
        finish(store)
        // Another call rang in its place (`finish`): the chat would open under it.
        if self.store == nil { AppNotifications.shared.openChat(conversation) }
    }

    /// «Голосовое сообщение»: the chat opens and records at once, hands free, as after a slide up to the lock. The microphone
    /// waits for CallKit to give the call's audio session back.
    func voiceMessageInstead() {
        guard let store, store.offersNext else { return }
        let conversation = store.conversationID
        writeInstead()
        guard self.store == nil else { return }
        voiceMessage.start(in: conversation) { [weak self] in self.map { !$0.holdsAudio } ?? false }
    }

    /// `replaced`: a new call's screen comes at once in this one's window, so it stays up.
    private func finish(_ store: CallStore, replaced: Bool = false) {
        busyTone.stop()
        ringback.stop()
        system.ended(store)
        device.update(nil)
        self.store = nil
        model = nil
        voiceSpace = nil
        unwatchVoice?(); unwatchVoice = nil
        readingVoice?.cancel(); readingVoice = nil
        placed = nil
        if !replaced { dismissScreen() }
        capsule?.isHidden = true
        capsule = nil
        corner = .bottomRight
        large = false
        follow(false)
        syncPictureInPicture()
        keepConnected(false)
        NotificationCenter.default.post(name: .pairxGroupCallsChanged, object: nil)
        if let call = crossed {
            crossed = nil
            // Mine never became theirs (it failed first): theirs rings now, and is checked with the server.
            if store.call?.id != call.id { ring(call) }
        }
        // The call ended while another waited: that one rings as any incoming call, on its own screen.
        if let waiting, let session {
            self.waiting = nil
            ring(waiting.call, session: session, from: waiting.from, fromName: waiting.person.name)
        }
        if let go = next { next = nil; go() }
    }

    /// The chat socket carries every step of a call (answer, decline, hang up, the other side's), so it stays up while a call
    /// rings or runs, the app in the background included, and a little after, for the last steps to go out.
    private func keepConnected(_ on: Bool) {
        release?.cancel(); release = nil
        if on {
            guard let session, !session.config.preview else { return }
            session.store.setCallActive(true)
            if backgroundTask == .invalid {
                backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "pairx-call") { [weak self] in
                    MainActor.assumeIsolated { self?.endBackgroundTask() }
                }
            }
            return
        }
        release = Task { [weak self, weak session = self.session] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled, let self, self.store == nil else { return }
            session?.store.setCallActive(false)
            self.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// The call folds. With a picture, its screen itself shrinks into the small picture's place and shape and stays there —
    /// nothing replaces it, so nothing can blink; without one it slides away and the capsule shows.
    func minimize() {
        guard let store, !store.phase.ended else { return }
        // The store tells `onChange`, which runs `syncCapsule`: the screen folds there, or the capsule comes up.
        store.minimized = true
        syncCapsule()
        syncAway()
        syncPictureInPicture()
    }

    /// The call's screen comes back: growing out of its small picture, or sliding up where there was only the capsule.
    func expand(animated: Bool = true) {
        guard let store else { return }
        let wasMinimized = store.minimized
        store.minimized = false
        capsule?.isHidden = true
        follow(false)
        guard let screen, let container = screen.rootViewController as? CallContainerController else { return }
        if let scene = screen.windowScene { Self.closeKeyboard(in: scene) }
        if container.isFolded, !screen.isHidden {
            // It may have been fading out (`syncCapsule`).
            screen.alpha = 1
            if animated { container.fold(into: nil, fade: false) } else { container.unfoldNow() }
        } else if wasMinimized || screen.isHidden || container.leaving {
            screen.alpha = 1
            screen.isHidden = false
            container.slide(in: true)
        }
        // Whole already (a second tap, CallKit's answer over the call's own screen): it does not come up anew.
        // The controls come back and my camera goes to its corner while the screen grows.
        syncAway()
        syncPictureInPicture()
    }

    /// The call's screen shows the folded picture while the call is minimized or its picture is out of the app.
    private func syncAway() {
        guard let model else { return }
        let away = (store?.minimized ?? false) || pictureInPicture.isOut
        if model.away != away { model.away = away }
    }

    /// The keyboard of a chat's composer stays over every window of the app: the call's screen closes it as it comes up —
    /// answered, started or opened from its capsule.
    private static func closeKeyboard(in scene: UIWindowScene) {
        scene.windows.forEach { $0.endEditing(true) }
    }

    private func showScreen(_ content: AnyView) {
        guard let scene = Self.scene() else { return }
        let window: UIWindow
        if let screen { window = screen } else {
            window = CallWindow(windowScene: scene)
            window.windowLevel = .normal + 10
            window.overrideUserInterfaceStyle = .dark
            window.backgroundColor = .clear
            let container = CallContainerController()
            container.onTap = { [weak self] in self?.expand() }
            container.onDropped = { [weak self] center, velocity in self?.dropped(center, velocity) }
            container.onSized = { [weak self] large in self?.large = large; self?.syncCapsule() }
            window.rootViewController = container
        }
        guard let container = window.rootViewController as? CallContainerController else { return }
        // Over a folded call (a lobby opened beside it) the new screen comes up whole, as over a hidden one.
        let appearing = screen == nil || window.isHidden || container.isFolded || container.leaving
        if appearing { Self.closeKeyboard(in: scene) }
        let host = CallHostingController(rootView: content)
        host.view.backgroundColor = .black
        // The keyboard of the app under a folded call moves nothing in its picture; the call's own fields are on sheets.
        host.safeAreaRegions = .container
        container.show(host, offscreen: appearing)
        screen = window
        window.alpha = 1
        window.isHidden = false
        if appearing { container.slide(in: true) }
    }

    private func dismissScreen() {
        guard let window = screen else { return }
        screen = nil
        // On its way out it takes no touches: the next tap is meant for the app under it.
        window.isUserInteractionEnabled = false
        guard !window.isHidden, let container = window.rootViewController as? CallContainerController else { window.isHidden = true; return }
        // A folded call's picture fades where it stands; a whole screen slides away.
        if container.isFolded {
            UIView.animate(withDuration: 0.25, animations: { window.alpha = 0 }) { _ in window.isHidden = true }
        } else {
            container.slide(in: false) { window.isHidden = true }
        }
    }

    /// The minimized call, in its corner of the app (CallPlacement). While anyone's camera or screen is on it is the call's own
    /// screen, folded (CallContainerController); else the capsule, in a small window of its own.
    private func syncCapsule() {
        let container = screen?.rootViewController as? CallContainerController
        guard let store, let model, store.minimized, !store.phase.ended else { capsule?.isHidden = true; follow(false); return }
        guard let scene = screen?.windowScene ?? capsule?.windowScene ?? Self.scene() else { return }
        if model.hasPicture, let screen, let container {
            capsule?.isHidden = true
            follow(true)
            // A finger moves or sizes it: it settles once let go.
            guard !container.held else { return }
            let base = CallMiniLayout.size(model), scale = large ? CallPlacement.zoom : 1
            guard let frame = place(CGSize(width: base.width * scale, height: base.height * scale), in: scene) ?? container.foldedFrame else { return }
            // A video chat's or a shown screen's picture is one picture of the call, not the call's screen made small.
            let fade = !model.band
            container.isLarge = large
            container.label = store.isVoice ? Strings.Calls.voiceRoomBack(store.title) : store.kind == .party ? Strings.Calls.groupCallBack
                : store.isGroup ? Strings.Calls.videoChatBack
                : Strings.Calls.callBack(store.title, store.phase == .active ? CallText.duration(store.elapsed() ?? 0) : store.status())
            if screen.isHidden {
                // The picture came while only the capsule showed: it comes up in its place.
                container.place(in: frame, fade: fade)
                screen.alpha = 0
                screen.isHidden = false
                UIView.animate(withDuration: 0.25) { screen.alpha = 1 }
            } else if container.foldedFrame?.size == frame.size, container.fades == fade {
                container.move(to: frame)
            } else {
                container.fold(into: frame, fade: fade)
            }
            return
        }
        // No picture: the screen goes, sliding away if it was whole and fading if it was folded.
        if let screen, let container, !screen.isHidden {
            // Asked again while it is going, it goes on as it was: a second animation with nothing to change would end at once.
            if container.isFolded {
                if screen.alpha > 0 {
                    UIView.animate(withDuration: 0.25, animations: { screen.alpha = 0 }) { [weak self] _ in
                        if self?.store?.minimized == true, self?.model?.hasPicture != true { screen.isHidden = true }
                        screen.alpha = 1
                    }
                }
            } else if !container.leaving {
                container.slide(in: false) { [weak self] in
                    if self?.store?.minimized == true { screen.isHidden = true }
                }
            }
        }
        // The capsule keeps out of the way of an app's own strip back to the call.
        guard strips.isEmpty else { capsule?.isHidden = true; follow(false); return }
        let appearing = capsule?.isHidden != false
        if capsule == nil {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .normal + 9
            window.backgroundColor = .clear
            let controller = CallCapsuleController(store: store)
            controller.onTap = { [weak self] in self?.expand() }
            controller.onDropped = { [weak self] center, velocity in self?.dropped(center, velocity) }
            window.rootViewController = controller
            capsule = window
        }
        // Not hidden before it is measured: a window's controller has its traits (the text's size) once it shows.
        capsule?.isHidden = false
        follow(true)
        placeCapsule(animated: !appearing)
    }

    /// The capsule as wide as its words now, in its corner.
    private func placeCapsule(animated: Bool = true, velocity: CGPoint = .zero) {
        guard let capsule, !capsule.isHidden, let scene = capsule.windowScene, let controller = capsule.rootViewController as? CallCapsuleController, !controller.held else { return }
        // The app's theme, not the phone's.
        if let app = CallSurroundings.window(in: scene) { capsule.overrideUserInterfaceStyle = app.traitCollection.userInterfaceStyle }
        let size = controller.refresh(room: scene.coordinateSpace.bounds.width - 2 * CallPlacement.side)
        guard let frame = place(size, in: scene) else { return }
        controller.settle(at: frame, velocity: velocity, animated: animated)
    }

    /// Where a minimized call of `size` stands now: its corner, clear of the app's bars. Nothing while a page is half swiped away.
    private func place(_ size: CGSize, in scene: UIWindowScene) -> CGRect? {
        guard let window = CallSurroundings.window(in: scene) else {
            return CallPlacement.frame(size, at: corner, in: scene.coordinateSpace.bounds, taken: .init(top: 47, bottom: 83))
        }
        return taken(in: window, right: !corner.isLeft).map { CallPlacement.frame(size, at: corner, in: window.bounds, taken: $0) }
    }

    private func taken(in window: UIWindow, right: Bool) -> CallPlacement.Edges? {
        CallSurroundings.taken(in: window, keyboard: keyboard.map { window.convert(CGPoint(x: 0, y: $0), from: window.screen.coordinateSpace).y }, right: right)
    }

    /// The person let go of the minimized call: it goes to the corner it was thrown at, and stays there through the call.
    private func dropped(_ center: CGPoint, _ velocity: CGPoint) {
        guard let scene = screen?.windowScene ?? capsule?.windowScene, let window = CallSurroundings.window(in: scene),
              let taken = taken(in: window, right: true) else { syncCapsule(); return }
        corner = CallPlacement.corner(from: center, velocity: velocity, in: window.bounds, taken: taken)
        if let container = screen?.rootViewController as? CallContainerController, container.isFolded, screen?.isHidden == false {
            guard let size = container.foldedFrame?.size, let frame = place(size, in: scene) else { return }
            container.move(to: frame, velocity: velocity)
        } else {
            placeCapsule(velocity: velocity)
        }
    }

    /// While the call is minimized its place follows the app: a chat opened or left, the tab bar gone, the composer grown, the
    /// screen turned. Several times a second, for nothing in the app tells of all of these; the time in the capsule ticks with it.
    private func follow(_ on: Bool) {
        guard on else { following?.invalidate(); following = nil; return }
        guard following == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.syncPlace() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        following = timer
    }

    private func syncPlace() {
        guard let store, store.minimized, !store.phase.ended else { follow(false); return }
        if let container = screen?.rootViewController as? CallContainerController, container.isFolded, screen?.isHidden == false {
            // Out of the app the picture is the system's, and the place it comes back to stays.
            guard !container.held, !pictureInPicture.isOut, let scene = screen?.windowScene, let size = container.foldedFrame?.size,
                  let frame = place(size, in: scene) else { return }
            container.move(to: frame)
        } else {
            placeCapsule()
        }
    }

    /// The keyboard comes up under a minimized call and takes it along.
    private func watchKeyboard() {
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                let screen = UIScreen.main.bounds
                // One that floats over an iPad's screen takes no edge.
                self.keyboard = frame.height > 0 && frame.minY < screen.maxY && frame.maxY >= screen.maxY - 1 ? frame.minY : nil
                // Once the chat has laid itself out over it.
                DispatchQueue.main.async { [weak self] in if self?.following != nil { self?.syncPlace() } }
            }
        }
    }

    /// Picture in picture flies out of the folded screen while the call is minimized, and else out of the part of the call's
    /// screen that the small picture would show (CallPictureInPicture). A call that still rings here has no picture of its own
    /// to keep.
    private func syncPictureInPicture() {
        guard let store, let model, store.phase != .incoming, model.hasPicture else { pictureInPicture.update(model: nil, source: nil); return }
        let container = screen?.rootViewController as? CallContainerController
        container?.setAnchor(for: CallMiniLayout.size(model))
        // One view in both cases: it stands on the folded picture, or on the part of the whole screen that picture shows.
        let source = store.minimized && !(container?.isFolded == true && screen?.isHidden == false) ? nil : container?.anchor
        pictureInPicture.update(model: model, source: source)
    }

    static func scene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    // MARK: - Media and service

    private func makeService(_ session: ChatSession, voice: Bool = false) -> CallService {
        // A voice room in the demo goes through the demo chat server, which keeps its rooms (DemoSpaces); only the media is scripted.
        if voice && session.config.preview { return DemoVoiceService(chat: ChatCallService(client: session.store.client)) }
        return session.config.preview ? DemoCallService(selfID: session.store.selfID) : ChatCallService(client: session.store.client)
    }

    private func makeMedia(_ session: ChatSession, people: [DemoCallMedia.Person], service: CallService) -> CallMedia {
        if session.config.preview {
            // The demo's people take being added to, and those I add come in a moment later, named as my chats name them.
            let demo = service as? DemoCallService
            demo?.name = { [weak session] user in session?.store.conversations.first { !$0.isGroup && $0.peer_id == user }?.name ?? "" }
            var people = people
            #if DEBUG
            // `-demoCallNoAnswer`, `-demoCallBusy`: the person called does not take the call, to see what its screen offers then.
            let arguments = ProcessInfo.processInfo.arguments
            demo?.refusal = arguments.contains("-demoCallNoAnswer") ? .missed : arguments.contains("-demoCallBusy") ? .busy : nil
            if demo?.refusal != nil, people.count == 1 { people = [] }
            // `-demoCallPeople 7`: a call of several with that many others and no shown screen, to see how the tiles lie.
            let count = UserDefaults.standard.integer(forKey: "demoCallPeople")
            if count > 0, people.count > 1 {
                let known = people.map(\.userID) + ["104", "105", "106", "107", "108", "109", "110", "111", "112"].filter { id in !people.contains { $0.userID == id } }
                people = known.prefix(count).enumerated().map { DemoCallMedia.Person(userID: $1, camera: $0 % 3 != 2) }
            }
            #endif
            let media = DemoCallMedia(people: people, service: demo)
            media.takesAdding = true
            return media
        }
        #if canImport(LiveKit)
        return LiveKitCallMedia(system: system)
        #else
        return UnavailableCallMedia()
        #endif
    }

    /// The demo group has a video chat going, so its bar can be seen.
    private static func demoGroupCalls() -> [String: CallInfo] {
        [DemoCallService.groupConversation: CallInfo(id: "demo-group-call", conversation_id: DemoCallService.groupConversation, kind: .group, video: true,
                                                     state: "active", created_by: "103", participants: 3, started_at: Date().timeIntervalSince1970 - 600)]
    }
}

/// A builds without the media SDK: the call ends with an explanation instead of hanging.
@MainActor final class UnavailableCallMedia: CallMedia {
    var onEvent: ((CallMediaEvent) -> Void)?
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        throw ChatError.server(code: 0, message: Strings.Calls.unavailableBuild)
    }
    func disconnect() {}
    func setMicrophone(_ on: Bool) async {}
    func setCamera(_ on: Bool) async {}
    func switchCamera() async {}
    func setSpeaker(_ on: Bool) {}
    func publish(attributes: [String: String]) async {}
    func setFrameKey(_ key: Data, index: Int, for identity: String) {}
}

/// Light status bar over the dark call screen.
final class CallHostingController: UIHostingController<AnyView> {
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

/// The call's window lets every touch outside a folded call through to the app under it, and every touch while it slides away.
final class CallWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let container = rootViewController as? CallContainerController else { return super.hitTest(point, with: event) }
        if container.leaving { return nil }
        guard container.isFolded else { return super.hitTest(point, with: event) }
        let picture = container.picture
        return picture.bounds.contains(convert(point, to: picture)) ? picture : nil
    }
}

/// The call window's root: it holds the screen (lobby or call), slides it in and out, and folds it into a small picture
/// that stays over the app while the call is minimized. The folded picture is the screen itself, scaled to the picture's
/// width and cropped to its shape — no other view takes its place, so folding and unfolding have no seam. UIKit lays out a
/// window's root view itself, so only views under it carry a transform.
final class CallContainerController: UIViewController {
    private var current: UIViewController?
    /// The screen's frame: the whole window, or the small picture while folded.
    private let clip = UIView()
    /// The shadow under the folded picture.
    private let shade = UIView()
    /// The hairline round the folded picture.
    private let rim = UIView()
    /// What the folded picture shows instead of the scaled screen, where the two differ (`fold(into:fade:)`).
    private var overlay: UIViewController?
    /// Where picture in picture flies out of and into (CallPictureInPicture): the folded picture's place, or the part of the
    /// whole screen that picture shows.
    let anchor = UIView()
    private var anchorSize = CallMiniLayout.tall
    private(set) var foldedFrame: CGRect?
    private(set) var fades = false
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
    /// A tap on the folded picture.
    var onTap: (() -> Void)?
    /// The folded picture let go: its middle and the finger's speed. CallCenter moves it to its corner (`move`).
    var onDropped: ((CGPoint, CGPoint) -> Void)?
    /// A pinch left the folded picture in its larger size, or its smaller one.
    var onSized: ((Bool) -> Void)?
    /// The size it has now, for a pinch to begin from.
    var isLarge = false
    /// Fingers hold the folded picture: nothing else moves it meanwhile.
    private(set) var held = false
    /// The folded picture on its way to its corner; a finger stops it there.
    private var settling: UIViewPropertyAnimator?
    /// The screen is sliding away.
    private(set) var leaving = false
    /// Counts the ways the screen was sent: a slide overtaken by another does not run its completion, which would hide the
    /// screen that has come back meanwhile.
    private var moves = 0
    /// What the folded picture is called for VoiceOver.
    var label: String? { didSet { clip.accessibilityLabel = label } }

    var isFolded: Bool { foldedFrame != nil }
    /// The folded picture, for touches and for picture in picture.
    var picture: UIView { clip }

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
        shade.backgroundColor = .black
        shade.layer.cornerCurve = .continuous
        shade.layer.shadowColor = UIColor.black.cgColor
        shade.layer.shadowOpacity = 0.35
        shade.layer.shadowRadius = 12
        shade.layer.shadowOffset = CGSize(width: 0, height: 6)
        shade.alpha = 0
        shade.isUserInteractionEnabled = false
        view.addSubview(shade)
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        clip.accessibilityTraits = .button
        view.addSubview(clip)
        rim.layer.cornerCurve = .continuous
        rim.layer.borderWidth = 1
        rim.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        rim.isUserInteractionEnabled = false
        rim.alpha = 0
        clip.addSubview(rim)
        anchor.backgroundColor = .clear
        anchor.isUserInteractionEnabled = false
        view.addSubview(anchor)
        tap.isEnabled = false
        pan.isEnabled = false
        pan.maximumNumberOfTouches = 1
        pinch.isEnabled = false
        clip.addGestureRecognizer(tap)
        clip.addGestureRecognizer(pan)
        clip.addGestureRecognizer(pinch)
    }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var childForStatusBarStyle: UIViewController? { nil }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        anchor.frame = foldedFrame ?? CallMiniLayout.band(anchorSize, in: view.bounds)
        guard !isFolded else { return }
        let slid = clip.transform
        clip.transform = .identity
        apply(nil, fade: false)
        clip.transform = slid
    }

    func setAnchor(for size: CGSize) {
        anchorSize = size
        anchor.frame = foldedFrame ?? CallMiniLayout.band(size, in: view.bounds)
    }

    /// `overlay`: drawn over the folded screen where the small picture is not the screen made small. It keeps the small
    /// picture's size and rides in the middle of `clip`, unseen until the screen folds with `fade`.
    func setOverlay(_ controller: UIViewController?) {
        if let old = overlay {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        overlay = controller
        guard let controller else { return }
        addChild(controller)
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        controller.view.autoresizingMask = []
        controller.view.alpha = 0
        clip.insertSubview(controller.view, belowSubview: rim)
        controller.didMove(toParent: self)
        layoutOverlay(size: foldedFrame?.size ?? anchorSize)
    }

    /// The overlay is laid out in the small picture's own size and scaled to the larger one, so a pinch lays nothing out anew.
    private func layoutOverlay(size: CGSize) {
        guard let view = overlay?.view else { return }
        let base = size.width > size.height ? CallMiniLayout.wide : CallMiniLayout.tall
        view.bounds = CGRect(origin: .zero, size: base)
        view.transform = CGAffineTransform(scaleX: size.width / base.width, y: size.width / base.width)
        view.center = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
    }

    /// Replaces the screen in place; `offscreen` parks it below the edge for `slide(in:)`.
    func show(_ child: UIViewController, offscreen: Bool) {
        let old = current
        addChild(child)
        let slid = clip.transform
        clip.transform = .identity
        // The screen keeps its own size whatever `clip` is folded to.
        child.view.autoresizingMask = []
        clip.insertSubview(child.view, at: 0)
        child.didMove(toParent: self)
        if let old {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        current = child
        apply(nil, fade: false)
        clip.transform = offscreen ? Self.below(view) : slid
        setNeedsStatusBarAppearanceUpdate()
    }

    func slide(in entering: Bool, completion: (() -> Void)? = nil) {
        guard current != nil else { completion?(); return }
        stopSettling()
        moves += 1
        leaving = !entering
        let move = moves
        let finished: (Bool) -> Void = { [weak self] _ in
            guard let self, self.moves == move else { return }
            self.leaving = false
            completion?()
        }
        if entering, isFolded || clip.transform == .identity {
            // From where it was folded to, or shown already: it comes up whole from below.
            clip.transform = .identity
            apply(nil, fade: false)
            clip.transform = Self.below(view)
        }
        let animations = { self.clip.transform = entering ? .identity : Self.below(self.view) }
        if entering {
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0, options: [.allowUserInteraction],
                           animations: animations, completion: finished)
        } else {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut], animations: animations, completion: finished)
        }
    }

    /// The whole screen back, at once.
    func unfoldNow() {
        stopSettling()
        moves += 1; leaving = false
        UIView.performWithoutAnimation {
            clip.transform = .identity
            apply(nil, fade: false)
        }
    }

    /// The screen folded where the small picture stands, at once.
    func place(in rect: CGRect, fade: Bool) {
        stopSettling()
        moves += 1; leaving = false
        UIView.performWithoutAnimation {
            clip.transform = .identity
            apply(rect, fade: fade)
        }
    }

    /// Shrinks the screen into `rect`, the small picture's place: its frame takes the picture's shape while the screen inside
    /// scales to the picture's width, so that the middle of the screen is what is left. Nothing given grows it back.
    /// `fade`: the small picture shows something else than the screen made small (one person of a video chat, a shown
    /// screen): that fades in over it on the way, and out on the way back.
    func fold(into rect: CGRect?, fade: Bool, completion: (() -> Void)? = nil) {
        guard current != nil else { completion?(); return }
        stopSettling()
        moves += 1; leaving = false
        clip.transform = .identity
        if let rect, !isFolded { layoutOverlay(size: rect.size) }
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: { self.apply(rect, fade: fade) }) { _ in completion?() }
    }

    /// The folded picture to another place in the same size, with the speed a finger left it.
    func move(to rect: CGRect, velocity: CGPoint = .zero) {
        guard let foldedFrame, foldedFrame != rect || velocity != .zero, !held else { return }
        stopSettling()
        let from = CGPoint(x: clip.center.x, y: clip.center.y), to = CGPoint(x: rect.midX, y: rect.midY)
        let animator = CallSpring.animator(from: from, to: to, velocity: velocity)
        animator.addAnimations { self.apply(rect, fade: self.fades) }
        settling = animator
        animator.startAnimation()
    }

    /// Where it is on its way becomes where it stands, for a finger or another move to take it on from there.
    private func stopSettling() {
        guard let settling else { return }
        self.settling = nil
        guard settling.state == .active else { return }
        settling.stopAnimation(true)
        if foldedFrame != nil { foldedFrame = CGRect(x: clip.center.x - clip.bounds.width / 2, y: clip.center.y - clip.bounds.height / 2, width: clip.bounds.width, height: clip.bounds.height) }
    }

    /// Called with no transform on `clip`.
    private func apply(_ rect: CGRect?, fade: Bool) {
        foldedFrame = rect
        fades = rect != nil && fade
        tap.isEnabled = rect != nil
        pan.isEnabled = rect != nil
        pinch.isEnabled = rect != nil
        clip.isAccessibilityElement = rect != nil
        // VoiceOver: the call's screen is all there is; folded, it is one button and the app under it is there to use.
        view.window?.accessibilityViewIsModal = rect == nil
        view.accessibilityElements = rect == nil ? nil : [clip]
        let frame = rect ?? view.bounds
        let scale = rect.map { $0.width / max(view.bounds.width, 1) } ?? 1
        let radius: CGFloat = rect == nil ? 0 : CallMiniLayout.radius
        clip.bounds = CGRect(origin: .zero, size: frame.size)
        clip.center = CGPoint(x: frame.midX, y: frame.midY)
        clip.layer.cornerRadius = radius
        shade.bounds = clip.bounds
        shade.center = clip.center
        shade.layer.cornerRadius = radius
        shade.alpha = rect == nil ? 0 : 1
        rim.frame = clip.bounds
        rim.layer.cornerRadius = radius
        rim.alpha = rect == nil ? 0 : 1
        anchor.frame = rect ?? CallMiniLayout.band(anchorSize, in: view.bounds)
        if let content = current?.view {
            content.bounds = CGRect(origin: .zero, size: view.bounds.size)
            content.center = CGPoint(x: frame.width / 2, y: frame.height / 2)
            content.transform = CGAffineTransform(scaleX: scale, y: scale)
            content.alpha = fades ? 0 : 1
        }
        if let overlay = overlay?.view {
            if let rect { layoutOverlay(size: rect.size) }
            overlay.center = CGPoint(x: frame.width / 2, y: frame.height / 2)
            overlay.alpha = fades ? 1 : 0
        }
    }

    @objc private func tapped() { onTap?() }

    /// The folded picture follows the finger; let go, it flies to the corner it was thrown at.
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { stopSettling(); held = true }
        let over = gesture.state != .began && gesture.state != .changed
        // Let go even if the call has unfolded under the fingers.
        defer { if over { held = false } }
        guard held, var frame = foldedFrame else { return }
        let moved = gesture.translation(in: view)
        gesture.setTranslation(.zero, in: view)
        frame.origin.x += moved.x
        frame.origin.y += moved.y
        UIView.performWithoutAnimation { self.apply(frame, fade: self.fades) }
        guard over else { return }
        held = false
        onDropped?(CGPoint(x: frame.midX, y: frame.midY), gesture.state == .ended ? gesture.velocity(in: view) : .zero)
    }

    /// Two fingers size the folded picture, as the system's picture in picture; it has two sizes and takes the nearer one.
    /// Both have one shape, so what they show of the call's screen is the same, and folding stays seamless.
    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began { stopSettling(); held = true }
        let over = gesture.state != .began && gesture.state != .changed
        // Let go even if the call has unfolded under the fingers.
        defer { if over { held = false } }
        guard held, let frame = foldedFrame else { return }
        let base = frame.width > frame.height ? CallMiniLayout.wide : CallMiniLayout.tall
        let scale = CallPlacement.pinched(gesture.scale, large: isLarge)
        let size = CGSize(width: base.width * scale, height: base.height * scale)
        UIView.performWithoutAnimation {
            self.apply(CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height), fade: self.fades)
        }
        guard over else { return }
        held = false
        onSized?(gesture.state == .ended ? CallPlacement.large(after: scale, velocity: gesture.velocity) : isLarge)
    }

    private static func below(_ view: UIView) -> CGAffineTransform {
        CGAffineTransform(translationX: 0, y: view.bounds.height > 0 ? view.bounds.height : 2000)
    }
}
