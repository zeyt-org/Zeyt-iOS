import Foundation

public enum ConnectionState: String, Decodable, Sendable { case connecting, connected, offline, stopped }

/// Where the last ticket pointed, kept between launches: the first socket of a launch opens there while its ticket is still being
/// asked for (`ChatClient.connect`). A public address, nothing of the account.
public struct SocketAddress: Sendable {
    public var load: @Sendable () -> URL?
    public var save: @Sendable (URL) -> Void
    public init(load: @escaping @Sendable () -> URL?, save: @escaping @Sendable (URL) -> Void) { self.load = load; self.save = save }
    public static let none = SocketAddress(load: { nil }, save: { _ in })
    public static let defaults = SocketAddress(load: { UserDefaults.standard.string(forKey: "zeyt.socket.address").flatMap(URL.init(string:)) },
                                               save: { UserDefaults.standard.set($0.absoluteString, forKey: "zeyt.socket.address") })
}

/// Session-scoped transport: identify with a fresh ticket, correlate replies, keep alive, reconnect with
/// backoff and never replay a write. Port of src/chat/client.ts.
@MainActor public final class ChatClient {
    public typealias Ticket = @Sendable () async throws -> ChatTicket
    public var onState: ((ConnectionState, String) -> Void)?
    public var onReady: ((String, Set<String>) -> Void)?
    public var onChanged: ((ChatChange) -> Void)?
    public var onPresence: ((_ user: String, _ online: Bool, _ seenAt: Double?, _ activity: AppActivity?) -> Void)?
    /// Who is in the app of a chat's message now (`app_present`, to a client that said so).
    public var onAppPresent: ((_ conversation: String, _ message: String, _ users: [String]) -> Void)?
    /// Whether my own presence is shown to dialog peers; nil from servers without the feature.
    public private(set) var presenceVisible: Bool?
    public private(set) var nameHidden: Bool?
    public private(set) var groupPrivacy: String?
    /// «Кто может мне писать» as `ready` said it.
    public private(set) var messagePrivacy: String?
    public var onTyping: ((_ conversation: String, _ user: String, _ typing: Bool) -> Void)?
    /// Calls of this account; the call center listens, since a call outlives the open chat.
    public var onCall: ((CallFrame) -> Void)?
    /// Events of a call's MLS group to this device: for the call going on here.
    public var onCallMls: ((CallMlsEvent) -> Void)?
    /// Hints about stories; the stories store listens.
    public var onStories: ((StoryFrame) -> Void)?
    public var onFriendRequest: ((FriendRequestFrame) -> Void)?
    /// A shared folder's invitation or request (`drive_shares`): only a client that adds `drive_shares` to
    /// `extraCapabilities` gets it, so an app says it only where something listens (the Mac's «Общие»).
    public var onDriveShares: ((_ share: String, _ kind: String) -> Void)?
    /// «Новый вход» (`key_link`, to a client that says `mls`); KeysStore listens.
    public var onKeyLink: ((Data) -> Void)?
    /// An MLS group's log moved on (`mls`): `SealedChats` reads it.
    public var onMls: ((Data) -> Void)?
    /// Live streaming draft from a bot (`bot_draft`, capability `bot_drafts`).
    public var onBotDraft: ((BotDraft) -> Void)?
    /// Reconnect delay for attempt `retry` (0-based); tests shorten it. The first comes almost at once, spread a little so
    /// that a server release does not bring every client back in the same instant; then 1, 2, 4, 8 and 15 seconds.
    public var delay: (Int) -> TimeInterval = { retry in
        retry == 0 ? Double.random(in: 0.05..<0.5) : min(15, pow(2, Double(min(retry - 1, 4)))) + Double.random(in: 0..<0.3)
    }

