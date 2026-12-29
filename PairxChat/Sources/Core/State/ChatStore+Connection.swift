import Foundation

/// What the chat says about its connection: nothing while it works, and in the title only a state that
/// lasts. Reconnecting after the app comes back, a server release or a switch between networks usually takes less than
/// a second and is not shown at all; a pass that did not finish is retried quietly instead of showing an error.
public enum ConnectionBanner: String, Equatable, Sendable {
    case none, waitingForNetwork, connecting, updating
    /// The list's title; the open chat shows it lowercased in place of its subtitle.
    public var title: String? {
        switch self {
        case .none: return nil
        case .waitingForNetwork: return Strings.Store.waitingNetwork
        case .connecting: return Strings.Store.connectingShort
        case .updating: return Strings.Store.updating
        }
    }
}

extension ChatStore {
    /// What the title would say right now, before the grace period.
    var wantedBanner: ConnectionBanner {
        // In the background nothing is shown; a terminal stop says why in the status line instead.
        guard running, state != .stopped else { return .none }
        // A release moves the client to the next server instance within seconds; that is not a lost connection.
        if let since = client.movingSince, Date().timeIntervalSince(since) < 10 { return .none }
        if state != .connected || !client.isConnected { return networkAvailable ? .connecting : .waitingForNetwork }
        return catchingUp ? .updating : .none
    }