    private let ticket: Ticket
    private let transports: ChatTransportFactory
    private let requestTimeout: TimeInterval
    private let handshakeTimeout: TimeInterval
    private let heartbeatInterval: TimeInterval
    private let address: SocketAddress
    private var transport: ChatTransport?
    private var generation = 0
    /// What only one of the apps built on this client takes, said to the server beside the rest. The iPhone app adds
    /// `call_add` once it shows calls people are added to; the Mac does not yet.
    public static var extraCapabilities: [String] = []
    private var enabled = false
    private(set) public var isConnected = false
    private var retry = 0
    /// Since when this socket is ready: only one that lasted `steady` seconds starts the backoff anew. A server that takes a
    /// connection and drops it at once was asked several times a second, for ever.
    private var readyAt: Date?
    public var steady: TimeInterval = 10
    /// The network changed while a connection was being made: it starts again unless it is ready first (`networkChanged`).
    private var renew: Task<Void, Never>?
    /// Since when a connection is being made: one begun on a network that is gone by now would sit out its whole time.
    private var connectingAt: Date?
    /// How old such an attempt is before a change of the network starts it again.
    public var stale: TimeInterval = 2
    /// The app connects without being on the screen (a reply from a notification): `identify` says so, and the socket counts
    /// as «not in the app» from its first moment.
    public var background = false
    /// The current socket named itself so.
    private var identifiedAway = false
    /// Answers that are as long as the person's chats are many: on a slow network one takes longer than any other request.
    private static let long: Set<String> = ["list", "messages", "difference"]
    /// The last such answer did not come in its usual time, or its socket was replaced for its silence. A frame shows only once
    /// it is whole (URLSession tells nothing of its parts), so it may have been on its way over a slow network, and the next try
    /// would lose it the same way, for ever: that one gets three times as long, and its socket may be silent meanwhile.
    private var slow = false
    /// The proof on its way is after a change of network: it waits for no long answer.
    private var hurried = false
    private var awaitsLong: Bool { pending.values.contains { $0.long != nil } }
    private var bearsSilence: Bool { slow && !hurried && awaitsLong }
    private var nextId = 0
    /// When the current socket last said anything at all.
    private var heardAt: Date?
    /// The proof of a live socket on its way (`prove`).
    private var proving: Task<Void, Never>?
    /// How long a request may meet complete silence before the socket has to prove itself, and how long the proof may take. A
    /// dead socket is then replaced within seconds of the first tap instead of at the next heartbeat, up to 35 s later.
    public var quiet: TimeInterval = 3
    public var proofTimeout: TimeInterval = 3
    /// How long into a proof another socket begins to open beside the silent one.
    public var spareAfter: TimeInterval = 1
    private var quietUntil = Date.distantPast
    /// How long a move to another way waits for the answers of the old socket (`routeChanged`).
    public var moveWithin: TimeInterval = 1
    private var moving: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    /// A socket opened before it is needed: beside the ticket's request (`connect`) or beside a silent one (`prove`). Nothing is
    /// said on it until it becomes the socket.
    private struct Ahead { let transport: ChatTransport; let url: URL; let since: Date; let opening: Task<Void, Error> }
    private var ahead: Ahead?
    /// The server drops a socket that says nothing for 8 s (`identify_timeout`): an older one is not used.
    public var aheadLife: TimeInterval = 6
    /// The device has a network at all: without one nothing waits for the reconnect.
    private var networkAvailable = true
    /// How long a read, or a change not sent yet, waits for a reconnect in progress instead of failing at once.
    public var patience: TimeInterval = 5
    private var nextWaiter = 0
    private var waiters: [Int: (continuation: CheckedContinuation<Void, Error>, timer: Task<Void, Never>)] = [:]
    private var pending: [Int: (continuation: CheckedContinuation<Data?, Error>, timer: Task<Void, Never>, long: Date?)] = [:]
    private var reconnect: Task<Void, Never>?
    /// The reconnect is still sitting out its delay.
    private var waiting = false
    private var handshake: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var features: Set<String> = []
    /// `features` of the last `ready`, not cleared when the socket goes (`offers`).
    private var offered: Set<String> = []
    /// The hosts of the media storage this server named in `ready` (EncryptedMedia).
    public private(set) var mediaHosts: [String] = []
    /// What the phones load by themselves, as the last `ready` said it (MediaRules).
    public private(set) var mediaRules: Data?
    /// The key from the last `ready` and the address it belongs to: a reconnect identifies with it at once instead of
    /// asking the app for a ticket first. Memory only.
    private var resume: (key: String, url: URL)?
    /// This connection was opened with the resume key; a refusal before `ready` may mean that it is no longer good (`refusals`).
    private var resuming = false
    /// How the server says that the key, the session or the person is not let in. Anything else (503, 429, no code at all) is a
    /// service that is away for a moment (`complete_identify`): the key is as good as before.
    private static let refused: Set<Int> = [400, 401, 403]
    /// Such passing refusals of the key in a row, and how many of them it takes to ask for a ticket after all.
    private var refusals = 0
    private static let refusalsBeforeTicket = 4
    /// Where the current socket goes.
    private var socketURL: URL?
    /// The server asked to reconnect (a release): the next attempt waits this long instead of the backoff.
    private var planned: TimeInterval?
    /// Since when the client is moving to the next server instance; the chat does not call that a lost connection.
    public private(set) var movingSince: Date?
    /// The app is in front; the server learns it on every connection that supports `app_state`.
    private var appActive = true
    /// Changes whenever a new socket is used: operation scopes compare it instead of object identity.
    private(set) public var socketID = 0

    public init(ticket: @escaping Ticket, transports: ChatTransportFactory, requestTimeout: TimeInterval = 10, handshakeTimeout: TimeInterval = 12, heartbeatInterval: TimeInterval = 25, address: SocketAddress = .none) {
        self.address = address
        self.ticket = ticket; self.transports = transports; self.requestTimeout = requestTimeout; self.handshakeTimeout = handshakeTimeout; self.heartbeatInterval = heartbeatInterval
    }

    public func supports(_ feature: String) -> Bool { features.contains(feature) }
    public func offers(_ feature: String) -> Bool { offered.contains(feature) }

    /// The app went to the background or came back: the server stops counting this socket as
    /// «в сети», so pushes go out and peers see the last visit, while the socket stays for a quick return.
    public func setAppActive(_ active: Bool) {
        guard appActive != active else { return }
        appActive = active
        guard isConnected, features.contains("app_state") else { return }
        Task { [weak self] in _ = try? await self?.perform("app_state", ["active": active], timeout: 4) }
    }

    public func start() {
        stop()
        enabled = true
        retry = 0
        Task { await connect() }
    }

    public func stop() {
        enabled = false
        planned = nil; movingSince = nil
        generation += 1
        reconnect?.cancel(); reconnect = nil; waiting = false
        cleanup()
        slow = false
        dropAhead()
        giveUpWaiting()
    }

    public func setNetwork(available: Bool) {
        networkAvailable = available
        if !available { giveUpWaiting() }
    }