    /// Called with every change: a state that is gone hides at once; a new one appears after `bannerGrace`, and a shown
    /// one follows the state (connecting → updating) without waiting again. Connected within its grace, the chat begins the
    /// catching up with a grace of its own: a reconnect of a second must not end with «Обновление…» flashing for a moment.
    func updateBanner() {
        let wanted = wantedBanner
        if wanted == .none { bannerTimer?.cancel(); bannerTimer = nil; banner = .none; return }
        if banner != .none { banner = wanted; return }
        if bannerTimer != nil {
            guard wanted == .updating, bannerWaits != .updating else { return }
            bannerTimer?.cancel()
        }
        bannerWaits = wanted
        let grace = bannerGrace
        bannerTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.bannerTimer = nil
            let now = self.wantedBanner
            guard now != .none, self.banner != now else { return }
            self.banner = now
            self.notify()
        }
    }

    /// The device's network: without it the title waits for the network instead of «connecting». `moved`: it is another one
    /// than before. iOS also tells of the same network again, which is no reason to test a socket or to begin a connection anew.
    public func setNetwork(available: Bool, moved: Bool = true) {
        let changed = networkAvailable != available
        networkAvailable = available
        client.setNetwork(available: available)
        if available, changed || moved { networkChanged() }
        if changed { notify() }
    }

    /// A pass failed while the socket is up: try again quietly, 1, 2, 4… up to 30 seconds apart. Without a socket the
    /// reconnect runs a full pass anyway.
    func retrySyncLater() {
        guard connected, syncRetry == nil else { return }
        syncFailures += 1
        let wait = min(30, pow(2, Double(min(syncFailures - 1, 5)))) * syncRetryUnit
        let run = runID
        syncRetry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.syncRetry = nil
            guard run == self.runID, self.connected else { return }
            if let sync = self.sync { await sync.sync() }
        }
    }

    // MARK: Off the screen

    /// The app went to the background. The socket stays `linger` seconds: a quick return needs no
    /// reconnect at all, and the server already counts the app as away (pushes, «в сети»). Without `app_state` on the
    /// server, or without a socket, it closes at once — unless messages are still on their way (`goingKeys`): then the
    /// connection is kept, or made, until they are out or iOS takes the time back (`endBackground`).
    /// `finished` runs when the socket has closed, for the host to end its background task, with the chat of a message that
    /// was on its way and did not go, if there is one. Not called when the app comes back first, nor after `endBackground`.
    public func putAway(linger: TimeInterval, finished: @escaping (_ unsent: String?) -> Void) {
        forgetLinger()
        leftBehind = goingKeys.subtracting(answering)
        openInBackground(true)
        client.setAppActive(false)
        let stays = connected && client.supports("app_state")
        guard linger > 0, stays || leftBehindGoes else { finished(rest()); return }
        let until = stays ? clock().addingTimeInterval(linger) : clock()
        if stays { lingerSince = clock(); lingerDeadline = until }
        lingerTask = Task { [weak self] in
            while !Task.isCancelled, let pause = self?.lingers(until: until) {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            finished(self.rest())
        }
    }
    /// The same for a host that does not tell of what did not go.
    public func enterBackground(linger: TimeInterval, done: @escaping () -> Void) {
        putAway(linger: linger) { _ in done() }
    }

    /// Away this long or more with the socket kept, the app has it prove itself: a moment leaves it working, longer may not.
    static let lingerProofAfter: TimeInterval = 2

    /// The app is in front again: a lingering socket just says so; a closed one reconnects. One kept for more than a moment
    /// proves itself with a quick ping, since the network may have dropped it without a word. One kept past its linger is
    /// replaced at once, resuming the session: the system stopped the app before the timer could close it.
    public func leaveBackground() {
        let since = lingerSince, deadline = lingerDeadline, now = clock()
        forgetLinger()
        leftBehind.removeAll(); answering.removeAll()
        openInBackground(false)
        if let deadline, now >= deadline { setForeground(false) }
        client.setAppActive(true)
        setForeground(true)
        // In a call the socket stayed whatever the linger.
        if let since, now.timeIntervalSince(since) >= Self.lingerProofAfter, client.isConnected { client.networkChanged(probeTimeout: 3) }
    }
    private func forgetLinger() {
        lingerTask?.cancel(); lingerTask = nil
        lingerSince = nil; lingerDeadline = nil
    }

    /// The system ends the background time early: close now. The chat of a message that did not go, as `putAway` tells it.
    @discardableResult public func endBackground() -> String? {
        guard lingerTask != nil else { return nil }
        return rest()
    }

    /// Messages of this account that go out by themselves: on their way, waiting for the connection, for their turn or for
    /// the disk. Not one the server refused, which waits for the person, nor anything of the demonstration.
    var goingKeys: Set<String> {
        guard demo == nil, outboxReady, !ended else { return [] }
        return Set(pending.filter { $0.status != .failed }.map(\.key)).union(awaitingTurn.map(\.key)).union(stagingDrafts.keys).union(sending)
    }
    /// Whether anything still goes out by itself.
    public var hasUnsent: Bool { !goingKeys.isEmpty }

    /// Something the app was put away with is still on its way and may get there: the server has not closed the access. So is
    /// what was sent and is still being made ready (`prepareSend`: a video being exported), which comes to the queue later.
    private var leftBehindGoes: Bool {
        guard demo == nil, !ended, state != .stopped else { return false }
        return !leftBehind.isDisjoint(with: goingKeys) || reserved.values.contains { Date().timeIntervalSince($0.since) < 1_800 }
    }

    /// How long until it is worth looking again whether the socket may close; nil: now.
    private func lingers(until: Date) -> TimeInterval? {
        leftBehind.formUnion(goingKeys.subtracting(answering))
        if leftBehindGoes {
            // Kept past its linger on purpose: the socket is old only if the app was stopped, and these looks with it.
            if let deadline = lingerDeadline { lingerDeadline = max(deadline, clock().addingTimeInterval(2)) }
            return 0.2
        }
        let left = until.timeIntervalSince(clock())
        return left > 0 ? left : nil
    }

    /// Off the screen for good: the socket closes, unless a call or a reply needs it. The chat of a message left unsent.
    private func rest() -> String? {
        forgetLinger()
        let keys = leftBehind
        leftBehind.removeAll()
        // Not one the server refused: opening the app would not send it.
        let unsent = pending.first { keys.contains($0.key) && $0.status != .failed }?.conversation ?? awaitingTurn.first { keys.contains($0.key) }?.conversation
            ?? stagingDrafts.first { keys.contains($0.key) }?.value.conversation
        setForeground(false)
        // A call or a reply still holds the connection, and the message goes on.
        return running ? nil : unsent
    }

    /// An errand of the app that is not on the screen needs the socket: it comes up, or stays, until `needNoMore`. Nil on the
    /// screen, where the socket is up anyway.
    func needConnection() -> UUID? {
        guard !ended, !foreground || lingerTask != nil else { return nil }
        let need = UUID()
        connectionNeeds.insert(need)
        openInBackground(true)
        if !running {
            client.setAppActive(false)
            // The last run may have ended for good; this one has not been answered yet.
            if state == .stopped { state = .connecting }
        }
        updateEnabled()
        return need
    }
    /// The errand is over: the last one gone, the socket closes, unless the app came back, lingers, or has a call.
    func needNoMore(_ need: UUID) {
        guard connectionNeeds.remove(need) != nil else { return }
        updateEnabled()
    }
    /// The system has brought up everything it was given and woke the app for it (MediaUploads): the connection comes up for
    /// `patience` seconds at most, so that the message goes, or the file gets the links for its next parts. True once
    /// nothing waits any more.
    public func finishUploads(patience: TimeInterval = 20) async -> Bool {
        guard let need = needConnection() else { return !hasUnsent }
        defer { needNoMore(need) }
        let end = Date().addingTimeInterval(patience)
        while hasUnsent || !outboxReady, state != .stopped, connectionNeeds.contains(need), Date() < end, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return outboxReady && !hasUnsent
    }
    /// The system takes back the time of the errands.
    public func endErrands() {
        connectionNeeds.removeAll()
        updateEnabled()
    }

    /// A socket opened from now on is away from its first moment (`identify` with `background`), or not.
    private func openInBackground(_ value: Bool) { (client as? ChatClient)?.background = value }

    func resetSyncRetry() {
        syncRetry?.cancel(); syncRetry = nil
        syncFailures = 0
    }
}