    /// The network came back or changed. A reconnect that is sitting out its delay starts now; a live socket
    /// proves itself with a ping instead of staying silently dead until the next heartbeat; a connection still being made
    /// gets `stale` seconds in all, then starts again on the network there is.
    public func networkChanged(probeTimeout: TimeInterval = 4) {
        guard enabled else { return }
        if waiting {
            reconnect?.cancel(); reconnect = nil; waiting = false
            retry = 0
            Task { await connect() }
        } else if isConnected {
            // A socket of the network before is most likely dead, whatever it was bringing.
            slow = false; hurried = true
            prove(within: probeTimeout)
        } else if let connectingAt {
            let left = stale - Date().timeIntervalSince(connectingAt)
            if left <= 0 { planned = 0; lost(generation); return }
            guard renew == nil else { return }
            let generation = self.generation
            renew = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
                guard !Task.isCancelled, let self, generation == self.generation, !self.isConnected else { return }
                self.renew = nil
                self.planned = 0
                self.lost(generation)
            }
        }
    }

    /// The way to the server changed (ServerRoute): a live socket on the old way is replaced, resuming the session, since that way
    /// may still answer a ping and stall later. The next one opens beside it at once, and answers already on their way have
    /// `moveWithin` seconds to come. A reconnect that is waiting starts now, and so does a connection still being made.
    public func routeChanged() {
        guard enabled else { return }
        if waiting { networkChanged(); return }
        guard moving == nil else { return }
        guard isConnected, !pending.isEmpty else { planned = 0; lost(generation); return }
        dropAhead()
        if let socketURL { openAhead(socketURL) }
        let generation = self.generation, until = Date().addingTimeInterval(moveWithin)
        moving = Task { [weak self] in
            while let self, generation == self.generation, !self.pending.isEmpty, Date() < until { try? await Task.sleep(nanoseconds: 20_000_000) }
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            self.planned = 0
            self.lost(generation, keepingAhead: true)
        }
    }

    /// A socket that may be dead answers a ping within `timeout`, or is replaced. Anything it says meanwhile counts as well.
    /// Another socket begins to open beside it once it has been silent for `spareAfter`: a dead one is then replaced at once.
    /// One that may be bringing a long answer over a slow network (`slow`) is left to bring it.
    private func prove(within timeout: TimeInterval) {
        guard enabled, isConnected, proving == nil else { return }
        let generation = self.generation, asked = Date()
        let spare = Task { [weak self, spareAfter] in
            try? await Task.sleep(nanoseconds: UInt64(spareAfter * 1_000_000_000))
            guard !Task.isCancelled, let self, generation == self.generation, !self.heard(since: asked), !self.bearsSilence, let url = self.socketURL else { return }
            self.openAhead(url)
        }
        proving = Task { [weak self] in
            defer { spare.cancel() }
            let answered: Bool
            do { _ = try await self?.perform("ping", [:], timeout: timeout); answered = true } catch { answered = false }
            guard let self, generation == self.generation else { return }
            self.proving = nil
            if answered || self.heard(since: asked) || self.bearsSilence { self.hurried = false; self.dropAhead() } else { self.silent(generation) }
        }
    }
    private func heard(since: Date) -> Bool { heardAt.map { $0 >= since } ?? false }

    /// The socket did not open in time or does not answer: its way is looked at, and another socket takes its place, at once
    /// when this one had been working.
    private func silent(_ generation: Int) {
        guard enabled, generation == self.generation else { return }
        if isConnected { slow = awaitsLong && !hurried }
        transport?.stalled()
        if let readyAt, Date().timeIntervalSince(readyAt) >= steady { planned = planned ?? 0 }
        lost(generation, keepingAhead: true)
    }

    /// After a request leaves: complete silence for `quiet` seconds has the socket prove itself. A long message gets the time its
    /// bytes take on a slow uplink, as the ping waits behind it.
    private func watch(bytes: Int) {
        quietUntil = max(quietUntil, Date().addingTimeInterval(quiet + Double(bytes) / 20_000))
        guard watching == nil else { return }
        let generation = self.generation
        watching = Task { [weak self] in
            while let self, generation == self.generation, !self.pending.isEmpty {
                let from = Date(), until = self.quietUntil
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, until.timeIntervalSinceNow) * 1_000_000_000))
                guard !Task.isCancelled, generation == self.generation else { return }
                if self.quietUntil > until { continue }
                if !self.pending.isEmpty, !self.heard(since: from) { self.prove(within: self.proofTimeout) }
                self.quietUntil = Date().addingTimeInterval(self.quiet)
            }
            if let self, generation == self.generation { self.watching = nil }
        }
    }

    private func openAhead(_ url: URL) {
        guard ahead == nil, url.scheme == "wss" else { return }
        let transport = transports.make()
        ahead = Ahead(transport: transport, url: url, since: Date(), opening: Task { try await transport.open(url: url) })
    }
    private func dropAhead() { ahead?.transport.close(); ahead = nil }
    /// The socket opened ahead, when it goes to `url` and the server still keeps it.
    private func takeAhead(_ url: URL) -> Ahead? {
        guard let ahead, ahead.url == url, Date().timeIntervalSince(ahead.since) < aheadLife else { dropAhead(); return nil }
        self.ahead = nil
        return ahead
    }

    private func cleanup() {
        features.removeAll()
        isConnected = false
        readyAt = nil; connectingAt = nil; heardAt = nil
        proving?.cancel(); proving = nil
        moving?.cancel(); moving = nil
        watching?.cancel(); watching = nil; quietUntil = .distantPast
        renew?.cancel(); renew = nil
        hurried = false
        handshake?.cancel(); handshake = nil
        heartbeat?.cancel(); heartbeat = nil
        reader?.cancel(); reader = nil
        transport?.close()
        transport = nil
        let rejected = pending
        pending.removeAll()
        for (_, item) in rejected {
            item.timer.cancel()
            item.continuation.resume(throwing: ChatError.server(code: 0, message: Strings.Client.interrupted))
        }
    }

    private func lost(_ generation: Int, _ message: String = Strings.Client.reconnecting, terminal: Bool = false, keepingAhead: Bool = false) {
        guard enabled, generation == self.generation else { return }
        self.generation += 1
        if let readyAt, Date().timeIntervalSince(readyAt) >= steady { retry = 0 }
        cleanup()
        if !keepingAhead || terminal { dropAhead() }
        onState?(terminal ? .stopped : .offline, message)
        if terminal { enabled = false; resume = nil; giveUpWaiting(); return }
        let wait: TimeInterval
        if let planned { wait = planned; self.planned = nil } else { wait = delay(retry); retry += 1 }
        waiting = true
        reconnect = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.waiting = false
            await self?.connect()
        }
    }

    private func connect() async {
        guard enabled else { return }
        generation += 1
        let generation = self.generation
        connectingAt = Date()
        onState?(.connecting, Strings.Client.connecting)
        let auth: ChatTicket
        if let resume {
            auth = ChatTicket(ticket: "", url: resume.url)
            resuming = true
        } else {
            resuming = false
            // Opening a socket takes several round trips, and so does a ticket: both at once. The ticket is said on the socket only
            // when it names that very address.
            if let url = address.load() { openAhead(url) }
            do { auth = try await ticket() } catch {
                guard enabled, generation == self.generation else { return }
                let chat = error as? ChatError
                let code = chat?.code ?? 0
                let message = chat?.message ?? Strings.Client.unavailable
                // Only a refusal stops for good; anything else (a release, 502/503 from a restarting service, no network)
                // is retried with backoff, as messengers do.
                lost(generation, message, terminal: [401, 403, 404].contains(code))
                return
            }
        }
        guard enabled, generation == self.generation else { return }
        if resume == nil { address.save(auth.url) }
        socketID += 1
        socketURL = auth.url
        // After two failures in a row the network is slow rather than unlucky: the next ones get more time.
        let limit = retry > 1 ? handshakeTimeout * 5 / 3 : handshakeTimeout
        handshake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.silent(generation)
        }
        var opened: ChatTransport?
        if let ahead = takeAhead(auth.url) {
            self.transport = ahead.transport
            // One that did not open says nothing of the next.
            if (try? await ahead.opening.value) != nil { opened = ahead.transport }
            guard generation == self.generation else { return }
        }
        let transport = opened ?? transports.make()
        self.transport = transport
        reader = Task { [weak self] in
            for await frame in transport.frames {
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                self.heardAt = Date()
                self.handle(frame, generation: generation)
            }
            guard !Task.isCancelled else { return }
            self?.lost(generation)
        }
        do {
            if opened == nil { try await transport.open(url: auth.url) }
            guard generation == self.generation else { return }
            // This client shows groups, polls, stories, apps and communities, opens files of the media storage
            // (EncryptedMedia) and takes calls; without saying so the server
            // would keep them away.
            var identify: [String: Any] = ["capabilities": ["groups", "polls", "calls", "voice_channels", "resume", "stories", "apps", "formatting", "call_records", "app_present", "channels", "notifications", "stickers", "call_confirm", "threads", "thread_hints", "encrypted_media", "unsupported", "contacts", "message_requests", "bots", "bot_drafts", "auto_delete"] + Self.extraCapabilities + (background ? ["background"] : [])]
            identifiedAway = background
            if resuming, let key = resume?.key { identify["resume"] = key } else { identify["ticket"] = auth.ticket }
            try await transport.send(ChatProtocol.encode(op: "identify", id: 0, params: identify))
        } catch {
            lost(generation)
        }
    }

    private func handle(_ frame: ServerFrame, generation: Int) {
        switch frame {
        case .closed(let code, _) where resuming && !isConnected:
            if let code, Self.refused.contains(code) {
                // The resume key is gone (expired, a new server key, or the session ended), or the person is blocked: a ticket
                // decides, at once. 403 is a block, but a failed look at the database says it too: the ticket is the second look,
                // and only its refusal is final.
                resume = nil; refusals = 0
                planned = 0
            } else {
                // The ordinary pauses. A ticket goes through the same accounts service, so it helps only if something is wrong
                // with the key after all.
                refusals += 1
                if refusals >= Self.refusalsBeforeTicket { resume = nil; refusals = 0 }
            }
            resuming = false
            lost(generation)
        case .reconnect(let after):
            // A release: the server closes this socket next; the client comes back after `after`
            // to the next instance, with its resume key and without counting it as a failure.
            planned = after
            movingSince = movingSince ?? Date()
        case .closed(let code, _):
            let terminal = code.map(Self.refused.contains) ?? false
            lost(generation, terminal ? Strings.Client.accessClosed : Strings.Client.temporarilyUnavailable, terminal: terminal)
        case .ready(let user, let features, let presenceVisible, let nameHidden, let groupPrivacy, let key, let messagePrivacy, let mediaHosts, let mediaRules):
            guard !isConnected else { return }
            if let key, let url = socketURL { resume = (key, url) } else { resume = nil }
            resuming = false; refusals = 0
            movingSince = nil
            self.features = features
            offered = features
            self.presenceVisible = presenceVisible
            self.nameHidden = nameHidden
            self.groupPrivacy = groupPrivacy
            self.messagePrivacy = messagePrivacy
            self.mediaHosts = mediaHosts
            self.mediaRules = mediaRules
            handshake?.cancel(); handshake = nil
            isConnected = true
            readyAt = Date(); connectingAt = nil
            onState?(.connected, Strings.Calls.connected)
            // A socket opened while the app is in the background (a release moved it) says so at once.
            // So does one that named itself a background one when the person came back before it was ready.
            if !appActive || identifiedAway, features.contains("app_state") {
                Task { [weak self, appActive] in _ = try? await self?.perform("app_state", ["active": appActive], timeout: 4) }
            }
            heartbeat = Task { [weak self, heartbeatInterval] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(heartbeatInterval * 1_000_000_000))
                    guard !Task.isCancelled, let self else { return }
                    let asked = Date()
                    do { _ = try await self.request("ping", as: EmptyPayload.self) } catch {
                        // Its answer may only be late behind others.
                        if generation == self.generation, self.heard(since: asked) || self.bearsSilence { continue }
                        self.silent(generation); return
                    }
                }
            }
            onReady?(user, features)
            let served = waiters
            waiters = [:]
            for (_, waiter) in served { waiter.timer.cancel(); waiter.continuation.resume() }
        case .changed(let change):
            if isConnected { onChanged?(change) }
        case .presence(let user, let online, let seenAt, let activity):
            if isConnected { onPresence?(user, online, seenAt, activity) }
        case .appPresent(let conversation, let message, let users):
            if isConnected { onAppPresent?(conversation, message, users) }
        case .typing(let conversation, let user, let typing):
            if isConnected { onTyping?(conversation, user, typing) }
        case .call(let frame):
            if isConnected { onCall?(frame) }
        case .callMls(let event):
            if isConnected { onCallMls?(event) }
        case .stories(let frame):
            if isConnected { onStories?(frame) }
        case .friendRequest(let frame):
            if isConnected { onFriendRequest?(frame) }
        case .driveShares(let share, let kind):
            if isConnected { onDriveShares?(share, kind) }
        case .keyLink(let id):
            if isConnected { onKeyLink?(id) }
        case .mls(let group):
            if isConnected { onMls?(group) }
        case .botDraft(let draft):
            if isConnected { onBotDraft?(draft) }
        case .response(let id, let ok, let data, let code, let message, let reason):
            guard let item = pending.removeValue(forKey: id) else { return }
            item.timer.cancel()
            if let since = item.long, Date().timeIntervalSince(since) < quiet { slow = false }
            if ok { item.continuation.resume(returning: data) }
            else { item.continuation.resume(throwing: ChatError.server(code: code ?? 0, message: message ?? Strings.Cli.requestFailed, reason: reason)) }
        case .unknown:
            break
        }
    }

    /// Reads: they change nothing on the server, so one that a lost connection interrupted may be asked again.
    static let reads: Set<String> = [
        "messages", "search", "search_all", "search_messages", "media", "person", "reactors", "readers", "pinned_messages", "poll_results", "poll_voters",
        "group_info", "group_members", "group_mentions", "contacts", "call_history", "scheduled_messages", "bot_info", "media_urls", "story_media_urls",
        "space_get", "space_members", "threads", "stories_feed", "stories_peer", "stories_get", "highlights", "highlight_stories", "sticker_set",
    ]
    /// A person's own steps that wait for the connection too. They go once: one that left and got no answer is not sent again.
    static let steps: Set<String> = ["react", "edit", "delete", "delete_messages", "pin", "mute", "pin_message"]

    /// While a reconnect is in progress, a read and a person's own step wait for it a moment (`patience`); anything else is
    /// rejected immediately. A request in flight is rejected when its socket goes; only a read is asked again, once.
    public func request<T: Decodable>(_ op: String, _ params: [String: Any] = [:], as type: T.Type) async throws -> T {
        try await request(op, params, timeout: requestTimeout, as: type)
    }
    public func request<T: Decodable>(_ op: String, _ params: [String: Any], timeout: TimeInterval, as type: T.Type) async throws -> T {
        try whole(try await patiently(op, params, timeout: max(timeout, requestTimeout)), params, as: type)
    }
    private func whole<T: Decodable>(_ data: Data?, _ params: [String: Any], as type: T.Type) throws -> T {
        let answer = try ChatProtocol.decodePayload(type, from: data)
        guard let chat = params["conversation_id"] as? String, var rows = answer as? any RowsOfOneChat else { return answer }
        rows.keep(only: chat)
        return rows as? T ?? answer
    }

    /// The sync's own requests: it begins again by itself on the next `ready`, so one of its passes never waits for a connection.
    public private(set) lazy var line: SyncSocket = SyncLine(client: self)
    fileprivate func now<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        try whole(try await perform(op, params, timeout: requestTimeout), params, as: type)
    }

    private func patiently(_ op: String, _ params: [String: Any], timeout: TimeInterval) async throws -> Data? {
        let read = Self.reads.contains(op)
        guard read || Self.steps.contains(op) else { return try await perform(op, params, timeout: timeout) }
        var deadline = Date().addingTimeInterval(patience)
        var again = read
        while true {
            while !isConnected { try await connection(before: deadline) }
            let generation = self.generation
            do { return try await perform(op, params, timeout: timeout) } catch let error as ChatError {
                // Its socket went with the answer still to come.
                guard again, error.code == 0, generation != self.generation, enabled, !Task.isCancelled else { throw error }
                again = false
                deadline = Date().addingTimeInterval(patience)
            }
        }
    }
    /// Returns once a socket is ready; throws when none will be in time.
    private func connection(before deadline: Date) async throws {
        let left = deadline.timeIntervalSinceNow
        guard enabled, networkAvailable, left > 0, !Task.isCancelled else { throw ChatError.server(code: 0, message: Strings.Client.waitConnection, reason: ChatError.unsent) }
        nextWaiter += 1
        let id = nextWaiter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters[id] = (continuation, Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
                    if !Task.isCancelled { self?.giveUp(id) }
                })
            }
        } onCancel: { Task { @MainActor [weak self] in self?.giveUp(id) } }
    }
    private func giveUp(_ id: Int) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(throwing: ChatError.server(code: 0, message: Strings.Client.waitConnection, reason: ChatError.unsent))
    }
    private func giveUpWaiting() { for id in Array(waiters.keys) { giveUp(id) } }

    /// Asked before every request leaves; what it throws is the request's end (`ChatStore.mayLeave`).
    var leaving: ((_ op: String, _ params: [String: Any]) throws -> Void)?
    /// Whether nothing may go into the chat in the open (`ChatStore.isClosed`).
    var closed: ((String) -> Bool)?

    private func perform(_ op: String, _ params: [String: Any], timeout requestTimeout: TimeInterval) async throws -> Data? {
        guard isConnected, let transport else { throw ChatError.server(code: 0, message: Strings.Client.waitConnection, reason: ChatError.unsent) }
        try leaving?(op, params)
        nextId = nextId >= 0xffff_ffff ? 1 : nextId + 1
        let id = nextId
        let generation = self.generation
        let long = Self.long.contains(op), patient = long && slow
        let limit = patient ? max(requestTimeout, self.requestTimeout * 3) : requestTimeout
        let encoded: Data
        do { encoded = try ChatProtocol.encode(op: op, id: id, params: params) } catch { throw error }
        return try await withCheckedThrowingContinuation { continuation in
            let timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                guard !Task.isCancelled, let self, let item = self.pending.removeValue(forKey: id) else { return }
                item.continuation.resume(throwing: ChatError.server(code: 504, message: Strings.Client.noAck))
                guard long, generation == self.generation else { return }
                self.slow = !patient
                // It had all the time there is: another long one does not hold a silent socket after it.
                if patient { self.prove(within: self.proofTimeout) }
            }
            pending[id] = (continuation, timer, long ? Date() : nil)
            if op != "ping" { watch(bytes: encoded.count) }
            Task { [weak self] in
                do { try await transport.send(encoded) } catch { self?.lost(generation) }
            }
        }
    }
}

/// The connection as the sync uses it (`ChatClient.line`).
@MainActor private final class SyncLine: SyncSocket {
    private weak var client: ChatClient?
    init(client: ChatClient) { self.client = client }
    func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        guard let client else { throw ChatError.cancelled }
        return try await client.now(op, params, as: type)
    }
}
